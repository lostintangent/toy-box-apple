import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// One channel in the menu bar's Inbox list: its mark and name, what's waiting for you, and the
/// row's own mark, with a chevron, since clicking it shows the channel's inbox in place.
struct MenuBarInboxRow: View {
    let group: Inbox.Group
    /// The one highlight the pointer and the arrow keys share.
    let isHighlighted: Bool
    let onHover: () -> Void
    let open: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    static let padding: CGFloat = 8

    var body: some View {
        let channel = group.channel
        let preview = channel.inboxPreview(agents: group.agents)
        Button(action: open) {
            HStack(spacing: 8) {
                ChannelMark(channel.avatar, api: group.catalog.api, size: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(channel.name).font(.system(size: 13, weight: .medium))
                    if let preview {
                        Text(preview).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                mark(channel)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Self.padding)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(HoverFillButtonStyle(shape: RoundedRectangle(cornerRadius: 8), lighting: .highlight(isHighlighted),
                                          inks: false))
        .onHover { if $0 { onHover() } }
        .accessibilityLabel(channel.name)
        .accessibilityValue([channel.inboxSpoken, preview].compactMap(\.self).joined(separator: ", "))
        .accessibilityHint("Shows its inbox")
    }

    @ViewBuilder private func mark(_ channel: Channel) -> some View {
        if group.isWaiting {
            Image(systemName: Channel.Attention.waiting.symbol)
                .font(.system(size: 13))
                .foregroundStyle(Channel.Attention.waiting.color(in: colorScheme))
        } else if let count = channel.unreadCountLabel {
            ChannelUnreadCount(count, font: .system(size: 11, weight: .semibold), height: 16)
        }
    }
}
