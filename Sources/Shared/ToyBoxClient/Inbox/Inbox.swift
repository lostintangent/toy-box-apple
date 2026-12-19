import Foundation
import ToyBoxKit

/// A channel's inbox on its server, as its row, card, popover, menu bar and the Inbox page show it:
/// its open requests and unread messages for you, the team that sent them, and its widget, which is
/// a page of its own beside them. `ChannelListing.inbox(_:)` makes one.
public struct Inbox: Equatable, Identifiable, Sendable {
    public let target: ChannelTarget
    /// The channel's server, which its reply and reads go to.
    public let catalog: ChannelCatalogStore
    /// The channel as the list shows it.
    public var channel: Channel
    /// The channel's agents, who sent its messages.
    public var agents: [ChannelAgent]
    /// The channel's widget, its newest, once it has loaded one it can draw.
    public var widget: ChannelWidgetFile?

    public init(target: ChannelTarget, catalog: ChannelCatalogStore, channel: Channel, agents: [ChannelAgent],
                widget: ChannelWidgetFile? = nil) {
        self.target = target
        self.catalog = catalog
        self.channel = channel
        self.agents = agents
        self.widget = widget
    }

    public var id: ChannelTarget { target }
    /// Its open requests and its unread messages for the user, oldest first.
    public var messages: [ChannelMessage] { channel.inbox }

    public enum Page: Hashable, Sendable {
        case inbox, widget
    }

    /// Whether its row opens it rather than the channel: it has something waiting or a widget.
    public var opensCard: Bool { !messages.isEmpty || widget != nil }

    /// One host's look at an inbox, from opening it until you leave: the page you're on, and whether
    /// the inbox had anything for you as it opened.
    public struct Visit: Equatable, Sendable {
        public var page: Page
        let hadMessages: Bool

        /// A look at `inbox` as a host opens it: on its messages while it has any or there's no widget,
        /// else on its widget.
        public init(_ inbox: Inbox) {
            page = inbox.messages.isEmpty && inbox.widget != nil ? .widget : .inbox
            hadMessages = !inbox.messages.isEmpty
        }

        /// A look at an inbox that had something for you as it opened, as every one the Inbox page and
        /// the menu bar show does.
        public init(page: Page = .inbox) {
            self.page = page
            hadMessages = true
        }
    }

    /// The page a visit shows: the one it's on while the channel has a widget, so neither a message
    /// arriving nor the inbox emptying ever turns it.
    public func shown(_ visit: Visit) -> Page {
        widget == nil ? .inbox : visit.page
    }

    /// Whether a visit shows the switch: while the channel has a widget and its inbox has had something
    /// for you, so the switch stays once it empties, and always over the inbox, so you can leave it.
    public func switches(_ visit: Visit) -> Bool {
        widget != nil && (visit.hadMessages || !messages.isEmpty || shown(visit) == .inbox)
    }

    /// Whether a visit says you're caught up: its inbox had something for you and now has nothing. Only
    /// what you do in an inbox finishes it, so one emptied anywhere else stays open, saying this.
    public func isCaughtUp(_ visit: Visit) -> Bool {
        messages.isEmpty && visit.hadMessages
    }

    /// The inbox once read through `sequence`: its messages through it leave, and its requests stay
    /// until they're answered.
    public func reading(through sequence: Int) -> Inbox {
        var read = self
        read.channel.read(through: sequence)
        return read
    }

    /// The reply's prompt: to the lead while the channel asks you something, else to the team.
    public var prompt: String {
        guard !channel.requests.isEmpty else { return "Message the team" }
        return "Reply to \(agents.first { $0.id == channel.id }?.name ?? "Lead")"
    }

    /// What the prompt drops to where it doesn't fit.
    public var shortPrompt: String {
        channel.requests.isEmpty ? "Message" : "Reply"
    }

    /// The member who sent a message, or nil for the lead, the channel's usual voice, which the inbox
    /// doesn't name.
    public func member(of message: ChannelMessage) -> ChannelAgent? {
        guard let sender = message.sender.agentId, sender != channel.id else { return nil }
        return ChannelAgent(id: sender, in: agents)
    }

    public static func == (a: Inbox, b: Inbox) -> Bool {
        a.target == b.target && a.catalog === b.catalog && a.channel == b.channel && a.agents == b.agents
            && a.widget == b.widget
    }
}
