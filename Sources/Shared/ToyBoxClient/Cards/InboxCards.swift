import ToyBoxKit
import Foundation
import Observation

/// The answers on the phone's Inbox page. A channel's inbox has one reply field, always there, which
/// edits the channel's own draft, so its words show in the channel too and leaving keeps every one. A
/// choice sends as written only while its request is the one open, decided as it's tapped, and
/// otherwise joins that reply. A reply goes to the outbox, so the page lets it go at once, and one that
/// ends Not sent waits in its channel with Retry. It holds the page's rules, and the app draws them and
/// supplies their motion.
@MainActor @Observable
public final class InboxCards {
    /// The inbox whose answer the outbox is saving, as it was when it went, which holds its choices
    /// for that moment.
    public private(set) var sending: Inbox?
    /// The latest choice to join a reply, which the inbox's field puts in through its own editor, so
    /// Undo takes it back out.
    public private(set) var addition: Addition?
    @ObservationIgnored private var composers: [ChannelTarget: ChannelComposerSession] = [:]
    @ObservationIgnored private let draft: @MainActor (ChannelStore) -> ComposerDraft
    @ObservationIgnored private let animate: @MainActor (CardMotion, () -> Void) -> Void
    @ObservationIgnored private let announce: @MainActor (String) -> Void

    /// - Parameters:
    ///   - draft: The channel's composer draft, which the reply field edits.
    ///   - animate: Plays a reply's beat.
    ///   - announce: Speaks a VoiceOver announcement.
    public init(draft: @escaping @MainActor (ChannelStore) -> ComposerDraft,
                animate: @escaping @MainActor (CardMotion, () -> Void) -> Void,
                announce: @escaping @MainActor (String) -> Void = CardMotion.announce) {
        self.draft = draft
        self.animate = animate
        self.announce = announce
    }

    /// The channel's own reply, which the inbox's field edits.
    public func composer(for inbox: Inbox, on catalog: ChannelCatalogStore) -> ChannelComposerSession {
        let store = catalog.channel(id: inbox.channel.id)
        if let composer = composers[inbox.target], composer.store === store { return composer }
        // The page sends without opening the channel, so it waits for the channel list's connection.
        let composer = ChannelComposerSession(store: store, draft: draft(store)) { [unowned catalog] in
            catalog.phase.failure == nil
        }
        composers[inbox.target] = composer
        return composer
    }

    /// A tapped choice, decided from the channel as the catalog has it now. It sends as written while
    /// its request is the one open, and otherwise joins the reply.
    public func choose(_ choice: String, answering request: Int, in inbox: Inbox, on catalog: ChannelCatalogStore) async {
        let channel = catalog.channels.first { $0.id == inbox.channel.id }
        guard channel?.choiceSends(answering: request) == true else {
            addition = Addition(target: inbox.target, words: choice)
            return
        }
        guard sending == nil, let outbox = catalog.outbox else { return }
        sending = inbox
        await outbox.send(choice, to: inbox.channel.id, on: catalog.api.baseURL, answering: request)
        sent(inbox)
    }

    /// Sends the channel's reply through `send`, which the field's own send makes, true once the outbox
    /// has it. The reply settles every open request and reads the channel.
    public func send(_ inbox: Inbox, using send: () async -> Bool) async {
        guard sending == nil else { return }
        sending = inbox
        guard await send() else {
            sending = nil
            return
        }
        sent(inbox)
    }

    private func sent(_ inbox: Inbox) {
        animate(.sent) { sending = nil }
        announce("Reply sent in \(inbox.channel.name)")
    }
}

extension InboxCards {
    /// Words for a channel's reply, each tap its own, so the same choice tapped again still asks.
    public struct Addition: Equatable, Sendable {
        public let target: ChannelTarget
        public let words: String
        private let id = UUID()
    }

    /// A channel's inbox on its server, as the page shows it.
    public struct Inbox: Equatable, Identifiable, Sendable {
        public let target: ChannelTarget
        /// The channel as the sidebar shows it. The Inbox page keeps a channel whose inbox empties.
        public var channel: Channel
        /// The channel's agents, who sent its messages.
        public var agents: [ChannelAgent]

        public init(target: ChannelTarget, channel: Channel, agents: [ChannelAgent]) {
            self.target = target
            self.channel = channel
            self.agents = agents
        }

        public var id: ChannelTarget { target }
        /// Its open requests and its unread messages for the user, oldest first.
        public var messages: [ChannelMessage] { channel.inbox }
        public var isWaiting: Bool { messages.contains { $0.request == true } }

        /// The member who sent a message, or nil for the lead, the channel's usual voice, which the
        /// page doesn't name.
        public func member(of message: ChannelMessage) -> ChannelAgent? {
            guard let sender = message.sender.agentId, sender != channel.id else { return nil }
            return ChannelAgent(id: sender, in: agents)
        }
    }
}

extension ChannelCatalogStore {
    /// A channel's inbox, less the requests the outbox is answering, which leave until the server
    /// settles them.
    public func unanswered(_ channel: Channel) -> [ChannelMessage] {
        channel.inbox.filter { message in
            message.request != true || outbox?.answers(message.sequence, in: channel.id, on: api.baseURL) != true
        }
    }
}
