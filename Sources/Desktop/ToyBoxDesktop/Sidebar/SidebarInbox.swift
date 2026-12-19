import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// What a row needs to show its channel's inbox in a popover beside it, which the sidebar opens one
/// at a time.
struct SidebarInbox {
    let inbox: Inbox
    /// Whether this row's popover is open.
    @Binding var isOpen: Bool
    /// Set once the person clicks into the open popover, so leaving it no longer closes it.
    @Binding var isPinned: Bool
    /// Selects the row's channel in this window, so an image opens over its conversation.
    let select: () -> Void
    /// Takes a reply or choice as the outbox takes it, putting the done check on the row and closing
    /// the popover. False once it has closed, so it takes one.
    let sent: () -> Bool

    /// The channel's inbox alone, since the row beside it names the channel, and a quiet channel's is
    /// just its reply, under its widget where it has one. Its messages scroll once they'd make the
    /// popover taller than most screens leave room for. It offers no next channel, since it belongs to
    /// its row, so it closes the moment you empty it with nothing typed. Emptied anywhere else, it stays.
    @MainActor func popover(isHovered: Binding<Bool>) -> some View {
        SidebarInboxPopover(inbox: inbox, host: self)
            .padding(12)
            .frame(width: 336)
            .onHover { isHovered.wrappedValue = $0 }
    }
}

/// The popover's switch, its top line while the channel has both pages, over the page it shows.
private struct SidebarInboxPopover: View {
    let inbox: Inbox
    let host: SidebarInbox
    /// Its look at the inbox, which closing the popover forgets.
    @ViewState private var visit: Inbox.Visit

    init(inbox: Inbox, host: SidebarInbox) {
        self.inbox = inbox
        self.host = host
        _visit = .init(initialValue: .init(inbox))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if inbox.switches(visit) {
                InboxPagePicker(inbox: inbox, page: $visit.page).controlSize(.small)
            }
            ChannelInbox(inbox: inbox, visit: visit, maxHeight: 420,
                         select: host.select, engaged: { host.isPinned = true }, sent: host.sent,
                         emptied: { host.isOpen = false })
        }
        // Switching pages is a click inside, which keeps the popover open once the pointer leaves.
        .onChange(of: visit.page) { host.isPinned = true }
    }
}
