import SwiftUI
import ToyBoxKit

/// An inbox message's unread mark, for its gutter, centered on a first line set in `font`. Clicking
/// or tapping the message reads through it.
public struct InboxUnreadDot: View {
    let diameter: CGFloat
    let font: Font
    @Environment(\.colorScheme) private var colorScheme

    public init(diameter: CGFloat, font: Font) {
        self.diameter = diameter
        self.font = font
    }

    public var body: some View {
        // A blank in the line's font gives the dot that line's baseline and height to center on.
        Text(verbatim: " ")
            .font(font)
            .hidden()
            .frame(width: diameter)
            .overlay {
                Circle()
                    .fill(Channel.Attention.unread.color(in: colorScheme))
                    .frame(width: diameter, height: diameter)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Unread")
    }
}
