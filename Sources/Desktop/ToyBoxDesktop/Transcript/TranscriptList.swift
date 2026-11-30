import AppKit
import Observation
import SwiftUI
import ToyBoxClient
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
        collectionView.register(TranscriptListItem<TranscriptCellContent<Row>>.self,
                                forItemWithIdentifier: TranscriptListItem<TranscriptCellContent<Row>>.identifier)
        dataSource = .init(collectionView: collectionView) { [weak self] collectionView, indexPath, id in
            let item = collectionView.makeItem(withIdentifier: TranscriptListItem<TranscriptCellContent<Row>>.identifier,
                                               for: indexPath)
            if let self, let item = item as? TranscriptListItem<TranscriptCellContent<Row>>,
               let content = self.content(id) {
                item.show(content, id: id, version: self.version)
            }
            return item
        }
        layout.transcript.bottomPadding = TranscriptPlacement.endClearance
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
        collectionView.didLayout = { [weak self] in
            guard let self else { return }
            let clip = scrollView.contentView.bounds.origin.y
            let target = layout.targetContentOffset.y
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
        TranscriptListItemCost.countUpdate(reshows: collectionView.visibleItems().count)
        let previous = self.list
        self.list = list
        self.environment = environment
        version += 1
        let rowsChanged = list.rows.map(\.id) != layout.transcript.items.map(\.id)
        if rowsChanged { apply(list.rows, usingReloadData: previous.map { $0.viewID != list.viewID } ?? false) }
        let insets = NSEdgeInsets(top: list.insets.top + Self.topPadding, left: 0, bottom: list.insets.bottom, right: 0)
        let insetsChanged = !NSEdgeInsetsEqual(scrollView.contentInsets, insets)
        if insetsChanged {
            TranscriptListItemCost.log("insets \(list.insets) frame \(scrollView.convert(scrollView.bounds, to: nil)) window \(scrollView.window?.contentLayoutRect ?? .zero)")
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
            TranscriptListItemCost.note(String(format: "apply %d rows %.1f ms", rows.count,
                                               Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))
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
        collectionView.travelsUp = scrollView.contentView.bounds.origin.y < layout.targetContentOffset.y
        TranscriptListItemCost.log("reader clip \(scrollView.contentView.bounds.origin.y) target \(layout.targetContentOffset.y) inLayout \(collectionView.isLayingOut) live \(isLiveScrolling) doc \(collectionView.frame.height) intent \(String(describing: layout.transcript.intent)) place \(layout.transcript.place)")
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
        row.environment(\.self, environment).id(TranscriptListSpike.dropsIdentity ? AnyHashable(0) : AnyHashable(id))
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { resize(id, $0.height) }
    }
}

/// Lands a waiting target in each layout pass, as on the phone.
final class TranscriptCollectionView: NSCollectionView {
    var willLayout: (() -> Bool)?
    var write: (() -> Void)?
    var didLayout: (() -> Void)?
    var isWriting = false

    var isLayingOut = false

    /// Whether the reader last scrolled up, which the list sets, since the clip also moves when rows
    /// above change height.
    var travelsUp = false

    /// AppKit grows the overdraw a little each idle turn, mostly below the clip. Scrolling up, the same
    /// growth goes above it instead, so the rows the reader is moving toward are built and measured
    /// before they arrive.
    override func prepareContent(in rect: NSRect) {
        let visible = visibleRect
        guard !TranscriptListSpike.preparesAsAppKit, rect.contains(visible) else {
            super.prepareContent(in: rect)
            TranscriptListItemCost.notePrepared(proposed: rect, visible: visible, prepared: preparedContentRect, up: travelsUp)
            return
        }
        // AppKit's proposal grows behind the travel, so its growth is turned to face it, a step per turn
        // at most so each idle turn builds about a row.
        let above = visible.minY - rect.minY, below = rect.maxY - visible.maxY
        let prepared = preparedContentRect.intersects(visible) ? preparedContentRect : visible
        let current = max(travelsUp ? visible.minY - prepared.minY : prepared.maxY - visible.maxY, 0)
        let ahead = min(max(above, below), current + TranscriptListSpike.prepareStep)
        let top = travelsUp ? max(visible.minY - ahead, bounds.minY) : visible.minY
        let bottom = travelsUp ? visible.maxY : min(visible.maxY + ahead, bounds.maxY)
        super.prepareContent(in: NSRect(x: rect.minX, y: top, width: rect.width, height: bottom - top))
        TranscriptListItemCost.notePrepared(proposed: rect, visible: visible, prepared: preparedContentRect, up: travelsUp)
    }

    override func layout() {
        isLayingOut = true
        defer { isLayingOut = false }
        let start = DispatchTime.now().uptimeNanoseconds
        let resolved = willLayout?() ?? false
        if resolved { write?() }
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
    static var identifier: NSUserInterfaceItemIdentifier { .init("transcript-row") }
    private var host: NSHostingController<Content>?
    private(set) var id: String?
    private(set) var version = 0

    override func loadView() { view = TranscriptListItemView() }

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
        // A row has no toolbar or title to hand the window.
        host.sceneBridgingOptions = []
        if TranscriptListSpike.rendersTwice {
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.width, .height]
        }
        view.addSubview(host.view)
        self.host = host
    }

    /// The host takes only a measured row's frame, so it lays out and renders once, at the row's true
    /// size, rather than once at the estimate and again when the measure lands.
    private func place(_ size: CGSize) {
        guard !TranscriptListSpike.rendersTwice, let host, host.view.frame.size != size else { return }
        host.view.frame = CGRect(origin: .zero, size: size)
    }

    override func apply(_ attributes: NSCollectionViewLayoutAttributes) {
        super.apply(attributes)
        if let layout = collectionView?.collectionViewLayout as? TranscriptLayout<String>,
           let index = attributes.indexPath?.item, layout.transcript.items.indices.contains(index),
           layout.transcript.items[index].isMeasured {
            place(attributes.size)
        }
    }

    override func preferredLayoutAttributesFitting(_ attributes: NSCollectionViewLayoutAttributes)
        -> NSCollectionViewLayoutAttributes {
        guard let host else { return attributes }
        // A measured row reports its own changes, so only a row's first appearance is sized here.
        if let collectionView, let layout = collectionView.collectionViewLayout as? TranscriptLayout<String>,
           let index = attributes.indexPath?.item, layout.transcript.items.indices.contains(index) {
            let measured = layout.transcript.items[index].isMeasured
            TranscriptListItemCost.classify(measured: measured, visible: attributes.frame.intersects(collectionView.visibleRect))
            if measured {
                place(attributes.size)
                return attributes
            }
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let height = host.sizeThatFits(in: CGSize(width: attributes.size.width, height: .greatestFiniteMagnitude)).height
        TranscriptListItemCost.record(DispatchTime.now().uptimeNanoseconds - start)
        let preferred = attributes.copy() as! NSCollectionViewLayoutAttributes
        preferred.size.height = ceil(height)
        place(preferred.size)
        return preferred
    }
}

/// Times the hosted row's own layout and render pass, which AppKit runs after the collection view's.
final class TranscriptListItemView: NSView {
    override func layout() {
        super.layout()
        let start = DispatchTime.now().uptimeNanoseconds
        for subview in subviews { subview.layoutSubtreeIfNeeded() }
        TranscriptListItemCost.recordRender(DispatchTime.now().uptimeNanoseconds - start)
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
        let path = "/tmp/tbm-transcript-t1498s/list.log"
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()

    /// Logs a measurement to stderr and the spike's log file, which outlives the benchmark's logs.
    static func note(_ line: String) {
        log(line)
        file?.seekToEndOfFile()
        file?.write(Data("\(line)\n".utf8))
    }

    static var sizedSinceLayout = (count: 0, nanoseconds: UInt64(0))

    static var kinds = (measured: 0, offscreen: 0)

    private static var lastPrepared = ""

    static func notePrepared(proposed: NSRect, visible: NSRect, prepared: NSRect, up: Bool) {
        let line = String(format: "prepare %@ proposed %d above %d below, prepared %d above %d below",
                          up ? "up" : "down", Int(visible.minY - proposed.minY), Int(proposed.maxY - visible.maxY),
                          Int(visible.minY - prepared.minY), Int(prepared.maxY - visible.maxY))
        guard line != lastPrepared else { return }
        lastPrepared = line
        note(line)
    }

    static func classify(measured: Bool, visible: Bool) {
        if measured { kinds.measured += 1 }
        if !visible { kinds.offscreen += 1 }
    }

    static func takeSized() -> String {
        defer { sizedSinceLayout = (0, 0); kinds = (0, 0) }
        return String(format: "%d rows sized in %.1f ms (%d already measured, %d offscreen)", sizedSinceLayout.count,
                      Double(sizedSinceLayout.nanoseconds) / 1e6, kinds.measured, kinds.offscreen)
    }

    private static var updates = (count: 0, reshows: 0)
    private static var renders: [UInt64] = []

    static func countUpdate(reshows: Int) {
        updates.count += 1
        updates.reshows += reshows
        if updates.count % 50 == 0 { note("updates \(updates.count), visible rows reshown \(updates.reshows)") }
    }

    static func recordRender(_ nanoseconds: UInt64) {
        guard nanoseconds > 20_000 else { return }
        renders.append(nanoseconds)
        guard renders.count % 50 == 0 else { return }
        let sorted = renders.sorted()
        let ms = { (value: UInt64) in String(format: "%.2f", Double(value) / 1_000_000) }
        note("rendered \(renders.count) rows, median \(ms(sorted[sorted.count / 2])) ms, p90 \(ms(sorted[sorted.count * 9 / 10])) ms, max \(ms(sorted.last!)) ms")
    }

    static func record(_ nanoseconds: UInt64) {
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
    /// `-appkit` leaves the overdraw to AppKit, for comparing with building ahead.
    static let preparesAsAppKit = UserDefaults.standard.string(forKey: "TranscriptList")?.hasSuffix("-appkit") == true
    /// `-noid` reuses a host's row state for the next message, to measure what the identity reset costs.
    static let dropsIdentity = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-noid") == true
    /// `-twopass` lets each host follow its item's frame, rendering at the estimate first.
    static let rendersTwice = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-twopass") == true
    /// How far one idle turn grows the rows built ahead, from `TranscriptListPrepareStep`.
    static let prepareStep: CGFloat = {
        let step = UserDefaults.standard.double(forKey: "TranscriptListPrepareStep")
        return step > 0 ? step : 80
    }()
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
