import SwiftUI
import ToyBoxClient

/// The switch between a card's inbox and its channel's widget: the stock segmented control, naming the
/// widget by its title and keeping the inbox's count while the widget shows. A card shows it only while
/// it has both pages.
public struct InboxPagePicker: View {
    let inbox: InboxCards.Inbox
    @Binding var page: InboxCards.Inbox.Page

    public init(inbox: InboxCards.Inbox, page: Binding<InboxCards.Inbox.Page>) {
        self.inbox = inbox
        _page = page
    }

    public var body: some View {
        Picker("Page", selection: $page) {
            // An inbox emptied while the switch shows is just "Inbox", never "Inbox 0".
            Text(inbox.messages.isEmpty ? "Inbox" : "Inbox \(inbox.messages.count)").tag(InboxCards.Inbox.Page.inbox)
            Text(inbox.widget?.title ?? "").tag(InboxCards.Inbox.Page.widget)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}
