import Foundation

/// The channel list's visible area with its bars showing, which an open inbox card fits inside. A bar
/// that slides away as the list scrolls only raises the visible top, so the viewport keeps the lowest
/// top it has had at the list's width and the card holds its height. Its bottom follows the list, and
/// a new width, as when the Duo unfolds, measures it afresh.
package struct ChannelListViewport: Equatable, Sendable {
    package private(set) var frame: CGRect = .zero

    package init() {}

    /// The viewport once the list's visible area is `visible`.
    package func applying(_ visible: CGRect) -> ChannelListViewport {
        var viewport = ChannelListViewport()
        let top = visible.width == frame.width ? max(frame.minY, visible.minY) : visible.minY
        viewport.frame = CGRect(x: visible.minX, y: top, width: visible.width, height: max(visible.maxY - top, 0))
        return viewport
    }
}
