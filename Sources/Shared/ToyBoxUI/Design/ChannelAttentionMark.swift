import SwiftUI
import ToyBoxKit

/// A channel's attention as its row draws it, trailing: the blue dot while it's unread, the reply
/// bubble while it needs you, or the check once its tasks finish, and nothing without any. Every
/// state centers in the bubble's footprint, so a list's marks share one column. On the accent
/// selection, where every custom color yields to white, it's white. The row says it in words.
public struct ChannelAttentionMark: View {
    let attention: Channel.Attention?
    let font: Font
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.backgroundProminence) private var prominence

    /// Each app sets the symbols' font: 13 points on the Mac, semibold `.footnote` on the phone.
    public init(_ attention: Channel.Attention?, font: Font) {
        self.attention = attention
        self.font = font
    }

    public var body: some View {
        if let attention {
            let color = prominence == .increased ? Color.white : attention.color(in: colorScheme)
            ZStack {
                Image(systemName: Channel.Attention.waiting.symbol).font(font).hidden()
                if attention == .unread {
                    Circle().fill(color).frame(width: 7, height: 7)
                } else {
                    Image(systemName: attention.symbol)
                        .font(attention == .finished ? font.weight(.semibold) : font)
                        .foregroundStyle(color)
                }
            }
            .accessibilityHidden(true)
        }
    }
}
