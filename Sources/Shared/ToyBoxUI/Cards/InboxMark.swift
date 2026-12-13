import SwiftUI
import ToyBoxKit

/// An inbox message's mark, in its gutter and centered on a first line set in `line`: the unread
/// dot, or an open request's waiting symbol, set in `symbol` like a channel row's. Either centers in
/// the width its gutter gives it, so every message's mark shares one column. A request shows only the
/// mark, so the mark says it needs your reply. Clicking or tapping an unread message reads through it.
public struct InboxMark: View {
    let attention: Channel.Attention
    let dot: CGFloat
    let symbol: Font
    let line: Font
    @Environment(\.colorScheme) private var colorScheme

    public init(_ attention: Channel.Attention, dot: CGFloat, symbol: Font, line: Font) {
        self.attention = attention
        self.dot = dot
        self.symbol = symbol
        self.line = line
    }

    public var body: some View {
        let color = attention.color(in: colorScheme)
        // A blank in the line's font gives the mark that line's baseline and height to center on.
        Text(verbatim: " ")
            .font(line)
            .hidden()
            .overlay {
                if attention == .unread {
                    Circle().fill(color).frame(width: dot, height: dot)
                } else {
                    Image(systemName: attention.symbol)
                        .font(symbol)
                        .foregroundStyle(color)
                        // Past this the symbol outgrows the gutter and runs into the words.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(attention == .waiting ? "Needs your reply" : "Unread")
    }
}
