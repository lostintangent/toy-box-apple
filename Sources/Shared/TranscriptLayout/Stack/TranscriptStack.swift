import CoreGraphics
import Foundation

/// A bottom-anchored stack of variable-height rows and the reader's place in it. An app applies rows
/// and reports the reader's scrolls, and a collection view layout reads frames and the offset back.
///
/// Positions are in the stack's own coordinates: `contentOffset.y` is the top of the visible band,
/// which runs for `visibleSize.height`, so a layout adds its scroll view's top inset to convert.
public struct TranscriptStack<ID: Hashable>: Equatable {

    public struct Row: Equatable {
        public let id: ID
        /// Ignored once the row measures.
        public let estimatedHeight: CGFloat
        /// False for rows a reader can't be on, like a loading row, an empty state or a divider. A
        /// target may still name any row.
        public let holdsPlace: Bool
        /// A row owns the gap below it, so it only ever changes at its bottom.
        public internal(set) var frame: CGRect
        public internal(set) var measurement = Measurement.estimated

        /// False until the row measures, and again after Show More, `invalidateHeights()` or a new width.
        public var isMeasured: Bool { measurement == .measured }

        public init(id: ID, estimatedHeight: CGFloat, holdsPlace: Bool = true) {
            self.id = id
            self.estimatedHeight = estimatedHeight
            self.holdsPlace = holdsPlace
            frame = CGRect(x: 0, y: 0, width: 0, height: estimatedHeight)
        }
    }

    /// What a row's height is, which decides how its next measure moves the reader.
    public enum Measurement: Hashable, Sendable {
        /// Never measured. Its first measure scales the reader's passage inside it.
        case estimated
        case measured
        /// Measured at an old width or text size, so it reflows like an estimate.
        case stale
        /// Show More or Show Less, which holds the row's top wherever it is.
        case toggled
    }

    /// Where the reader is. Never a scroll offset, so pages and new widths can't stale it.
    public enum Place: Hashable {
        /// Following the end.
        case end
        /// Reading: the band's top sits `offset` below the row's top.
        case row(ID, offset: CGFloat)
        /// A row's top stays put while it grows, and appends never follow.
        case pinned(ID)
        /// Following paused at the end: appends don't move it, and resuming goes to the end.
        case paused(ID, offset: CGFloat)

        public var id: ID? {
            switch self {
            case .end: nil
            case let .row(id, _), let .pinned(id), let .paused(id, _): id
            }
        }
    }

    /// The one write waiting to land.
    public enum Intent: Hashable {
        /// The first landing, until the app names its row.
        case open
        case place(Place)
    }

    // MARK: Properties the app sets

    /// The scroll view's visible size, less its insets. A shrink checks `isAtEnd`, and a new width
    /// marks every height stale.
    public var visibleSize: CGSize = .zero {
        didSet { visibleSizeChanged(from: oldValue) }
    }

    /// Space below the last row, part of `contentSize`, so `.end` includes it.
    public var bottomPadding: CGFloat = 0

    /// Whether appends at the end follow. Turning it off pauses following at the end, and turning
    /// it back on catches up.
    public var followsOnAppend = true {
        didSet { followingChanged(from: oldValue) }
    }

    public var scrollEndThreshold: CGFloat = 48

    // MARK: State

    public private(set) var rows: [Row] = []
    /// A finger on the list, or its coast.
    public private(set) var isScrolling = false
    public private(set) var place: Place = .end
    public private(set) var intent: Intent? = .open
    private var indexes: [ID: Int] = [:]

    public init() {}

    // MARK: Targets

    /// The first landing, on a row or at the end. Only while `.open` waits, so a reader who
    /// scrolled first keeps their place.
    public mutating func open(at id: ID?, pinned: Bool = false) {
        guard intent == .open else { return }
        intent = .place(id.map { pinned ? .pinned($0) : .row($0, offset: 0) } ?? .end)
    }

    /// Puts a row's top `padding` below the band's top, or as near as the end allows.
    public mutating func scrollTo(_ id: ID, padding: CGFloat = 0) {
        intent = .place(.row(id, offset: -padding))
    }

    public mutating func scrollToEnd() {
        intent = .place(.end)
    }

    /// Lands the waiting intent once it can: its row is in `rows`, `.end` needs any row, and the size
    /// isn't zero. It returns true when the list should write `contentOffset`, even if it already
    /// reads as the target, since the write also stops a coasting flick.
    public mutating func resolveIntent() -> Bool {
        guard case let .place(target)? = intent, visibleSize.height > 0 else { return false }
        if let id = target.id {
            guard indexes[id] != nil else { return false }
        } else if rows.isEmpty {
            return false
        }
        intent = nil
        isScrolling = false
        place = target == .end && !followsOnAppend ? (pausedAtEnd() ?? .end) : target
        return true
    }

    // MARK: The reader

    /// The reader's own scroll, to a band whose top is `contentOffset.y`. Resting exactly at the end
    /// follows. Anywhere else, or under a finger, it's the row the band anchors.
    public mutating func didScroll(to contentOffset: CGPoint, isScrolling: Bool) {
        self.isScrolling = isScrolling
        intent = nil
        let y = contentOffset.y
        if !isScrolling, followsOnAppend, endY(visibleSize.height) - y <= 0.5 {
            place = .end
        } else if let anchor = anchor(at: y) {
            place = .row(anchor.id, offset: y - anchor.minY)
        }
    }

    /// Show More and Show Less keep the row's top where it is, and Show Less brings a top that
    /// scrolled above the band back into view. The row measures again at its new height.
    public mutating func setExpanded(_ isExpanded: Bool, forRow id: ID) {
        guard let index = indexes[id] else { return }
        let offset = contentOffset.y - rows[index].frame.minY
        intent = nil
        place = .row(id, offset: isExpanded ? offset : min(offset, 0))
        rows[index].measurement = .toggled
    }

    // MARK: Rows and heights

    /// New rows, like a page, an arrival or a delete. The place's row keeps its place, or the
    /// nearest survivor keeps its spot on screen. A reader at the end follows a new last row.
    public mutating func apply(_ rows: [Row]) {
        let y = contentOffset.y
        let wasAtEnd = isAtEnd
        let oldIDs = indexes
        let oldLast = lastHoldingIndex.map { self.rows[$0].id }
        var place = place
        let incoming = Set(rows.map(\.id))
        if let id = place.id, !incoming.contains(id) {
            place = survivor(of: id, in: incoming, at: y).map { survivor in
                if case .paused = place { .paused(survivor.id, offset: y - survivor.minY) }
                else { .row(survivor.id, offset: y - survivor.minY) }
            } ?? .end
        }
        replaceRows(with: rows)
        if place == .end, !followsOnAppend {
            place = pausedAtEnd() ?? .end
        } else if case .row = place, wasAtEnd, followsOnAppend, !isScrolling,
                  let last = lastHoldingIndex.map({ self.rows[$0].id }), last != oldLast, oldIDs[last] == nil {
            place = .end
        }
        self.place = place
    }

    /// A different set of rows, like another Message View. A reader at the end stays at the end.
    /// Otherwise the first row in the band that's still here keeps its spot on screen, or else the
    /// reader goes to the end.
    public mutating func applyUsingReloadData(_ rows: [Row]) {
        let y = contentOffset.y
        let incoming = Set(rows.map(\.id))
        let kept = bandAnchors(at: y).first { incoming.contains($0.id) }
        // Following, or following paused for Find.
        let wasAtTheEnd = switch place { case .end, .paused: true; default: false }
        replaceRows(with: rows)
        if wasAtTheEnd {
            place = followsOnAppend ? .end : (pausedAtEnd() ?? .end)
        } else if let kept {
            place = .row(kept.id, offset: y - kept.minY)
        } else if followsOnAppend || lastHoldingIndex == nil {
            place = .end
        } else if case let .paused(id, offset)? = pausedAtEnd() {
            place = .row(id, offset: offset)
        }
    }

    /// A row's measured height. A row above the place moves the content with it, and a row in the
    /// band grows downward.
    public mutating func updateHeight(_ height: CGFloat, forRow id: ID) {
        guard let index = indexes[id] else { return }
        let old = rows[index].frame.height
        let measurement = rows[index].measurement
        guard measurement != .measured || height != old else { return }
        let reflows = measurement == .estimated || measurement == .stale
        let wasAtEnd = isAtEnd
        rows[index].frame.size.height = height
        rows[index].measurement = .measured
        restack(from: index + 1)
        switch place {
        case let .row(placeID, offset) where placeID == id && reflows && offset > 0 && old > 0:
            // A reflowed row keeps the passage the reader was on.
            place = .row(id, offset: offset * height / old)
        case let .paused(placeID, offset) where placeID == id && reflows && offset > 0 && old > 0:
            place = .paused(id, offset: offset * height / old)
        case .row where wasAtEnd && measurement == .measured && height > old && followsOnAppend && !isScrolling
            && index == lastHoldingIndex:
            place = .end
        default:
            break
        }
    }

    /// Marks every height stale, like after a text size change. Each keeps its old height as its
    /// estimate until it measures again.
    public mutating func invalidateHeights() {
        for index in rows.indices where rows[index].measurement == .measured { rows[index].measurement = .stale }
    }

    // MARK: Derived

    /// The band's top that keeps the place. Under a finger it may sit past either edge.
    public var contentOffset: CGPoint {
        CGPoint(x: 0, y: offset(for: place, height: visibleSize.height))
    }

    public var contentSize: CGSize {
        CGSize(width: visibleSize.width, height: contentHeight)
    }

    /// The rows that intersect a rect of the content.
    public func rows(in rect: CGRect) -> ArraySlice<Row> {
        let first = firstIndex { rows[$0].frame.maxY > rect.minY }
        let end = firstIndex { rows[$0].frame.minY >= rect.maxY }
        return rows[first..<max(first, end)]
    }

    /// Whether the band is within `scrollEndThreshold` of the end.
    public var isAtEnd: Bool { isAtEnd(height: visibleSize.height) }

    /// Whether the band is within a screen and a half of the top, once nothing waits to land.
    public var wantsEarlierRows: Bool {
        intent == nil && visibleSize.height > 0 && !rows.isEmpty
            && contentOffset.y <= visibleSize.height * 1.5
    }

    // MARK: Transitions

    private mutating func visibleSizeChanged(from old: CGSize) {
        guard visibleSize != old else { return }
        if visibleSize.width != old.width {
            for index in rows.indices {
                rows[index].frame.size.width = visibleSize.width
                if old.width > 0, rows[index].measurement == .measured { rows[index].measurement = .stale }
            }
        }
        if case .row = place, visibleSize.height < old.height, old.height > 0, isAtEnd(height: old.height),
           followsOnAppend, !isScrolling {
            place = .end
        }
    }

    private mutating func followingChanged(from old: Bool) {
        guard followsOnAppend != old else { return }
        if !followsOnAppend {
            switch place {
            case .end:
                if let paused = pausedInBand() { place = paused }
            case .row where isAtEnd:
                if let paused = pausedInBand() { place = paused }
            default:
                break
            }
        } else if case .paused = place, intent == nil {
            intent = .place(.end)
        }
    }

    // MARK: Positions

    private var contentHeight: CGFloat { (rows.last?.frame.maxY ?? 0) + bottomPadding }

    private func endY(_ height: CGFloat) -> CGFloat { max(0, contentHeight - height) }

    private func isAtEnd(height: CGFloat) -> Bool {
        endY(height) - offset(for: place, height: height) <= scrollEndThreshold
    }

    private func offset(for place: Place, height: CGFloat) -> CGFloat {
        let end = endY(height)
        let y: CGFloat
        switch place {
        case .end:
            return end
        case let .row(id, offset), let .paused(id, offset):
            guard let index = indexes[id] else { return end }
            y = rows[index].frame.minY + offset
        case let .pinned(id):
            guard let index = indexes[id] else { return end }
            y = rows[index].frame.minY
        }
        return isScrolling ? y : min(end, max(0, y))
    }

    private var lastHoldingIndex: Int? { rows.lastIndex { $0.holdsPlace } }

    /// The rows the band could anchor, in order: those starting in the band, then the one covering
    /// its top.
    private func bandAnchors(at y: CGFloat) -> [(id: ID, minY: CGFloat)] {
        let band = rows(in: CGRect(x: 0, y: y, width: 0, height: visibleSize.height))
            .filter { $0.holdsPlace && $0.frame.height > 0 }
        return (band.filter { $0.frame.minY >= y } + band.filter { $0.frame.minY < y })
            .map { ($0.id, $0.frame.minY) }
    }

    /// The first row starting in the band, or the one covering its top, or else the nearest one.
    private func anchor(at y: CGFloat) -> (id: ID, minY: CGFloat)? {
        if let anchor = bandAnchors(at: y).first { return anchor }
        let after = firstIndex { rows[$0].frame.minY >= y }
        let row = rows[after...].first { $0.holdsPlace } ?? rows[..<after].last { $0.holdsPlace }
        return row.map { ($0.id, $0.frame.minY) }
    }

    /// The nearest row that stays, after the one that's leaving, else before it.
    private func survivor(of id: ID, in incoming: Set<ID>, at y: CGFloat) -> (id: ID, minY: CGFloat)? {
        guard let index = indexes[id] else { return nil }
        let stays = { (row: Row) in row.holdsPlace && incoming.contains(row.id) }
        let row = rows[(index + 1)...].first(where: stays) ?? rows[..<index].last(where: stays)
        return row.map { ($0.id, $0.frame.minY) }
    }

    private func pausedInBand() -> Place? {
        let y = contentOffset.y
        return anchor(at: y).map { .paused($0.id, offset: y - $0.minY) }
    }

    private func pausedAtEnd() -> Place? {
        guard let index = lastHoldingIndex else { return nil }
        return .paused(rows[index].id, offset: endY(visibleSize.height) - rows[index].frame.minY)
    }

    // MARK: Storage

    /// Takes new rows, keeping each known row's height, measured or not, over its new estimate.
    private mutating func replaceRows(with incoming: [Row]) {
        var next = incoming
        for index in next.indices {
            next[index].frame.size.width = visibleSize.width
            guard let old = indexes[next[index].id] else { continue }
            next[index].frame.size.height = rows[old].frame.height
            next[index].measurement = rows[old].measurement
        }
        rows = next
        indexes = Dictionary(next.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        restack(from: 0)
    }

    private mutating func restack(from start: Int) {
        guard start < rows.count else { return }
        var y = start > 0 ? rows[start - 1].frame.maxY : 0
        for index in start..<rows.count {
            rows[index].frame.origin.y = y
            y += rows[index].frame.height
        }
    }

    private func firstIndex(where predicate: (Int) -> Bool) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if predicate(mid) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}

extension TranscriptStack: Sendable where ID: Sendable {}
extension TranscriptStack.Row: Sendable where ID: Sendable {}
extension TranscriptStack.Place: Sendable where ID: Sendable {}
extension TranscriptStack.Intent: Sendable where ID: Sendable {}
