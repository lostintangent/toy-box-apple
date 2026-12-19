import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// One channel's inbox in place of the menu bar's list, under Back, the channel and its server, the
/// switch to its widget while it has both pages, and Open Channel. It's the sidebar hover's inbox and
/// reply, so nothing takes the focus until the person clicks the field or a choice.
struct MenuBarChannelInbox: View {
    let inbox: Inbox
    /// How tall the messages grow before they scroll, leaving the window room for the rest.
    let messagesHeight: CGFloat
    /// The next channel with something for you, which this one offers once it empties.
    let next: ChannelInbox.Next?
    let back: () -> Void
    let open: () -> Void
    /// Its look at the inbox, which going back forgets. It opens on the inbox, since the menu bar lists
    /// only channels with something for you.
    @ViewState private var visit = Inbox.Visit()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            ChannelInbox(inbox: inbox, visit: visit, maxHeight: messagesHeight, next: next)
        }
        .padding(16)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(.primary.opacity(0.08), in: .rect(cornerRadius: 7))
            }
            .buttonStyle(HoverFillButtonStyle(shape: RoundedRectangle(cornerRadius: 7)))
            .keyboardShortcut("[", modifiers: .command)
            .help("Back")
            .accessibilityLabel("Back to Inbox")
            ChannelMark(inbox.channel.avatar, api: inbox.catalog.api, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(inbox.channel.name).font(.system(size: 13, weight: .semibold))
                Text(inbox.catalog.name).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if inbox.switches(visit) {
                InboxPagePicker(inbox: inbox, page: $visit.page).controlSize(.small).fixedSize()
            }
            Button(action: open) {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 13))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(HoverFillButtonStyle(shape: RoundedRectangle(cornerRadius: 7)))
            .help("Open \(inbox.channel.name)")
            .accessibilityLabel("Open Channel")
        }
    }
}
