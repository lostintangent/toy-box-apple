import Observation
import SwiftUI
import ToyBoxKit
import TranscriptKit
import UIKit

/// The conversation's side of its list: the transcript that holds the reader's place, the targets the
/// conversation asks for, and what the list reports back. Each target waits in the transcript until the
/// list can land it, so the conversation never waits for the list.
@MainActor
@Observable
final class TranscriptListLink {
    @ObservationIgnored let layout = TranscriptLayout<String>()
    /// Jump to Latest shows while this is false.
    private(set) var isAtEnd = true
    /// Older history loads while this is true.
    private(set) var wantsEarlierRows = false
    @ObservationIgnored private var reportsSoon = false

    /// Whether a landing, a reveal or the reader has placed the conversation yet.
    var hasLanded: Bool { layout.transcript.intent != .open }

    /// The first landing, which does nothing once a reveal or the reader placed the conversation.
    func open(at id: String?, pinned: Bool) {
        layout.transcript.open(at: id, pinned: pinned)
        layout.collectionView?.setNeedsLayout()
    }

    func scrollTo(_ id: String, padding: CGFloat) {
        layout.transcript.scrollTo(id, padding: padding)
        layout.collectionView?.setNeedsLayout()
    }

    func scrollToEnd() {
        layout.transcript.scrollToEnd()
        layout.collectionView?.setNeedsLayout()
    }

    /// Show More or Show Less, before the row changes height.
    func setExpanded(_ isExpanded: Bool, forRow id: String) {
        layout.transcript.setExpanded(isExpanded, forItem: id)
    }

    /// Publishes after the pass that changed them, so the list never changes the conversation's state
    /// while SwiftUI lays it out.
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

/// The phone's transcript: UIKit's list stacked from the bottom, each row a hosted SwiftUI view, laid
/// out by `TranscriptLayout`, which keeps the reader's place through every measure, page, inset and
/// resize. Only the link's targets write the scroll, once each. Each row is a value compared with the
/// one it replaces, so an update redraws only the rows that changed. A cell shows rows of one kind, so
/// a reused cell updates the views it built for the last row instead of building new ones. It's UIKit's
/// list because `LazyVStack`'s estimates opened channels blank, shaking or short on the Duo, and paging
/// up through it stuttered 166 times over 50 ms where this list stuttered 3 times.
struct TranscriptList<Row: View & Equatable, Kind: Hashable & CaseIterable>: UIViewControllerRepresentable {
    /// Top to bottom.
    let rows: [Row]
    /// Rows of a kind draw the same views, so their cells reuse them.
    let kind: (Row) -> Kind
    /// Each row's place in the transcript.
    let item: (Row) -> Transcript<String>.Item
    /// Changes when the rows are a different set, like another Message View.
    let viewID: AnyHashable
    /// The bars' and keyboard's insets, which the rows scroll under.
    let insets: EdgeInsets
    let isFinding: Bool
    let link: TranscriptListLink

    func makeUIViewController(context: Context) -> TranscriptListController<Row, Kind> {
        TranscriptListController(link: link)
    }

    func updateUIViewController(_ controller: TranscriptListController<Row, Kind>, context: Context) {
        controller.update(self, environment: context.environment)
    }

    static func dismantleUIViewController(_ controller: TranscriptListController<Row, Kind>, coordinator: ()) {
        controller.detachRows()
    }
}

final class TranscriptListController<Row: View & Equatable, Kind: Hashable & CaseIterable>: UIViewController,
    UICollectionViewDelegate {
    /// The space above the first row, below the top bar.
    private static var topPadding: CGFloat { 12 }

    private let link: TranscriptListLink
    private var layout: TranscriptLayout<String> { link.layout }
    private lazy var collectionView = TranscriptCollectionView(frame: .zero, collectionViewLayout: layout)
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private var viewID: AnyHashable?
    private var kind: ((Row) -> Kind)?
    private var rows: [String: Row] = [:]
    private var environment = EnvironmentValues()
    private var drawing: RowEnvironment?
    private var isScrollingToTop = false

    init(link: TranscriptListLink) {
        self.link = link
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func loadView() { view = collectionView }

    override func viewDidLoad() {
        super.viewDidLoad()
        layout.transcript.bottomPadding = TranscriptSpacing.end
        layout.transcript.scrollEndThreshold = TranscriptSpacing.following
        collectionView.backgroundColor = .clear
        collectionView.accessibilityIdentifier = "conversation-transcript"
        collectionView.keyboardDismissMode = .interactive
        collectionView.alwaysBounceVertical = true
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.selfSizingInvalidation = .disabled
        collectionView.topEdgeEffect.style = .soft
        collectionView.delegate = self
        // Rows sit above this, so only a tap below the last one, in a short conversation, reaches it.
        collectionView.backgroundView = UIView()
        collectionView.backgroundView?.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard)))
        let registrations = Dictionary(uniqueKeysWithValues: Kind.allCases.map { kind in
            (kind, UICollectionView.CellRegistration<TranscriptCell<TranscriptCellContent<Row>>, String> {
                [weak self] cell, _, id in
                guard let self, let content = self.content(id) else { return }
                cell.show(content, id: id, layout: self.layout, in: self)
            })
        })
        dataSource = .init(collectionView: collectionView) { [weak self] collectionView, indexPath, id in
            let kind = self?.rows[id].flatMap { row in self?.kind?(row) } ?? Kind.allCases.first!
            return collectionView.dequeueConfiguredReusableCell(using: registrations[kind]!, for: indexPath, item: id)
        }
        // A cold open resolves against the rows and size this pass lays out, before `prepare()` runs.
        collectionView.willLayout = { [weak self] in
            guard let layout = self?.layout else { return false }
            layout.applyPendingItems()
            layout.updateVisibleSize()
            return layout.transcript.resolveIntent()
        }
        collectionView.didLayout = { [weak self] in self?.link.report() }
        collectionView.didAccessibilityScroll = { [weak self] in self?.readerScrolled(isScrolling: false) }
        setContentScrollView(collectionView, for: .all)
    }

    private func content(_ id: String) -> TranscriptCellContent<Row>? {
        rows[id].map {
            TranscriptCellContent(row: $0, environment: environment) { [weak self] height in
                self?.rowChangedHeight(height, id: id)
            }
        }
    }

    /// A shown row whose content changed height, like text that rewraps or an image that loads, takes its
    /// new height in this pass.
    private func rowChangedHeight(_ height: CGFloat, id: String) {
        guard let index = layout.transcript.items.firstIndex(where: { $0.id == id }) else { return }
        layout.updateHeight(ceil(height), forItemAt: index)
    }

    func update(_ list: TranscriptList<Row, Kind>, environment: EnvironmentValues) {
        let previousViewID = viewID
        viewID = list.viewID
        kind = list.kind
        let items = list.rows.map(list.item)
        let rows = Dictionary(zip(items.map(\.id), list.rows), uniquingKeysWith: { first, _ in first })
        let drawing = RowEnvironment(environment)
        let resizesRows = self.drawing.map(drawing.resizesRows) ?? false
        // A row that stays and draws differently, or every row when what they draw around them changed.
        let changed = drawing != self.drawing
            ? self.rows.keys.filter { rows[$0] != nil }
            : self.rows.compactMap { id, row in rows[id].flatMap { $0 != row ? id : nil } }
        // A row that changed kind needs a cell of its new kind, so it reloads instead.
        let changes = Changes(reloaded: changed.filter { list.kind(self.rows[$0]!) != list.kind(rows[$0]!) },
                              all: changed)
        self.rows = rows
        self.environment = environment
        self.drawing = drawing
        if resizesRows {
            // Before the rows take the change, so each measures once at its new size and keeps the
            // reader's passage as it does.
            layout.transcript.invalidateHeights()
        }
        // Find pauses following, and closing it catches up unless the reader moved meanwhile.
        layout.transcript.followsOnAppend = !list.isFinding
        let rowsChanged = items.map(\.id) != layout.transcript.items.map(\.id)
        if rowsChanged {
            apply(items, changing: changes, usingReloadData: previousViewID.map { $0 != list.viewID } ?? false)
        } else if !changed.isEmpty {
            var snapshot = dataSource.snapshot()
            changes.apply(to: &snapshot)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        let insets = UIEdgeInsets(top: list.insets.top + Self.topPadding, left: 0, bottom: list.insets.bottom, right: 0)
        let insetsChanged = collectionView.contentInset != insets
        if insetsChanged {
            collectionView.contentInset = insets
            collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(top: list.insets.top, left: 0,
                                                                         bottom: list.insets.bottom, right: 0)
        }
        let margins = NSDirectionalEdgeInsets(top: 0, leading: list.insets.leading, bottom: 0,
                                              trailing: list.insets.trailing)
        let marginsChanged = layout.margins != margins
        layout.margins = margins
        if rowsChanged || insetsChanged || marginsChanged {
            layout.updateVisibleSize()
            layout.keepPlace()
        }
        // A target waiting in the transcript lands in the next layout pass.
        collectionView.setNeedsLayout()
        link.report()
    }

    /// What rows read from the environment around the list, copied as values. A stored
    /// `EnvironmentValues` reads values that come from UIKit's traits, like the text size and color
    /// scheme, as they are now, so it always matches the next one.
    private struct RowEnvironment: Equatable {
        let dynamicTypeSize: DynamicTypeSize
        let legibilityWeight: LegibilityWeight?
        let colorScheme: ColorScheme
        let colorSchemeContrast: ColorSchemeContrast
        let displayScale: CGFloat
        let horizontalSizeClass: UserInterfaceSizeClass?
        let layoutDirection: LayoutDirection
        let locale: Locale
        let timeZone: TimeZone
        let calendar: Calendar
        let reduceMotion: Bool
        let voiceOver: Bool

        init(_ environment: EnvironmentValues) {
            dynamicTypeSize = environment.dynamicTypeSize
            legibilityWeight = environment.legibilityWeight
            colorScheme = environment.colorScheme
            colorSchemeContrast = environment.colorSchemeContrast
            displayScale = environment.displayScale
            horizontalSizeClass = environment.horizontalSizeClass
            layoutDirection = environment.layoutDirection
            locale = environment.locale
            timeZone = environment.timeZone
            calendar = environment.calendar
            reduceMotion = environment.accessibilityReduceMotion
            voiceOver = environment.accessibilityVoiceOverEnabled
        }

        /// A new text size or Bold Text changes how text wraps, so every row measures again.
        func resizesRows(from old: Self) -> Bool {
            dynamicTypeSize != old.dynamicTypeSize || legibilityWeight != old.legibilityWeight
        }
    }

    /// The rows that stay and draw differently. UIKit reconfigures each in its cell, shown or built
    /// ahead, except one that changed kind, which takes a new cell of its kind. Every other cell keeps
    /// what it draws.
    private struct Changes {
        let reloaded: [String]
        let all: [String]

        func apply(to snapshot: inout NSDiffableDataSourceSnapshot<Int, String>) {
            let reloaded = Set(reloaded)
            snapshot.reconfigureItems(all.filter { !reloaded.contains($0) })
            snapshot.reloadItems(Array(reloaded))
        }
    }

    /// Applies a new set of rows, and gives the rows in `changes` their new values.
    private func apply(_ rows: [Transcript<String>.Item], changing changes: Changes, usingReloadData: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(rows.map(\.id))
        if !usingReloadData { changes.apply(to: &snapshot) }
        layout.willApply(rows, usingReloadData: usingReloadData)
        if usingReloadData {
            // A different view is a new list, so the old offset goes with it. Left past the new
            // content's end, UIKit would animate it back while the layout lands.
            collectionView.write(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top))
            dataSource.applySnapshotUsingReloadData(snapshot)
        } else {
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        layout.applyPendingItems()
    }

    // MARK: The reader

    /// A finger on the list, its coast, the status bar's scroll to the top or an accessibility scroll.
    private var isReaderScrolling: Bool {
        collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating || isScrollingToTop
            || collectionView.isAccessibilityScrolling
    }

    private func readerScrolled(isScrolling: Bool) {
        guard !layout.transcript.items.isEmpty, layout.transcript.visibleSize.height > 0 else { return }
        let y = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        layout.transcript.didScroll(to: CGPoint(x: 0, y: y), isScrolling: isScrolling)
        link.report()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Only the reader moves the place. Anything else UIKit does to the offset, like clamping it to
        // a new inset or to the App Switcher's snapshot size, leaves the place for the layout to keep.
        let pixel = 1 / max(collectionView.traitCollection.displayScale, 1)
        guard !collectionView.isWriting, isReaderScrolling,
              abs(collectionView.contentOffset.y - layout.targetContentOffset.y) >= pixel else { return }
        readerScrolled(isScrolling: true)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { readerScrolled(isScrolling: false) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { readerScrolled(isScrolling: false) }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard collectionView.isAccessibilityScrolling else { return }
        collectionView.isAccessibilityScrolling = false
        readerScrolled(isScrolling: false)
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        isScrollingToTop = true
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        isScrollingToTop = false
        readerScrolled(isScrolling: false)
    }

    @objc private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    func detachRows() {
        for child in children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
    }
}

/// A row in the environment of the conversation around the list, which hosted rows don't inherit, at its
/// own height for the cell's width, which it reports as it changes.
struct TranscriptCellContent<Row: View>: View {
    let row: Row
    let environment: EnvironmentValues
    let changedHeight: (CGFloat) -> Void

    var body: some View {
        row.environment(\.self, environment)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: \.size.height, action: changedHeight)
    }
}

/// Lands a waiting target in each layout pass: it resolves and writes before the pass, so a cold
/// open lays out its first cells at the target.
final class TranscriptCollectionView: UICollectionView {
    var willLayout: (() -> Bool)?
    var didLayout: (() -> Void)?
    /// Set around the list's own write, which is never the reader's scroll.
    private(set) var isWriting = false
    /// From an accessibility scroll until its offset lands, since VoiceOver's scroll is the reader's.
    var isAccessibilityScrolling = false
    /// An accessibility scroll that landed without animating.
    var didAccessibilityScroll: (() -> Void)?

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        isAccessibilityScrolling = true
        let scrolled = super.accessibilityScroll(direction)
        // An animated scroll ends in `scrollViewDidEndScrollingAnimation`.
        guard !scrolled || !isScrollAnimating else { return scrolled }
        isAccessibilityScrolling = false
        if scrolled { didAccessibilityScroll?() }
        return scrolled
    }

    override func layoutSubviews() {
        let resolved = willLayout?() ?? false
        guard let layout = collectionViewLayout as? TranscriptLayout<String>,
              resolved || layout.transcript.intent != nil && visibleCells.isEmpty else { return layOut() }
        // The pass that lands a write, and the pass that first brings rows on screen while one waits, like
        // an open waiting for its channel to reconnect, ignore any animation around them. That only
        // matters when a conversation opens inside another view's animation, which today is only the
        // unfolded Duo in portrait, whose sidebar slides away as the conversation opens. It would animate
        // the jump from the old offset, fly in the rows built partway and grow each new row's content from
        // nothing. Everywhere else no animation is running, so this changes nothing, and every other pass,
        // like the keyboard's or rotation's, animates as before. The rows size their content here,
        // instead of in the next pass, so each still sizes once.
        UIView.performWithoutAnimation {
            // Before the first pass, the target is where the pass builds its cells.
            if resolved { write(layout.targetContentOffset) }
            layOut()
            for cell in visibleCells { cell.layoutIfNeeded() }
        }
    }

    private func layOut() {
        super.layoutSubviews()
        didLayout?()
    }

    /// The list's own scroll, which also stops a coasting flick, unlike `contentOffset =`.
    func write(_ offset: CGPoint) {
        isWriting = true
        setContentOffset(offset, animated: false)
        isWriting = false
    }
}

/// Hosts its row in a controller that ignores the safe area, since the list insets rows itself. A
/// hosted row would otherwise pad itself by whatever bar it overlaps, and change height as it
/// scrolls under one. Rows size at the list's width, so a row's first measure is its final height, and
/// a row whose content changes after it shows reports its new height.
final class TranscriptCell<Content: View>: UICollectionViewCell {
    private var host: UIHostingController<Content>?
    private(set) var id: String?
    private weak var layout: TranscriptLayout<String>?

    func show(_ content: Content, id: String, layout: TranscriptLayout<String>, in parent: UIViewController) {
        self.id = id
        self.layout = layout
        if let host {
            host.rootView = content
            return
        }
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        parent.addChild(host)
        contentView.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: contentView.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])
        host.didMove(toParent: parent)
        self.host = host
    }

    /// The row's height at a width, asked of its content directly, since the cell's own fitting size can
    /// be stale for a reused cell in a live layout pass.
    func height(forWidth width: CGFloat) -> CGFloat {
        guard let host else { return bounds.height }
        return ceil(host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutAttributes {
        let fitted = attributes.copy() as! UICollectionViewLayoutAttributes
        fitted.size.height = height(forWidth: attributes.size.width)
        if abs(fitted.size.height - attributes.size.height) < 0.5 {
            layout?.itemFitsItsHeight(at: attributes.indexPath.item)
        }
        return fitted
    }
}
