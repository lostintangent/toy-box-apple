import ToyBoxKit
import Foundation
import Observation

/// The inbox cards on the phone's Inbox page, one per channel. Each lists the channel's whole inbox,
/// and a choice or a typed reply answers it without opening the channel. A choice sends at once only
/// while its request is the only one open, and otherwise joins the reply. A typed reply edits the
/// channel's own draft, so leaving keeps every word, and only Cancel takes back what was typed on the
/// card. A reply goes to the outbox, so the card lets it go at once, and one that ends Not sent waits
/// in its channel with Retry. It holds the cards' rules, and the app draws them and supplies their motion.
@MainActor @Observable
public final class InboxCards {
    public enum Phase: Equatable {
        /// The card holds a typed reply, with the channel's draft in its field.
        case composing
        /// The outbox is saving the reply, which holds the card for that moment.
        case sending
    }

    /// An answer from a card, from its start until it's sent, cancelled or left.
    private struct Answer {
        let inbox: Inbox
        let composer: ChannelComposerSession
        /// The draft's words when the card took the reply, which Cancel puts back.
        let before: String
        var phase: Phase
    }

    private var answer: Answer?
    @ObservationIgnored private let draft: @MainActor (ChannelStore) -> ComposerDraft
    @ObservationIgnored private let animate: @MainActor (CardMotion, () -> Void) -> Void
    @ObservationIgnored private let announce: @MainActor (String) -> Void

    /// - Parameters:
    ///   - draft: The channel's composer draft, which a typed reply edits.
    ///   - animate: Plays a card's beat.
    ///   - announce: Speaks a VoiceOver announcement.
    public init(draft: @escaping @MainActor (ChannelStore) -> ComposerDraft,
                animate: @escaping @MainActor (CardMotion, () -> Void) -> Void,
                announce: @escaping @MainActor (String) -> Void = CardMotion.announce) {
        self.draft = draft
        self.animate = animate
        self.announce = announce
    }

    /// The inbox being answered, as it was when the answer began, since the list drops it once the
    /// outbox has the answer.
    public var replying: Inbox? { answer?.inbox }
    public var phase: Phase? { answer?.phase }
    /// The channel's draft that the typed reply edits.
    public var typedReply: ComposerDraft? { answer?.phase == .composing ? answer?.composer.draft : nil }

    /// Sends a choice at once as written while its request is the only one open. A reply answers every
    /// open request, so with several, the choice joins the channel's draft, and the card takes a typed
    /// reply that starts with it, or adds to the one it holds.
    public func send(_ choice: String, to request: ChannelMessage, in inbox: Inbox, on catalog: ChannelCatalogStore) async {
        if let answer, answer.phase == .composing, answer.inbox.target == inbox.target {
            add(choice, to: answer.composer)
            return
        }
        guard answer == nil else { return }
        guard inbox.choiceSends else {
            take(inbox, on: catalog, adding: choice)
            return
        }
        let composer = composer(for: inbox, on: catalog)
        guard let outbox = composer.store.outbox else { return }
        answer = Answer(inbox: inbox, composer: composer, before: composer.draft.text, phase: .sending)
        await outbox.send(choice, to: inbox.channel.id, on: catalog.api.baseURL, answering: request.sequence)
        await sent(inbox)
    }

    /// Opens the card's field with the channel's draft for a typed reply, which goes to the lead.
    public func reply(in inbox: Inbox, on catalog: ChannelCatalogStore) {
        guard answer == nil else { return }
        take(inbox, on: catalog)
    }

    private func take(_ inbox: Inbox, on catalog: ChannelCatalogStore, adding choice: String? = nil) {
        let composer = composer(for: inbox, on: catalog)
        let before = composer.draft.text
        animate(.open) {
            answer = Answer(inbox: inbox, composer: composer, before: before, phase: .composing)
        }
        if let choice { add(choice, to: composer) }
    }

    /// A choice joins the reply once, so one the reply already holds, which shows its check, leaves it as it is.
    private func add(_ choice: String, to composer: ChannelComposerSession) {
        if !composer.draft.holds(choice: choice) { composer.addToReply(choice) }
    }

    private func composer(for inbox: Inbox, on catalog: ChannelCatalogStore) -> ChannelComposerSession {
        let store = catalog.channel(id: inbox.channel.id)
        // The card sends without opening the channel, so it waits for the channel list's connection.
        return ChannelComposerSession(store: store, draft: draft(store)) { [unowned catalog] in
            catalog.phase.failure == nil
        }
    }

    /// True when the typed reply can send.
    public var canSend: Bool {
        guard let answer, answer.phase == .composing else { return false }
        return answer.composer.canSend()
    }

    /// Sends the channel's draft, which settles every open request and reads the channel.
    public func send() async {
        guard canSend, let answer else { return }
        self.answer?.phase = .sending
        // The inbox stops showing as the outbox takes the reply, and the card holds until it's saved.
        guard await answer.composer.send() != nil else {
            self.answer?.phase = .composing
            return
        }
        await sent(answer.inbox)
    }

    private func sent(_ inbox: Inbox) async {
        guard let answer = self.answer, answer.inbox.target == inbox.target, answer.phase == .sending else { return }
        animate(.sent) { close() }
        announce("Reply sent in \(inbox.channel.name)")
    }

    /// Closes a typed reply's field and takes back what was typed on the card.
    public func cancel() {
        guard let answer, answer.phase == .composing else { return }
        animate(.open) {
            answer.composer.draft.text = answer.before
            close()
        }
    }

    /// Ends the reply when the person leaves the page. Its words stay in the channel's draft.
    public func leave() {
        if phase != .sending { close() }
    }

    private func close() {
        answer = nil
    }
}

extension InboxCards {
    /// A channel's inbox on its server, as its card shows it.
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
        /// Whether a tapped choice sends at once. See `SuggestedReplies.choiceSends(openRequests:)`.
        public var choiceSends: Bool { SuggestedReplies.choiceSends(openRequests: channel.requests.count) }

        public func sender(of message: ChannelMessage) -> ChannelAgent? {
            message.sender.agentId.map { ChannelAgent(id: $0, in: agents) }
        }
    }
}
