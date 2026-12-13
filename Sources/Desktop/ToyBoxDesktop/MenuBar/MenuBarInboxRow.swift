import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// One channel in the menu bar's Inbox list, which only says it has something for you, like its
/// sidebar row: its mark, name, and folder or purpose, the reply bubble while it needs you or else
/// the unread dot, and a chevron, since clicking it shows the channel's inbox in place.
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
        Button(action: open) {
            HStack(spacing: 8) {
                ChannelMark(channel.avatar, api: group.catalog.api, size: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(channel.name).font(.system(size: 13, weight: .medium))
                    detail(channel)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                mark.frame(minWidth: 16, minHeight: 16)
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
        .accessibilityValue([channel.inboxSpoken, spokenDetail(channel)].compactMap(\.self).joined(separator: ", "))
        .accessibilityHint("Shows its inbox")
    }

    @ViewBuilder private func detail(_ channel: Channel) -> some View {
        if let directory = channel.directory, !directory.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "folder")
                Text(Channel.folderName(of: directory)).truncationMode(.middle)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        } else if let purpose = channel.purposePreview {
            Text(purpose).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func spokenDetail(_ channel: Channel) -> String? {
        if let directory = channel.directory, !directory.isEmpty { return "Folder \(Channel.folderName(of: directory))" }
        return channel.purposePreview
    }

    @ViewBuilder private var mark: some View {
        if group.isWaiting {
            Image(systemName: Channel.Attention.waiting.symbol)
                .font(.system(size: 13))
                .foregroundStyle(Channel.Attention.waiting.color(in: colorScheme))
        } else {
            Circle().fill(Channel.Attention.unread.color(in: colorScheme)).frame(width: 7, height: 7)
        }
    }
}
