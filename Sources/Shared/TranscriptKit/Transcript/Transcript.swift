import CoreGraphics
import Foundation

/// A bottom-anchored stack of variable-height items and the reader's place in it. An app applies items
/// and reports the reader's scrolls, and a collection view layout reads frames and the offset back.
///
/// Positions are in the transcript's own coordinates: `contentOffset.y` is the top of the visible band,
/// which runs for `visibleSize.height`, so a layout adds its scroll view's top inset to convert.
public struct Transcript<ID: Hashable>: Equatable {

    public struct Item: Equatable {
        public let id: ID
        /// False for items a reader can't be on, like a loading item, an empty state or a divider. A
        /// target may still name any item.
        public let holdsPlace: Bool
        /// An item owns the gap below it, so it only ever changes at its bottom.
        public internal(set) var frame: CGRect
        public internal(set) var measurement = Measurement.estimated

        /// False until the item measures, and again after Show More, `invalidateHeights()` or a new width.
        public var isMeasured: Bool { measurement == .measured }

        /// `estimatedHeight` is the item's height until it measures.
        public init(id: ID, estimatedHeight: CGFloat, holdsPlace: Bool = true) {
            self.id = id
            self.holdsPlace = holdsPlace
            frame = CGRect(x: 0, y: 0, width: 0, height: estimatedHeight)
        }
    }

    /// What an item's height is, which decides how its next measure moves the reader.
    public enum Measurement: Hashable, Sendable {
        /// Not measured at the current width and text size. Its next measure scales the reader's
        /// passage inside it.
        case estimated
        case measured
        /// Show More or Show Less, which holds the item's top wherever it is.
        case toggled
    }

    /// Where the reader is. Never a scroll offset, so pages and new widths can't stale it.
    public enum Place: Hashable {
        /// Following the end.
        case end
        /// Reading: the band's top sits `offset` below the item's top.
        case item(ID, offset: CGFloat)
        /// An item's top stays put while it grows, and appends never follow.
        case pinned(ID)
        /// Following paused at the end: appends don't move it, and resuming goes to the end.
        case paused(ID, offset: CGFloat)

        public var id: ID? {
            switch self {
            case .end: nil
            case let .item(id, _), let .pinned(id), let .paused(id, _): id
            }
        }
    }

    /// The one write waiting to land.
    public enum Intent: Hashable {
        /// The first landing, until the app names its item.
        case open
        case place(Place)
    }

    // MARK: Properties the app sets

    /// The scroll view's visible size, less its insets. A shrink checks `isAtEnd`, and a new width
    /// returns every height to an estimate.
    public var visibleSize: CGSize = .zero {
        didSet { visibleSizeChanged(from: oldValue) }
    }

    /// Space below the last item, part of `contentSize`, so `.end` includes it.
    public var bottomPadding: CGFloat = 0

    /// Whether appends at the end follow. Turning it off pauses following at the end, and turning
    /// it back on catches up.
    public var followsOnAppend = true {
        didSet { followingChanged(from: oldValue) }
    }

    /// How near the end still counts as at it, for following and `isAtEnd`.
    public var scrollEndThreshold: CGFloat = 0

    // MARK: State

    public private(set) var items: [Item] = []
    /// A finger on the list, or its coast.
    public private(set) var isScrolling = false
    public private(set) var place: Place = .end
    public private(set) var intent: Intent? = .open
    private var indexes: [ID: Int] = [:]

    public init() {}

    // MARK: Targets

    /// The first landing, on an item or at the end. Only while `.open` waits, so a reader who
    /// scrolled first keeps their place.
    public mutating func open(at id: ID?, pinned: Bool = false) {
        guard intent == .open else { return }
        intent = .place(id.map { pinned ? .pinned($0) : .item($0, offset: 0) } ?? .end)
    }

    /// Puts an item's top `padding` below the band's top, or as near as the end allows.
    public mutating func scrollTo(_ id: ID, padding: CGFloat = 0) {
        intent = .place(.item(id, offset: -padding))
    }

    public mutating func scrollToEnd() {
        intent = .place(.end)
    }

    /// Lands the waiting intent once it can: its item is in `items`, `.end` needs any item, and the size
    /// isn't zero. It returns true when the list should write `contentOffset`, even if it already
    /// reads as the target, since the write also stops a coasting flick.
    public mutating func resolveIntent() -> Bool {
        guard case let .place(target)? = intent, visibleSize.height > 0 else { return false }
        if let id = target.id {
            guard indexes[id] != nil else { return false }
        } else if items.isEmpty {
            return false
        }
        intent = nil
        isScrolling = false
        place = target == .end && !followsOnAppend ? (pausedAtEnd() ?? .end) : target
        return true
    }

    // MARK: The reader

    /// The reader's own scroll, to a band whose top is `contentOffset.y`. Resting exactly at the end
    /// follows. Anywhere else, or under a finger, it's the item the band anchors.
    public mutating func didScroll(to contentOffset: CGPoint, isScrolling: Bool) {
        self.isScrolling = isScrolling
        intent = nil
        let y = contentOffset.y
        if !isScrolling, followsOnAppend, endY(visibleSize.height) - y <= 0.5 {
            place = .end
        } else if let anchor = anchor(at: y) {
            place = .item(anchor.id, offset: y - anchor.minY)
        }
    }

    /// Show More and Show Less keep the item's top where it is, and Show Less brings a top that
    /// scrolled above the band back into view. The item measures again at its new height.
    public mutating func setExpanded(_ isExpanded: Bool, forItem id: ID) {
        guard let index = indexes[id] else { return }
        let offset = contentOffset.y - items[index].frame.minY
        intent = nil
        place = .item(id, offset: isExpanded ? offset : min(offset, 0))
        items[index].measurement = .toggled
    }

    // MARK: Items and heights

    /// New items, like a page, an arrival or a delete. The place's item keeps its place, or the
    /// nearest survivor keeps its spot on screen. A reader at the end follows a new last item.
    public mutating func apply(_ items: [Item]) {
        let y = contentOffset.y
        let wasAtEnd = isAtEnd
        let oldIDs = indexes
        let oldLast = lastHoldingIndex.map { self.items[$0].id }
        var place = place
        let incoming = Set(items.map(\.id))
        if let id = place.id, !incoming.contains(id) {
            place = survivor(of: id, in: incoming).map { survivor in
                if case .paused = place { .paused(survivor.id, offset: y - survivor.minY) }
                else { .item(survivor.id, offset: y - survivor.minY) }
            } ?? .end
        }
        replaceItems(with: items)
        if place == .end, !followsOnAppend {
            place = pausedAtEnd() ?? .end
        } else if case .item = place, wasAtEnd, followsOnAppend, !isScrolling,
                  let last = lastHoldingIndex.map({ self.items[$0].id }), last != oldLast, oldIDs[last] == nil {
            place = .end
        }
        self.place = place
    }

    /// A different set of items, like another Message View. A reader at the end stays at the end.
    /// Otherwise the first item in the band that's still here keeps its spot on screen, or else the
    /// reader goes to the end.
    public mutating func applyUsingReloadData(_ items: [Item]) {
        let y = contentOffset.y
        let incoming = Set(items.map(\.id))
        let kept = bandAnchors(at: y).first { incoming.contains($0.id) }
        // Following, or following paused for Find.
        let wasAtTheEnd = switch place { case .end, .paused: true; default: false }
        replaceItems(with: items)
        if wasAtTheEnd {
            place = followsOnAppend ? .end : (pausedAtEnd() ?? .end)
        } else if let kept {
            place = .item(kept.id, offset: y - kept.minY)
        } else if followsOnAppend || lastHoldingIndex == nil {
            place = .end
        } else if case let .paused(id, offset)? = pausedAtEnd() {
            place = .item(id, offset: offset)
        }
    }

    /// An item's measured height. An item above the place moves the content with it, and an item in the
    /// band grows downward.
    public mutating func updateHeight(_ height: CGFloat, forItem id: ID) {
        guard let index = indexes[id] else { return }
        let old = items[index].frame.height
        let measurement = items[index].measurement
        guard measurement != .measured || height != old else { return }
        let reflows = measurement == .estimated
        let wasAtEnd = isAtEnd
        items[index].frame.size.height = height
        items[index].measurement = .measured
        restack(from: index + 1)
        switch place {
        case let .item(placeID, offset) where placeID == id && reflows && offset > 0 && old > 0:
            // A reflowed item keeps the passage the reader was on.
            place = .item(id, offset: offset * height / old)
        case let .paused(placeID, offset) where placeID == id && reflows && offset > 0 && old > 0:
            place = .paused(id, offset: offset * height / old)
        case .item where wasAtEnd && measurement == .measured && height > old && followsOnAppend && !isScrolling
            && index == lastHoldingIndex:
            place = .end
        default:
            break
        }
    }

    /// Returns every height to an estimate, like after a text size change. Each keeps its old height
    /// until it measures again.
    public mutating func invalidateHeights() {
        for index in items.indices where items[index].measurement == .measured { items[index].measurement = .estimated }
    }

    // MARK: Derived

    /// The band's top that keeps the place. Under a finger it may sit past either edge.
    public var contentOffset: CGPoint {
        CGPoint(x: 0, y: offset(for: place, height: visibleSize.height))
    }

    public var contentSize: CGSize {
        CGSize(width: visibleSize.width, height: contentHeight)
    }

    /// The items that intersect a rect of the content.
    public func items(in rect: CGRect) -> ArraySlice<Item> {
        let first = firstIndex { items[$0].frame.maxY > rect.minY }
        let end = firstIndex { items[$0].frame.minY >= rect.maxY }
        return items[first..<max(first, end)]
    }

    /// An item's position in `items`, or the first one's when ids repeat, without a scan.
    public func index(of id: ID) -> Int? { indexes[id] }

    /// Whether the band is within `scrollEndThreshold` of the end.
    public var isAtEnd: Bool { isAtEnd(height: visibleSize.height) }

    /// Whether the band is within a screen and a half of the top, once nothing waits to land.
    public var wantsEarlierItems: Bool {
        intent == nil && visibleSize.height > 0 && !items.isEmpty
            && contentOffset.y <= visibleSize.height * 1.5
    }

    // MARK: Transitions

    private mutating func visibleSizeChanged(from old: CGSize) {
        guard visibleSize != old else { return }
        if visibleSize.width != old.width {
            for index in items.indices {
                items[index].frame.size.width = visibleSize.width
                if old.width > 0, items[index].measurement == .measured { items[index].measurement = .estimated }
            }
        }
        if case .item = place, visibleSize.height < old.height, old.height > 0, isAtEnd(height: old.height),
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
            case .item where isAtEnd:
                if let paused = pausedInBand() { place = paused }
            default:
                break
            }
        } else if case .paused = place, intent == nil {
            intent = .place(.end)
        }
    }

    // MARK: Positions

    private var contentHeight: CGFloat { (items.last?.frame.maxY ?? 0) + bottomPadding }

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
        case let .item(id, offset), let .paused(id, offset):
            guard let index = indexes[id] else { return end }
            y = items[index].frame.minY + offset
        case let .pinned(id):
            guard let index = indexes[id] else { return end }
            y = items[index].frame.minY
        }
        return isScrolling ? y : min(end, max(0, y))
    }

    private var lastHoldingIndex: Int? { items.lastIndex { $0.holdsPlace } }

    /// The items the band could anchor, in order: those starting in the band, then the one covering
    /// its top.
    private func bandAnchors(at y: CGFloat) -> [(id: ID, minY: CGFloat)] {
        let band = items(in: CGRect(x: 0, y: y, width: 0, height: visibleSize.height))
            .filter { $0.holdsPlace && $0.frame.height > 0 }
        return (band.filter { $0.frame.minY >= y } + band.filter { $0.frame.minY < y })
            .map { ($0.id, $0.frame.minY) }
    }

    /// The first item starting in the band, or the one covering its top, or else the nearest one.
    private func anchor(at y: CGFloat) -> (id: ID, minY: CGFloat)? {
        if let anchor = bandAnchors(at: y).first { return anchor }
        let after = firstIndex { items[$0].frame.minY >= y }
        let item = items[after...].first { $0.holdsPlace } ?? items[..<after].last { $0.holdsPlace }
        return item.map { ($0.id, $0.frame.minY) }
    }

    /// The nearest item that stays, after the one that's leaving, else before it.
    private func survivor(of id: ID, in incoming: Set<ID>) -> (id: ID, minY: CGFloat)? {
        guard let index = indexes[id] else { return nil }
        let stays = { (item: Item) in item.holdsPlace && incoming.contains(item.id) }
        let item = items[(index + 1)...].first(where: stays) ?? items[..<index].last(where: stays)
        return item.map { ($0.id, $0.frame.minY) }
    }

    private func pausedInBand() -> Place? {
        let y = contentOffset.y
        return anchor(at: y).map { .paused($0.id, offset: y - $0.minY) }
    }

    private func pausedAtEnd() -> Place? {
        guard let index = lastHoldingIndex else { return nil }
        return .paused(items[index].id, offset: endY(visibleSize.height) - items[index].frame.minY)
    }

    // MARK: Storage

    /// Takes new items, keeping each known item's height, measured or not, over its new estimate.
    private mutating func replaceItems(with incoming: [Item]) {
        var next = incoming
        for index in next.indices {
            next[index].frame.size.width = visibleSize.width
            guard let old = indexes[next[index].id] else { continue }
            next[index].frame.size.height = items[old].frame.height
            next[index].measurement = items[old].measurement
        }
        items = next
        indexes = Dictionary(next.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        restack(from: 0)
    }

    private mutating func restack(from start: Int) {
        guard start < items.count else { return }
        var y = start > 0 ? items[start - 1].frame.maxY : 0
        for index in start..<items.count {
            items[index].frame.origin.y = y
            y += items[index].frame.height
        }
    }

    private func firstIndex(where predicate: (Int) -> Bool) -> Int {
        var low = 0, high = items.count
        while low < high {
            let mid = (low + high) / 2
            if predicate(mid) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}

extension Transcript: Sendable where ID: Sendable {}
extension Transcript.Item: Sendable where ID: Sendable {}
extension Transcript.Place: Sendable where ID: Sendable {}
extension Transcript.Intent: Sendable where ID: Sendable {}
