import ToyBoxClient
import ToyBoxKit
import SwiftUI

/// What a row needs to show its channel's inbox in a popover beside it, which the sidebar opens one
/// at a time.
struct SidebarInbox {
    let target: ChannelTarget
    /// The row's server, which the reply goes to.
    let catalog: ChannelCatalogStore
    /// Whether this row's popover is open.
    @Binding var isOpen: Bool
    /// Set once the person clicks into the open popover, so leaving it no longer closes it.
    @Binding var isPinned: Bool
    /// Selects the row's channel in this window, so an image opens over its conversation.
    let select: () -> Void
    /// Takes a reply or choice as the outbox takes it, putting the done check on the row and closing
    /// the popover. False once it has closed, so it takes one.
    let sent: () -> Bool
}

/// The channel's inbox alone, since the row beside it names the channel, and a quiet channel's is just
/// its reply. Its messages scroll once they'd make the popover taller than most screens leave room for.
/// It offers no next channel, since it belongs to its row, so it closes the moment you empty it with
/// nothing typed.
struct SidebarInboxPopover: View {
    let contents: InboxCards.Inbox
    let inbox: SidebarInbox
    @Binding var isHovered: Bool

    private static let width: CGFloat = 336
    private static let inset: CGFloat = 12
    private static let messagesHeight: CGFloat = 420

    var body: some View {
        ChannelInbox(inbox: contents, catalog: inbox.catalog, maxHeight: Self.messagesHeight,
                     select: inbox.select, engaged: { inbox.isPinned = true }, sent: inbox.sent,
                     emptied: { inbox.isOpen = false })
            .padding(Self.inset)
            .frame(width: Self.width)
            .onHover { isHovered = $0 }
    }
}
