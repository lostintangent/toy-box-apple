import AppKit
import Observation
import SwiftUI
import ToyBoxClient
import ToyBoxKit
import TranscriptKit

/// The conversation's side of its list, as on the phone: the transcript that holds the reader's place,
/// the targets the conversation asks for, and what the list reports back.
@MainActor
@Observable
final class TranscriptListLink {
    @ObservationIgnored let layout = TranscriptLayout<String>()
    private(set) var isAtEnd = true
    private(set) var wantsEarlierRows = false
    @ObservationIgnored private var reportsSoon = false
    /// Called on every move of the content, with whether the reader moved it, so a row carried under a
    /// still pointer waits before it selects its text, as on main.
    @ObservationIgnored var contentDidMove: ((Bool) -> Void)?

    var hasLanded: Bool { layout.transcript.intent != .open }

    func open(at id: String?, pinned: Bool) {
        layout.transcript.open(at: id, pinned: pinned)
        layout.collectionView?.needsLayout = true
    }

    func scrollTo(_ id: String, padding: CGFloat) {
        layout.transcript.scrollTo(id, padding: padding)
        layout.collectionView?.needsLayout = true
    }

    func scrollToEnd() {
        layout.transcript.scrollToEnd()
        layout.collectionView?.needsLayout = true
    }

    func setExpanded(_ isExpanded: Bool, forRow id: String) {
        layout.transcript.setExpanded(isExpanded, forItem: id)
    }

    fileprivate func report() {
        guard !reportsSoon else { return }
        reportsSoon = true
        DispatchQueue.main.async { [self] in
            reportsSoon = false
            let transcript = layout.transcript
            let isAtEnd = transcript.items.isEmpty || transcript.intent == .open || transcript.isAtEnd
            if isAtEnd != self.isAtEnd { self.isAtEnd = isAtEnd }
            let wants = TranscriptListSpike.pagesAtTop
                ? transcript.wantsEarlierItems && transcript.contentOffset.y < 32 : transcript.wantsEarlierItems
            if wants != wantsEarlierRows { wantsEarlierRows = wants }
        }
    }
}

/// The Mac's transcript: AppKit's collection view as the conversation's own scroller, each row a hosted
/// SwiftUI view, laid out by `TranscriptLayout`.
struct TranscriptList<Row: View>: NSViewRepresentable {
    let rows: [Transcript<String>.Item]
    let viewID: AnyHashable
    /// The toolbar's and composer's insets, which the rows scroll under.
    let insets: EdgeInsets
    let link: TranscriptListLink
    /// Measurement t1512: the pool a row's cell is reused from, so a reused host keeps a view graph of
    /// the same shape.
    let kind: (String) -> Int
    @ViewBuilder let row: (String) -> Row

    func makeCoordinator() -> TranscriptListController<Row> { TranscriptListController(link: link) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(self, environment: context.environment)
    }
}

@MainActor
final class TranscriptListController<Row: View>: NSObject {
    private static var topPadding: CGFloat { TranscriptCoordinates.contentTopPadding }

    let scrollView = NSScrollView()
    private let link: TranscriptListLink
    private var layout: TranscriptLayout<String> { link.layout }
    private let collectionView: TranscriptCollectionView
    private var dataSource: NSCollectionViewDiffableDataSource<Int, String>!
    private var list: TranscriptList<Row>?
    private var environment = EnvironmentValues()
    private var version = 0
    private var isLiveScrolling = false

    init(link: TranscriptListLink) {
        self.link = link
        collectionView = TranscriptCollectionView(frame: .zero)
        super.init()
        collectionView.collectionViewLayout = link.layout
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = false
        collectionView.setAccessibilityIdentifier("conversation-transcript")
        for kind in 0..<TranscriptListSpike.kinds {
            collectionView.register(TranscriptListItem<TranscriptCellContent<Row>>.self,
                                    forItemWithIdentifier: TranscriptListItem<TranscriptCellContent<Row>>.identifier(kind))
        }
        dataSource = .init(collectionView: collectionView) { [weak self] collectionView, indexPath, id in
            let kind = TranscriptListSpike.reusesByKind ? self?.list?.kind(id) ?? 0 : 0
            let item = collectionView.makeItem(withIdentifier: TranscriptListItem<TranscriptCellContent<Row>>.identifier(kind),
                                               for: indexPath)
            if let self, let item = item as? TranscriptListItem<TranscriptCellContent<Row>>,
               let content = self.content(id) {
                item.show(content, id: id, version: self.version)
            }
            return item
        }
        layout.transcript.bottomPadding = TranscriptSpacing.end
        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(boundsDidChange), name: NSView.boundsDidChangeNotification,
                           object: scrollView.contentView)
        center.addObserver(self, selector: #selector(willStartLiveScroll), name: NSScrollView.willStartLiveScrollNotification,
                           object: scrollView)
        center.addObserver(self, selector: #selector(didEndLiveScroll), name: NSScrollView.didEndLiveScrollNotification,
                           object: scrollView)
        collectionView.willLayout = { [weak self] in
            guard let self else { return false }
            layout.applyPendingItems()
            layout.updateVisibleSize()
            if !pendingHeights.isEmpty {
                layout.updateHeights(pendingHeights)
                pendingHeights = [:]
            }
            return layout.transcript.resolveIntent()
        }
        collectionView.write = { [weak self] in self?.write() }
        if TranscriptListSpike.preparesIdle {
            collectionView.aheadRect = { [weak self] in self?.aheadRect() }
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true,
                                                              2_100_000) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.prepareNextRow() }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            idleObserver = observer
        }
        collectionView.didLayout = { [weak self] in
            guard let self else { return }
            let clip = scrollView.contentView.bounds.origin.y
            let target = layout.targetContentOffset.y
            guard TranscriptListSpike.logs else { link.report(); return }
            if abs(clip - target) >= 0.5 {
                TranscriptListItemCost.log("after layout clip \(clip) target \(target) intent \(String(describing: layout.transcript.intent)) content \(layout.transcript.contentSize.height) live \(isLiveScrolling) frame \(scrollView.convert(scrollView.bounds, to: nil)) insets \(scrollView.contentInsets.top),\(scrollView.contentInsets.bottom) doc \(collectionView.frame.height)")
            }
            let t = layout.transcript
            let summary = "state clip \(clip) target \(target) offset \(t.contentOffset.y) content \(t.contentSize.height) visible \(t.visibleSize) intent \(String(describing: t.intent)) last \(t.items.last?.frame ?? .zero) measured \(t.items.last?.isMeasured ?? false) doc \(collectionView.frame) clipframe \(scrollView.contentView.frame) insets \(scrollView.contentInsets.top),\(scrollView.contentInsets.bottom)"
            if summary != lastSummary { lastSummary = summary; TranscriptListItemCost.log(summary) }
            link.report()
        }
    }
    private var lastSummary = ""
    private var idleObserver: CFRunLoopObserver?
    /// The row an idle pass is building.
    private var stepping: Int?
    private var lastStep: CFTimeInterval = 0
    private var lastVisibleY: CGFloat = 0
    private var scrollsUp = true
    private var lastMove: CFTimeInterval = 0

    /// Measurement t1562: the measured rows within a screen of the visible ones, and the row being built.
    private func aheadRect() -> NSRect? {
        let items = layout.transcript.items
        let visible = collectionView.visibleRect
        guard !items.isEmpty, visible.height > 0,
              let first = items.firstIndex(where: { $0.frame.maxY > visible.minY }) else { return nil }
        var top = visible.minY
        var index = first - 1
        while index >= 0, isBuilt(index), items[index].frame.maxY > visible.minY - visible.height {
            top = items[index].frame.minY
            index -= 1
        }
        var bottom = visible.maxY
        index = items[first...].firstIndex(where: { $0.frame.minY >= visible.maxY }) ?? items.count
        while index < items.count, isBuilt(index), items[index].frame.minY < visible.maxY + visible.height {
            bottom = items[index].frame.maxY
            index += 1
        }
        if let stepping, items.indices.contains(stepping) {
            top = min(top, items[stepping].frame.minY)
            bottom = max(bottom, items[stepping].frame.maxY)
        }
        return NSRect(x: visible.minX, y: top, width: visible.width, height: bottom - top)
    }

    /// A measured row whose cell is still in the collection view.
    private func isBuilt(_ index: Int) -> Bool {
        layout.transcript.items[index].isMeasured && collectionView.item(at: IndexPath(item: index, section: 0)) != nil
    }

    /// Measurement t1562: between frames, builds the next unbuilt row within a screen of the visible
    /// ones, in the direction the reader last scrolled, as SwiftUI's lazy stacks prefetch.
    private func prepareNextRow() {
        let now = CACurrentMediaTime()
        guard stepping == nil, collectionView.window != nil, !collectionView.isLayingOut, now - lastStep > 0.008
        else { return }
        let items = layout.transcript.items
        let visible = collectionView.visibleRect
        guard !items.isEmpty, visible.height > 0,
              let first = items.firstIndex(where: { $0.frame.maxY > visible.minY }) else { return }
        if abs(visible.minY - lastVisibleY) > 1 {
            scrollsUp = visible.minY < lastVisibleY
            lastMove = now
        }
        lastVisibleY = visible.minY
        guard !TranscriptListSpike.idlesOnlyMoving || now - lastMove < 0.25 else { return }
        var above = first - 1
        while above >= 0, isBuilt(above) { above -= 1 }
        let aboveCandidate = above >= 0 && items[above].frame.maxY > visible.minY - visible.height ? above : nil
        var below = items[first...].firstIndex(where: { $0.frame.minY >= visible.maxY }) ?? items.count
        while below < items.count, isBuilt(below) { below += 1 }
        let belowCandidate = below < items.count && items[below].frame.minY < visible.maxY + visible.height ? below : nil
        guard let candidate = scrollsUp ? aboveCandidate ?? belowCandidate : belowCandidate ?? aboveCandidate
        else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        stepping = candidate
        collectionView.prepareContent(in: visible)
        collectionView.needsLayout = true
        collectionView.layoutSubtreeIfNeeded()
        stepping = nil
        lastStep = CACurrentMediaTime()
        if TranscriptListSpike.logs {
            TranscriptListItemCost.note(String(format: "idle built row %d (%@) in %.1f ms, built %@, visible %d-%d",
                                               candidate, items[candidate].id as NSString,
                                               Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                                               layout.transcript.items.indices.contains(candidate)
                                                   && isBuilt(candidate) ? "yes" : "no",
                                               Int(visible.minY), Int(visible.maxY)))
        }
    }
    private var pendingHeights: [String: CGFloat] = [:]

    private func content(_ id: String) -> TranscriptCellContent<Row>? {
        list.map {
            TranscriptCellContent(id: id, row: $0.row(id), environment: environment) { [weak self] id, height in
                self?.resize(id, to: height)
            }
        }
    }

    private func resize(_ id: String, to height: CGFloat) {
        pendingHeights[id] = ceil(height)
        collectionView.needsLayout = true
    }

    func update(_ list: TranscriptList<Row>, environment: EnvironmentValues) {
        let previous = self.list
        self.list = list
        self.environment = environment
        version += 1
        let rowsChanged = list.rows.map(\.id) != layout.transcript.items.map(\.id)
        if rowsChanged { apply(list.rows, usingReloadData: previous.map { $0.viewID != list.viewID } ?? false) }
        let insets = NSEdgeInsets(top: list.insets.top + Self.topPadding, left: 0, bottom: list.insets.bottom, right: 0)
        let insetsChanged = !NSEdgeInsetsEqual(scrollView.contentInsets, insets)
        if insetsChanged {
            if TranscriptListSpike.logs { TranscriptListItemCost.log("insets \(list.insets) frame \(scrollView.convert(scrollView.bounds, to: nil)) window \(scrollView.window?.contentLayoutRect ?? .zero)") }
            scrollView.contentInsets = insets
            scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        }
        if rowsChanged || insetsChanged {
            layout.updateVisibleSize()
            layout.keepPlace()
        }
        for item in collectionView.visibleItems() where !TranscriptListSpike.skipsReshow {
            guard let item = item as? TranscriptListItem<TranscriptCellContent<Row>>, let id = item.id,
                  item.version != version, let content = content(id) else { continue }
            item.show(content, id: id, version: version)
        }
        collectionView.needsLayout = true
        link.report()
    }

    private func apply(_ rows: [Transcript<String>.Item], usingReloadData: Bool) {
        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            if TranscriptListSpike.logs { TranscriptListItemCost.note(String(format: "apply %d rows %.1f ms", rows.count,
                                               Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)) }
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(rows.map(\.id))
        layout.willApply(rows, usingReloadData: usingReloadData)
        if usingReloadData {
            dataSource.apply(snapshot, animatingDifferences: false)
        } else {
            // Without animation, AppKit's diffable apply reloads every item, so each visible row's host
            // re-renders another row. A batch update with no duration keeps each row in its own item.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                dataSource.apply(snapshot, animatingDifferences: true)
            }
        }
        layout.applyPendingItems()
    }

    private func write() {
        let clip = scrollView.contentView
        let target = layout.targetContentOffset
        guard abs(clip.bounds.origin.y - target.y) >= 0.5 else { return }
        collectionView.isWriting = true
        clip.scroll(to: target)
        scrollView.reflectScrolledClipView(clip)
        collectionView.isWriting = false
    }

    // MARK: The reader

    private func readerScrolled(isScrolling: Bool) {
        guard !layout.transcript.items.isEmpty, layout.transcript.visibleSize.height > 0 else { return }
        let y = scrollView.contentView.bounds.origin.y + scrollView.contentInsets.top
        layout.transcript.didScroll(to: CGPoint(x: 0, y: y), isScrolling: isScrolling)
        link.report()
    }

    @objc private func boundsDidChange() {
        defer { link.report() }
        link.contentDidMove?(isLiveScrolling || !layout.transcript.isAtEnd)
        // The clip view clamps its origin to the document, which grows to the transcript's height after
        // the layout does, so a clamp short of the place isn't the reader.
        let clip = scrollView.contentView.bounds
        let lastOrigin = collectionView.frame.height - clip.height + scrollView.contentInsets.bottom
        let isClamped = layout.targetContentOffset.y > lastOrigin + 0.5 && clip.origin.y >= lastOrigin - 0.5
        guard !collectionView.isWriting, !collectionView.isLayingOut, !isClamped,
              layout.transcript.intent == nil || isLiveScrolling,
              abs(scrollView.contentView.bounds.origin.y - layout.targetContentOffset.y) >= 0.5 else { return }
        if TranscriptListSpike.logs { TranscriptListItemCost.log("reader clip \(scrollView.contentView.bounds.origin.y) target \(layout.targetContentOffset.y) inLayout \(collectionView.isLayingOut) live \(isLiveScrolling) doc \(collectionView.frame.height) intent \(String(describing: layout.transcript.intent)) place \(layout.transcript.place)") }
        readerScrolled(isScrolling: isLiveScrolling)
    }

    @objc private func willStartLiveScroll() { isLiveScrolling = true }

    @objc private func didEndLiveScroll() {
        isLiveScrolling = false
        readerScrolled(isScrolling: false)
    }
}

/// A row in the environment of the conversation around the list, which hosted rows don't inherit.
struct TranscriptCellContent<Row: View>: View {
    let id: String
    let row: Row
    let environment: EnvironmentValues
    /// AppKit measures an item only as it first appears, so the row reports its own height whenever
    /// its width or content changes it.
    let resize: (String, CGFloat) -> Void

    var body: some View {
        identified
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { resize(id, $0.height) }
    }
}

extension TranscriptCellContent {
    /// Measurement t1512: without `.id`, a reused host diffs the new message into the graph it has.
    @ViewBuilder private var identified: some View {
        if TranscriptListSpike.reusesByKind {
            row.environment(\.self, environment)
        } else {
            row.environment(\.self, environment).id(id)
        }
    }
}

/// Lands a waiting target in each layout pass, as on the phone.
final class TranscriptCollectionView: NSCollectionView {
    var willLayout: (() -> Bool)?
    var write: (() -> Void)?
    var didLayout: (() -> Void)?
    var isWriting = false

    var isLayingOut = false

    /// Measurement t1562: with `-idle`, the rows the controller keeps built around the visible ones.
    var aheadRect: (() -> NSRect?)?

    /// Measurement t1562: `-ahead` prepares a screen above and below what AppKit asks for.
    override func prepareContent(in rect: NSRect) {
        if TranscriptListSpike.preparesIdle, let ahead = aheadRect?() {
            return super.prepareContent(in: rect.union(ahead).intersection(bounds))
        }
        guard TranscriptListSpike.preparesAhead else { return super.prepareContent(in: rect) }
        let visible = visibleRect
        let ahead = rect.union(visible.insetBy(dx: 0, dy: -visible.height)).intersection(bounds)
        guard TranscriptListSpike.logs else { return super.prepareContent(in: ahead) }
        let start = DispatchTime.now().uptimeNanoseconds
        super.prepareContent(in: ahead)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        if ms > 1 {
            TranscriptListItemCost.note(String(format: "prepare %.1f ms, asked %d-%d, gave %d-%d, visible %d-%d", ms,
                                               Int(rect.minY), Int(rect.maxY), Int(ahead.minY), Int(ahead.maxY),
                                               Int(visible.minY), Int(visible.maxY)))
        }
    }

    private var placeWidth: CGFloat = 0

    /// Measurement t1562: `-place` logs Transcript's place on each side of a new width.
    private func notePlace(_ moment: String) {
        guard TranscriptListSpike.logsPlace, let layout = collectionViewLayout as? TranscriptLayout<String> else { return }
        let first = layout.transcript.items.first { $0.frame.maxY > visibleRect.minY + (enclosingScrollView?.contentInsets.top ?? 0) }
        TranscriptListItemCost.note("place \(moment) width \(Int(bounds.width)): \(layout.transcript.place), first intersecting "
                                    + "\(first?.id ?? "none"), visible top \(Int(visibleRect.minY))")
    }

    override func layout() {
        isLayingOut = true
        defer { isLayingOut = false }
        let widthChanged = bounds.width != placeWidth
        if widthChanged {
            notePlace("before layout at new")
            placeWidth = bounds.width
        }
        defer { if widthChanged { notePlace("after layout at") } }
        let start = DispatchTime.now().uptimeNanoseconds
        let resolved = willLayout?() ?? false
        if resolved { write?() }
        guard TranscriptListSpike.logs else {
            super.layout()
            didLayout?()
            return
        }
        let superStart = DispatchTime.now().uptimeNanoseconds
        super.layout()
        let superEnd = DispatchTime.now().uptimeNanoseconds
        didLayout?()
        let end = DispatchTime.now().uptimeNanoseconds
        if end - start > 8_000_000 {
            TranscriptListItemCost.note(String(format: "slow layout %.1f ms (willLayout %.1f, super %.1f, after %.1f), %d items",
                                               Double(end - start) / 1e6, Double(superStart - start) / 1e6,
                                               Double(superEnd - superStart) / 1e6, Double(end - superEnd) / 1e6,
                                               numberOfItems(inSection: 0)) + ", " + TranscriptListItemCost.takeSized()
                                        + ", visible \(Int(visibleRect.minY))-\(Int(visibleRect.maxY)) prepared \(Int(preparedContentRect.minY))-\(Int(preparedContentRect.maxY))")
        } else if TranscriptListItemCost.sizedSinceLayout.count > 0 {
            TranscriptListItemCost.note(String(format: "layout %.1f ms, ", Double(end - start) / 1e6)
                                        + TranscriptListItemCost.takeSized()
                                        + ", visible \(Int(visibleRect.minY))-\(Int(visibleRect.maxY))")
        } else {
            _ = TranscriptListItemCost.takeSized()
        }
    }
}

/// Hosts its row, sized at the list's width, so a row's first measure is its final height.
final class TranscriptListItem<Content: View>: NSCollectionViewItem {
    static func identifier(_ kind: Int) -> NSUserInterfaceItemIdentifier { .init("transcript-row-\(kind)") }
    private var host: NSHostingController<Content>?
    private(set) var id: String?
    private(set) var version = 0

    override func loadView() { view = NSView() }

    func show(_ content: Content, id: String, version: Int) {
        self.id = id
        self.version = version
        if let host {
            host.rootView = content
            return
        }
        let host = NSHostingController(rootView: content)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.width, .height]
        view.addSubview(host.view)
        self.host = host
    }

    override func preferredLayoutAttributesFitting(_ attributes: NSCollectionViewLayoutAttributes)
        -> NSCollectionViewLayoutAttributes {
        guard let host else { return attributes }
        // A measured row reports its own changes, so only a row's first appearance is sized here.
        if let collectionView, let layout = collectionView.collectionViewLayout as? TranscriptLayout<String>,
           let index = attributes.indexPath?.item, layout.transcript.items.indices.contains(index) {
            let measured = layout.transcript.items[index].isMeasured
            TranscriptListItemCost.classify(measured: measured, visible: attributes.frame.intersects(collectionView.visibleRect))
            if measured { return attributes }
        }
        guard TranscriptListSpike.logs else {
            let preferred = attributes.copy() as! NSCollectionViewLayoutAttributes
            preferred.size.height = ceil(host.sizeThatFits(in: CGSize(width: attributes.size.width,
                                                                       height: .greatestFiniteMagnitude)).height)
            return preferred
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let height = host.sizeThatFits(in: CGSize(width: attributes.size.width, height: .greatestFiniteMagnitude)).height
        TranscriptListItemCost.record(DispatchTime.now().uptimeNanoseconds - start, id: id)
        let preferred = attributes.copy() as! NSCollectionViewLayoutAttributes
        preferred.size.height = ceil(height)
        return preferred
    }
}

/// Spike instrumentation: what sizing one hosted row costs.
@MainActor
enum TranscriptListItemCost {
    private static var samples: [UInt64] = []

    static func log(_ line: String) {
        FileHandle.standardError.write(Data("[transcript-list] \(line)\n".utf8))
    }

    private static let file: FileHandle? = {
        let path = "/tmp/tbm-transcript-t1512s/list.log"
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()

    /// Logs a measurement to stderr and the spike's log file, which outlives the benchmark's logs.
    static func note(_ line: String) {
        log(line)
        file?.seekToEndOfFile()
        file?.write(Data(String(format: "%.3f %@\n", CACurrentMediaTime(), line).utf8))
    }

    static var sizedSinceLayout = (count: 0, nanoseconds: UInt64(0))

    static var kinds = (measured: 0, offscreen: 0)

    static func classify(measured: Bool, visible: Bool) {
        if measured { kinds.measured += 1 }
        if !visible { kinds.offscreen += 1 }
    }

    static func takeSized() -> String {
        defer { sizedSinceLayout = (0, 0); kinds = (0, 0) }
        return String(format: "%d rows sized in %.1f ms (%d already measured, %d offscreen)", sizedSinceLayout.count,
                      Double(sizedSinceLayout.nanoseconds) / 1e6, kinds.measured, kinds.offscreen)
    }

    private static var pixelSizes = (calls: 0, slow: 0, nanoseconds: UInt64(0))

    /// Measurement t1562: what an image tile's pixel size lookup costs in its body.
    static func notePixelSize(_ nanoseconds: UInt64, name: String) {
        guard TranscriptListSpike.logs else { return }
        pixelSizes.calls += 1
        pixelSizes.nanoseconds += nanoseconds
        if nanoseconds > 200_000 {
            pixelSizes.slow += 1
            note(String(format: "pixel size %.2f ms for %@ (%d calls, %d slow, %.1f ms total)", Double(nanoseconds) / 1e6,
                        name, pixelSizes.calls, pixelSizes.slow, Double(pixelSizes.nanoseconds) / 1e6))
        }
    }

    static func record(_ nanoseconds: UInt64, id: String?) {
        note(String(format: "row %@ %.2f ms", id ?? "?", Double(nanoseconds) / 1e6))
        samples.append(nanoseconds)
        sizedSinceLayout.count += 1
        sizedSinceLayout.nanoseconds += nanoseconds
        guard samples.count % 50 == 0 else { return }
        let sorted = samples.sorted()
        let ms = { (value: UInt64) in String(format: "%.2f", Double(value) / 1_000_000) }
        note("sized \(samples.count) rows, median \(ms(sorted[sorted.count / 2])) ms, p90 \(ms(sorted[sorted.count * 9 / 10])) ms, max \(ms(sorted.last!)) ms")
    }
}

/// Spike t1492: `TOY_BOX_TRANSCRIPT_LIST=collection`, or the `TranscriptList` default set to
/// `collection`, shows the conversation on the collection view.
enum TranscriptListSpike {
    static let isEnabled = ProcessInfo.processInfo.environment["TOY_BOX_TRANSCRIPT_LIST"] == "collection"
        || UserDefaults.standard.string(forKey: "TranscriptList")?.hasPrefix("collection") == true
    /// `collection-top` asks for older rows only within 32 pt of the top, as main does, so the paging
    /// benchmark times the same insert.
    static let pagesAtTop = UserDefaults.standard.string(forKey: "TranscriptList")?.hasPrefix("collection-top") == true
    static let skipsReshow = UserDefaults.standard.string(forKey: "TranscriptList")?.hasSuffix("-noreshow") == true
    static let preparesVisibleOnly = UserDefaults.standard.string(forKey: "TranscriptList")?.hasSuffix("-visible") == true
    /// Measurement t1512: `-kind` in the default reuses each row's cell from its kind's pool, without
    /// `.id`, and `-log` turns the spike's timing logs back on.
    static let reusesByKind = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-kind") == true
    static let logs = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-log") == true
    static let preparesAhead = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-ahead") == true
    /// Measurement t1562: `-warm` reads each image's pixel size off the main thread when messages arrive.
    static let logsPlace = (UserDefaults.standard.string(forKey: "TranscriptList") ?? "").contains("-place")
    static let idlesOnlyMoving = (UserDefaults.standard.string(forKey: "TranscriptList") ?? "").contains("-moving")
    static let preparesIdle = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-idle") == true
    static let dropsProgress = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-noprogress") == true
    static let dropsTileExtras = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-noextras") == true
    static let warmsPixelSizes = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-warm") == true
    static let kinds = 4
}

#if TOY_BOX_BENCHMARK
/// Spike t1492: the rows' frames for the benchmark's place and scroll checks, read from the layout the
/// list shows, in the band's coordinates.
extension TranscriptCollectionView: BenchmarkScrollGeometrySource {
    private var band: (layout: TranscriptLayout<String>, top: CGFloat, height: CGFloat)? {
        guard let layout = collectionViewLayout as? TranscriptLayout<String>,
              let scroll = enclosingScrollView else { return nil }
        let clip = scroll.contentView.bounds
        return (layout, clip.minY + scroll.contentInsets.top,
                clip.height - scroll.contentInsets.top - scroll.contentInsets.bottom)
    }

    private func rows(around band: (layout: TranscriptLayout<String>, top: CGFloat, height: CGFloat)) -> [String: CGRect] {
        let reach = CGRect(x: 0, y: band.top - band.height, width: .greatestFiniteMagnitude, height: band.height * 3)
        var rows: [String: CGRect] = [:]
        for item in band.layout.transcript.items where item.frame.intersects(reach) {
            rows[item.id] = item.frame.offsetBy(dx: 0, dy: -band.top)
        }
        return rows
    }

    func benchmarkScrollGeometry() -> BenchmarkScrollGeometry? {
        guard let band else { return nil }
        let rows = rows(around: band)
        guard let first = rows.filter({ $0.value.maxY > 0 && $0.value.minY < band.height })
            .min(by: { $0.value.minY < $1.value.minY }) else { return nil }
        return BenchmarkScrollGeometry(firstVisibleRow: first.key, rowTops: rows.mapValues(\.minY))
    }

    func benchmarkPlaceSnapshot() -> BenchmarkPlace? {
        guard let band else { return nil }
        return BenchmarkPlace(rows: rows(around: band), viewportHeight: band.height)
    }
}
#endif
