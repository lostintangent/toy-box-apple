#if canImport(UIKit)
import UIKit

/// Lays a `Transcript`'s items out top to bottom in a collection view, and keeps the reader's
/// place through every measure, apply, inset and resize, in the layout pass that causes it, with the
/// collection view's own offset adjustments. It never writes the offset itself: the list writes
/// `targetContentOffset` once `transcript.resolveIntent()` returns true.
open class TranscriptLayout<ID: Hashable>: UICollectionViewLayout {
    public var transcript = Transcript<ID>()

    /// Space between the collection view's sides and its items, which narrows the transcript's width.
    public var margins = NSDirectionalEdgeInsets() {
        didSet {
            guard margins != oldValue else { return }
            invalidateLayout()
        }
    }

    private var pending: (items: [Transcript<ID>.Item], reloads: Bool)?

    public override init() { super.init() }

    public required init?(coder: NSCoder) { super.init(coder: coder) }

    /// Hands the transcript the items a data source is applying. They land in the pass where the collection
    /// view first counts them, before it asks for their attributes, and `applyPendingItems()` lands
    /// them once the apply returns, if no pass did.
    public func willApply(_ items: [Transcript<ID>.Item], usingReloadData: Bool = false) {
        pending = (items, usingReloadData)
        applyPendingItems()
    }

    public func applyPendingItems() {
        guard let pending, let collectionView, collectionView.numberOfSections > 0,
              collectionView.numberOfItems(inSection: 0) == pending.items.count else { return }
        self.pending = nil
        if pending.reloads { transcript.applyUsingReloadData(pending.items) } else { transcript.apply(pending.items) }
    }

    /// The collection view's offset that shows the transcript's place.
    public var targetContentOffset: CGPoint {
        guard let collectionView else { return .zero }
        return CGPoint(x: collectionView.contentOffset.x, y: transcript.contentOffset.y - collectionView.adjustedContentInset.top)
    }

    /// The transcript's visible size for collection view bounds: the bounds less the insets and margins.
    public func updateVisibleSize(for bounds: CGRect? = nil) {
        guard let collectionView else { return }
        let bounds = bounds ?? collectionView.bounds
        let inset = collectionView.adjustedContentInset
        transcript.visibleSize = CGSize(width: max(bounds.width - margins.leading - margins.trailing, 0),
                                   height: max(bounds.height - inset.top - inset.bottom, 0))
    }

    /// Moves the offset to the place after a change the layout didn't make, like an apply or new insets,
    /// through the collection view's own offset adjustment.
    public func keepPlace() {
        guard let collectionView, transcript.visibleSize.height > 0, !transcript.items.isEmpty else { return }
        let adjustment = targetContentOffset.y - collectionView.contentOffset.y
        guard abs(adjustment) >= 0.5 / max(collectionView.traitCollection.displayScale, 1) else { return }
        let context = UICollectionViewLayoutInvalidationContext()
        context.contentOffsetAdjustment = CGPoint(x: 0, y: adjustment)
        invalidateLayout(with: context)
    }

    open override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }

    open override func prepare() {
        super.prepare()
        applyPendingItems()
        updateVisibleSize()
    }

    open override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: transcript.contentSize.height)
    }

    open override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let items = transcript.items(in: rect)
        return items.indices.map(attributes)
    }

    open override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        transcript.items.indices.contains(indexPath.item) ? attributes(indexPath.item) : nil
    }

    private func attributes(_ index: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        attributes.frame = transcript.items[index].frame.offsetBy(dx: margins.leading, dy: 0)
        return attributes
    }

    open override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.size != collectionView?.bounds.size
    }

    /// A new size, from rotating, folding or unfolding, keeps the place in the new band.
    open override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        guard let collectionView else { return context }
        updateVisibleSize(for: newBounds)
        guard !transcript.items.isEmpty, transcript.visibleSize.height > 0 else { return context }
        let target = transcript.contentOffset.y - collectionView.adjustedContentInset.top
        context.contentOffsetAdjustment = CGPoint(x: 0, y: target - newBounds.origin.y)
        return context
    }

    open override func shouldInvalidateLayout(forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
                                              withOriginalAttributes original: UICollectionViewLayoutAttributes) -> Bool {
        guard transcript.items.indices.contains(preferred.indexPath.item) else { return false }
        let item = transcript.items[preferred.indexPath.item]
        return !item.isMeasured || abs(preferred.size.height - item.frame.height) >= 0.5
    }

    /// An item that measures keeps the place: an item above it moves the content with it, and one in the
    /// band grows downward.
    open override func invalidationContext(forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
                                           withOriginalAttributes original: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forPreferredLayoutAttributes: preferred, withOriginalAttributes: original)
        updateHeight(preferred.size.height, forItemAt: preferred.indexPath.item, in: context)
        return context
    }

    /// An item already shown whose content changed height measures again, keeping the place as a first
    /// measure does. An item not yet sized waits for self-sizing to measure it.
    public func updateHeight(_ height: CGFloat, forItemAt index: Int) {
        guard transcript.items.indices.contains(index) else { return }
        let item = transcript.items[index]
        guard item.isMeasured, abs(height - item.frame.height) >= 0.5 else { return }
        let context = UICollectionViewLayoutInvalidationContext()
        context.invalidateItems(at: [IndexPath(item: index, section: 0)] + itemsBelow(index))
        updateHeight(height, forItemAt: index, in: context)
        invalidateLayout(with: context)
    }

    /// UIKit sizes a cell that fits its item's current height without asking the layout, so the cell
    /// reports that measure here, which moves nothing.
    public func itemFitsItsHeight(at index: Int) {
        guard transcript.items.indices.contains(index), !transcript.items[index].isMeasured else { return }
        let item = transcript.items[index]
        transcript.updateHeight(item.frame.height, forItem: item.id)
    }

    private func itemsBelow(_ index: Int) -> [IndexPath] {
        (index + 1 ..< transcript.items.count).map { IndexPath(item: $0, section: 0) }
    }

    private func updateHeight(_ height: CGFloat, forItemAt index: Int, in context: UICollectionViewLayoutInvalidationContext) {
        guard let collectionView, transcript.items.indices.contains(index) else { return }
        let contentHeight = transcript.contentSize.height
        transcript.updateHeight(height, forItem: transcript.items[index].id)
        context.contentSizeAdjustment = CGSize(width: 0, height: transcript.contentSize.height - contentHeight)
        context.contentOffsetAdjustment = CGPoint(x: 0, y: targetContentOffset.y - collectionView.contentOffset.y)
    }

    open override func targetContentOffset(forProposedContentOffset proposed: CGPoint) -> CGPoint {
        guard !transcript.items.isEmpty, transcript.visibleSize.height > 0 else { return proposed }
        return CGPoint(x: proposed.x, y: targetContentOffset.y)
    }
}
#elseif canImport(AppKit)
import AppKit

/// AppKit's counterpart: lays a `Transcript`'s items out in an `NSCollectionView`, whose offset is its
/// enclosing scroll view's clip bounds, and keeps the place with the same offset adjustments.
open class TranscriptLayout<ID: Hashable>: NSCollectionViewLayout {
    public var transcript = Transcript<ID>()

    /// Horizontal insets around every item.
    public var margins = NSDirectionalEdgeInsets() {
        didSet {
            guard margins.leading != oldValue.leading || margins.trailing != oldValue.trailing else { return }
            invalidateLayout()
        }
    }

    private var pending: (items: [Transcript<ID>.Item], reloads: Bool)?

    public override init() { super.init() }

    public required init?(coder: NSCoder) { super.init(coder: coder) }

    private var clipView: NSClipView? { collectionView?.enclosingScrollView?.contentView }
    private var contentInsets: NSEdgeInsets { collectionView?.enclosingScrollView?.contentInsets ?? NSEdgeInsetsZero }

    public func willApply(_ items: [Transcript<ID>.Item], usingReloadData: Bool = false) {
        pending = (items, usingReloadData)
        applyPendingItems()
    }

    public func applyPendingItems() {
        guard let pending, let collectionView, collectionView.numberOfSections > 0,
              collectionView.numberOfItems(inSection: 0) == pending.items.count else { return }
        self.pending = nil
        if pending.reloads { transcript.applyUsingReloadData(pending.items) } else { transcript.apply(pending.items) }
    }

    /// The clip view's bounds origin that shows the transcript's place.
    public var targetContentOffset: CGPoint {
        CGPoint(x: clipView?.bounds.origin.x ?? 0, y: transcript.contentOffset.y - contentInsets.top)
    }

    public func updateVisibleSize(for bounds: CGRect? = nil) {
        guard let clipView else { return }
        let bounds = bounds ?? clipView.bounds
        let inset = contentInsets
        transcript.visibleSize = CGSize(width: max(bounds.width - margins.leading - margins.trailing, 0),
                                        height: max(bounds.height - inset.top - inset.bottom, 0))
    }

    public func keepPlace() {
        guard let clipView, transcript.visibleSize.height > 0, !transcript.items.isEmpty else { return }
        let adjustment = targetContentOffset.y - clipView.bounds.origin.y
        guard abs(adjustment) >= 0.5 / max(clipView.window?.backingScaleFactor ?? 2, 1) else { return }
        let context = NSCollectionViewLayoutInvalidationContext()
        context.contentOffsetAdjustment = CGPoint(x: 0, y: adjustment)
        invalidateLayout(with: context)
    }

    open override func prepare() {
        super.prepare()
        applyPendingItems()
        updateVisibleSize()
    }

    /// Applies rows' reported heights in one invalidation, keeping the place with AppKit's offset adjustment.
    public func updateHeights(_ heights: [ID: CGFloat]) {
        guard let collectionView, let clipView else { return }
        let height = transcript.contentSize.height
        var changed = false
        for (id, value) in heights {
            guard let item = transcript.items.first(where: { $0.id == id }),
                  !item.isMeasured || abs(value - item.frame.height) >= 0.5 else { continue }
            transcript.updateHeight(value, forItem: id)
            changed = true
        }
        guard changed else { return }
        let context = NSCollectionViewLayoutInvalidationContext()
        context.invalidateItems(at: Set(collectionView.indexPathsForVisibleItems()))
        context.contentSizeAdjustment = NSSize(width: 0, height: transcript.contentSize.height - height)
        context.contentOffsetAdjustment = CGPoint(x: 0, y: targetContentOffset.y - clipView.bounds.origin.y)
        invalidateLayout(with: context)
    }

    /// An insert moves the place with the document's height in the same invalidation, so AppKit never
    /// builds rows at the old top.
    open override func invalidateLayout(with context: NSCollectionViewLayoutInvalidationContext) {
        if context.invalidateDataSourceCounts, pending != nil, let clipView {
            applyPendingItems()
            if pending == nil, transcript.visibleSize.height > 0 {
                context.contentOffsetAdjustment = CGPoint(x: 0, y: targetContentOffset.y - clipView.bounds.origin.y)
            }
        }
        super.invalidateLayout(with: context)
    }

    open override var collectionViewContentSize: NSSize {
        NSSize(width: clipView?.bounds.width ?? 0, height: transcript.contentSize.height)
    }

    open override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        transcript.items(in: rect).indices.map(attributes)
    }

    open override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        transcript.items.indices.contains(indexPath.item) ? attributes(indexPath.item) : nil
    }

    private func attributes(_ index: Int) -> NSCollectionViewLayoutAttributes {
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
        attributes.frame = transcript.items[index].frame.offsetBy(dx: margins.leading, dy: 0)
        return attributes
    }

    open override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        abs(newBounds.width - (transcript.visibleSize.width + margins.leading + margins.trailing)) >= 0.5
            || abs(newBounds.height - contentInsets.top - contentInsets.bottom - transcript.visibleSize.height) >= 0.5
    }

    open override func invalidationContext(forBoundsChange newBounds: NSRect) -> NSCollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        updateVisibleSize(for: newBounds)
        guard !transcript.items.isEmpty, transcript.visibleSize.height > 0 else { return context }
        context.contentOffsetAdjustment = CGPoint(x: 0, y: targetContentOffset.y - newBounds.origin.y)
        return context
    }

    open override func shouldInvalidateLayout(forPreferredLayoutAttributes preferred: NSCollectionViewLayoutAttributes,
                                              withOriginalAttributes original: NSCollectionViewLayoutAttributes) -> Bool {
        guard let index = preferred.indexPath?.item, transcript.items.indices.contains(index) else { return false }
        let item = transcript.items[index]
        return !item.isMeasured || abs(preferred.size.height - item.frame.height) >= 0.5
    }

    open override func invalidationContext(forPreferredLayoutAttributes preferred: NSCollectionViewLayoutAttributes,
                                           withOriginalAttributes original: NSCollectionViewLayoutAttributes)
        -> NSCollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forPreferredLayoutAttributes: preferred, withOriginalAttributes: original)
        guard let clipView, let index = preferred.indexPath?.item, transcript.items.indices.contains(index) else { return context }
        let height = transcript.contentSize.height
        transcript.updateHeight(preferred.size.height, forItem: transcript.items[index].id)
        context.contentSizeAdjustment = NSSize(width: 0, height: transcript.contentSize.height - height)
        context.contentOffsetAdjustment = CGPoint(x: 0, y: targetContentOffset.y - clipView.bounds.origin.y)
        return context
    }

    open override func targetContentOffset(forProposedContentOffset proposed: NSPoint) -> NSPoint {
        guard !transcript.items.isEmpty, transcript.visibleSize.height > 0 else { return proposed }
        return NSPoint(x: proposed.x, y: targetContentOffset.y)
    }
}
#endif
