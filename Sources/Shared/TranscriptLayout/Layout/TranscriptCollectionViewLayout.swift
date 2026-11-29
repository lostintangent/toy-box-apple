#if canImport(UIKit)
import UIKit

/// Lays a `TranscriptStack`'s rows out top to bottom in a collection view, and keeps the reader's
/// place through every measure, apply, inset and resize, in the layout pass that causes it, with the
/// collection view's own offset adjustments. It never writes the offset itself: the list writes
/// `targetContentOffset` once `stack.resolveIntent()` returns true.
open class TranscriptStackLayout<ID: Hashable>: UICollectionViewLayout {
    public typealias Stack = TranscriptStack<ID>

    public var stack = Stack()

    /// Space between the collection view's sides and its rows, which narrows the stack's width.
    public var margins = NSDirectionalEdgeInsets() {
        didSet {
            guard margins != oldValue else { return }
            invalidateLayout()
        }
    }

    private var pending: (rows: [Stack.Row], reloads: Bool)?

    public override init() { super.init() }

    public required init?(coder: NSCoder) { super.init(coder: coder) }

    /// Hands the stack the rows a data source is applying. They land in the pass where the collection
    /// view first counts them, before it asks for their attributes, and `applyPendingRows()` lands
    /// them once the apply returns, if no pass did.
    public func willApply(_ rows: [Stack.Row], usingReloadData: Bool = false) {
        pending = (rows, usingReloadData)
        applyPendingRows()
    }

    public func applyPendingRows() {
        guard let pending, let collectionView, collectionView.numberOfSections > 0,
              collectionView.numberOfItems(inSection: 0) == pending.rows.count else { return }
        self.pending = nil
        if pending.reloads { stack.applyUsingReloadData(pending.rows) } else { stack.apply(pending.rows) }
    }

    /// The collection view's offset that shows the stack's place.
    public var targetContentOffset: CGPoint {
        guard let collectionView else { return .zero }
        return CGPoint(x: collectionView.contentOffset.x, y: stack.contentOffset.y - collectionView.adjustedContentInset.top)
    }

    /// The stack's visible size for collection view bounds: the bounds less the insets and margins.
    public func updateVisibleSize(for bounds: CGRect? = nil) {
        guard let collectionView else { return }
        let bounds = bounds ?? collectionView.bounds
        let inset = collectionView.adjustedContentInset
        stack.visibleSize = CGSize(width: max(bounds.width - margins.leading - margins.trailing, 0),
                                   height: max(bounds.height - inset.top - inset.bottom, 0))
    }

    /// Moves the offset to the place after a change the layout didn't make, like an apply or new insets,
    /// through the collection view's own offset adjustment.
    public func keepPlace() {
        guard let collectionView, stack.visibleSize.height > 0, !stack.rows.isEmpty else { return }
        let adjustment = targetContentOffset.y - collectionView.contentOffset.y
        guard abs(adjustment) >= 0.5 / max(collectionView.traitCollection.displayScale, 1) else { return }
        let context = UICollectionViewLayoutInvalidationContext()
        context.contentOffsetAdjustment = CGPoint(x: 0, y: adjustment)
        invalidateLayout(with: context)
    }

    open override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }

    open override func prepare() {
        super.prepare()
        applyPendingRows()
        updateVisibleSize()
    }

    open override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: stack.contentSize.height)
    }

    open override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let rows = stack.rows(in: rect)
        return rows.indices.map(attributes)
    }

    open override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        stack.rows.indices.contains(indexPath.item) ? attributes(indexPath.item) : nil
    }

    private func attributes(_ index: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        attributes.frame = stack.rows[index].frame.offsetBy(dx: margins.leading, dy: 0)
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
        guard !stack.rows.isEmpty, stack.visibleSize.height > 0 else { return context }
        let target = stack.contentOffset.y - collectionView.adjustedContentInset.top
        context.contentOffsetAdjustment = CGPoint(x: 0, y: target - newBounds.origin.y)
        return context
    }

    open override func shouldInvalidateLayout(forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
                                              withOriginalAttributes original: UICollectionViewLayoutAttributes) -> Bool {
        guard stack.rows.indices.contains(preferred.indexPath.item) else { return false }
        let row = stack.rows[preferred.indexPath.item]
        return !row.isMeasured || abs(preferred.size.height - row.frame.height) >= 0.5
    }

    /// A row that measures keeps the place: a row above it moves the content with it, and one in the
    /// band grows downward.
    open override func invalidationContext(forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
                                           withOriginalAttributes original: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forPreferredLayoutAttributes: preferred, withOriginalAttributes: original)
        guard let collectionView, stack.rows.indices.contains(preferred.indexPath.item) else { return context }
        let height = stack.contentSize.height
        stack.updateHeight(preferred.size.height, forRow: stack.rows[preferred.indexPath.item].id)
        context.contentSizeAdjustment = CGSize(width: 0, height: stack.contentSize.height - height)
        context.contentOffsetAdjustment = CGPoint(x: 0, y: targetContentOffset.y - collectionView.contentOffset.y)
        return context
    }

    open override func targetContentOffset(forProposedContentOffset proposed: CGPoint) -> CGPoint {
        guard !stack.rows.isEmpty, stack.visibleSize.height > 0 else { return proposed }
        return CGPoint(x: proposed.x, y: targetContentOffset.y)
    }
}
#endif
