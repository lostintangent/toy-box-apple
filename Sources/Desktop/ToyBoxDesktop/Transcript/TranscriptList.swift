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
            if transcript.wantsEarlierItems != wantsEarlierRows { wantsEarlierRows = transcript.wantsEarlierItems }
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
            guard let layout = self?.layout else { return false }
            layout.applyPendingItems()
            layout.updateVisibleSize()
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

    private func content(_ id: String) -> TranscriptCellContent<Row>? {
        list.map { TranscriptCellContent(id: id, row: $0.row(id), environment: environment) }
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
            TranscriptListItemCost.log("insets \(list.insets) frame \(scrollView.convert(scrollView.bounds, to: nil)) window \(scrollView.window?.contentLayoutRect ?? .zero)")
            scrollView.contentInsets = insets
            scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        }
        if rowsChanged || insetsChanged {
            layout.updateVisibleSize()
            layout.keepPlace()
        }
        for item in collectionView.visibleItems() {
            guard let item = item as? TranscriptListItem<TranscriptCellContent<Row>>, let id = item.id,
                  item.version != version, let content = content(id) else { continue }
            item.show(content, id: id, version: version)
        }
        collectionView.needsLayout = true
        link.report()
    }

    private func apply(_ rows: [Transcript<String>.Item], usingReloadData: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(rows.map(\.id))
        layout.willApply(rows, usingReloadData: usingReloadData)
        dataSource.apply(snapshot, animatingDifferences: false)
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
        // The clip view clamps its origin to the document, which grows to the transcript's height after
        // the layout does, so a clamp short of the place isn't the reader.
        let clip = scrollView.contentView.bounds
        let lastOrigin = collectionView.frame.height - clip.height + scrollView.contentInsets.bottom
        let isClamped = layout.targetContentOffset.y > lastOrigin + 0.5 && clip.origin.y >= lastOrigin - 0.5
        guard !collectionView.isWriting, !collectionView.isLayingOut, !isClamped,
              layout.transcript.intent == nil || isLiveScrolling,
              abs(scrollView.contentView.bounds.origin.y - layout.targetContentOffset.y) >= 0.5 else { return }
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

    var body: some View {
        row.environment(\.self, environment).id(id)
    }
}

/// Lands a waiting target in each layout pass, as on the phone.
final class TranscriptCollectionView: NSCollectionView {
    var willLayout: (() -> Bool)?
    var write: (() -> Void)?
    var didLayout: (() -> Void)?
    var isWriting = false

    var isLayingOut = false

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        write?()
    }

    override func layout() {
        isLayingOut = true
        defer { isLayingOut = false }
        let resolved = willLayout?() ?? false
        if resolved { write?() }
        super.layout()
        write?()
        didLayout?()
    }
}

/// Hosts its row, sized at the list's width, so a row's first measure is its final height.
final class TranscriptListItem<Content: View>: NSCollectionViewItem {
    static var identifier: NSUserInterfaceItemIdentifier { .init("transcript-row") }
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
        let start = DispatchTime.now().uptimeNanoseconds
        let height = host.sizeThatFits(in: CGSize(width: attributes.size.width, height: .greatestFiniteMagnitude)).height
        TranscriptListItemCost.record(DispatchTime.now().uptimeNanoseconds - start)
        let preferred = attributes.copy() as! NSCollectionViewLayoutAttributes
        preferred.size.height = height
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

    static func record(_ nanoseconds: UInt64) {
        samples.append(nanoseconds)
        guard samples.count % 50 == 0 else { return }
        let sorted = samples.sorted()
        let ms = { (value: UInt64) in String(format: "%.2f", Double(value) / 1_000_000) }
        log("sized \(samples.count) rows, median \(ms(sorted[sorted.count / 2])) ms, p90 \(ms(sorted[sorted.count * 9 / 10])) ms")
    }
}

/// Spike t1492: `TOY_BOX_TRANSCRIPT_LIST=collection` shows the conversation on the collection view.
enum TranscriptListSpike {
    static let isEnabled = ProcessInfo.processInfo.environment["TOY_BOX_TRANSCRIPT_LIST"] == "collection"
}
