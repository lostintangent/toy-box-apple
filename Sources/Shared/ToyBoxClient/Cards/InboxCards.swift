import ToyBoxKit
import Foundation
import Observation

/// The inbox cards in the phone's channel list and its Inbox page. A waiting row opens its card on a
/// tap, and any other row with unread messages from its count, one at a time, and nothing opens on its own. The card
/// lists the channel's whole inbox, and a choice or a typed reply answers it without opening the
/// channel. A choice sends at once only while its request is the only one open, and otherwise joins
/// the reply. A typed reply edits the channel's own draft, so leaving keeps every word, and only
/// Cancel takes back what was typed on the card. A reply goes to the outbox, so the card closes with
/// its check at once, and one that ends Not sent brings its inbox back as a row. It holds the cards'
/// rules, and the app draws them and supplies their motion.
@MainActor @Observable
public final class InboxCards {
    public enum Phase: Equatable {
        /// The card holds a typed reply, with the channel's draft in its field.
        case composing
        /// The outbox is saving the reply, which holds the card for that moment.
        case sending
    }

    /// What the row of a channel with something in its inbox shows. A row whose inbox holds no
    /// request stays an ordinary row, whose count opens its card.
    package enum Row: Equatable {
        /// The open card, with the whole inbox.
        case card(Inbox)
        /// A waiting row, which opens its card on a tap.
        case waiting(Inbox)
    }

    /// The card the person opened.
    private struct Opening: Equatable {
        let target: ChannelTarget
        /// The newest message in the inbox when it opened. The card stays open while the inbox still
        /// holds it or anything older, so a new message joins the open card, but an inbox that empties and
        /// fills again stays closed.
        let through: Int

        init(_ inbox: Inbox) {
            target = inbox.target
            through = inbox.messages.last?.sequence ?? 0
        }

        func holds(_ inbox: Inbox) -> Bool {
            guard inbox.target == target, let oldest = inbox.messages.first else { return false }
            return oldest.sequence <= through
        }
    }

    /// An answer from a card, from its start until it's sent, cancelled or left.
    private struct Answer {
        let inbox: Inbox
        let isLifted: Bool
        let composer: ChannelComposerSession
        /// The draft's words when the card took the reply, which Cancel puts back.
        let before: String
        var phase: Phase
    }

    private var answer: Answer?
    private var opened: Opening?
    /// A sent typed reply's card while it shrinks from above the list back into its row.
    package private(set) var landing: Inbox?
    @ObservationIgnored private let checks: CardChecks
    @ObservationIgnored private let draft: @MainActor (ChannelStore) -> ComposerDraft
    @ObservationIgnored private let announce: @MainActor (String) -> Void

    /// - Parameters:
    ///   - checks: The list's done checks, which a row wears once its reply sends, and the cards' motion.
    ///   - draft: The channel's composer draft, which a typed reply edits.
    ///   - announce: Speaks a VoiceOver announcement.
    public init(checks: CardChecks, draft: @escaping @MainActor (ChannelStore) -> ComposerDraft,
                announce: @escaping @MainActor (String) -> Void = CardMotion.announce) {
        self.checks = checks
        self.draft = draft
        self.announce = announce
    }

    /// The inbox being answered, as it was when the answer began, since the list drops it once the
    /// outbox has the answer.
    public var replying: Inbox? { answer?.inbox }
    public var phase: Phase? { answer?.phase }
    /// True while a typed reply holds the card, lifted above the list with every other row dimmed.
    public var isLifted: Bool { answer?.isLifted == true }
    /// The channel's draft that the typed reply edits.
    public var typedReply: ComposerDraft? { answer?.phase == .composing ? answer?.composer.draft : nil }

    /// The open card among every channel's inbox: the one being answered, otherwise the one the
    /// person opened.
    public func card(in inboxes: [ChannelTarget: Inbox]) -> Inbox? {
        if let replying { return inboxes[replying.target] ?? replying }
        guard let opened, let inbox = inboxes[opened.target], opened.holds(inbox) else { return nil }
        return inbox
    }

    /// What each row with something in its inbox shows, by channel on its server.
    package func rows(in inboxes: [ChannelTarget: Inbox]) -> [ChannelTarget: Row] {
        var rows = inboxes.filter(\.value.isWaiting).mapValues(Row.waiting)
        if let open = card(in: inboxes) { rows[open.target] = .card(open) }
        return rows
    }

    /// The rows whose bottom line the open card covers: its own, and the one above, whose line is the
    /// card's top. `order` is the list's channels, top to bottom.
    package func hiddenLines(in inboxes: [ChannelTarget: Inbox], order: [ChannelTarget]) -> Set<ChannelTarget> {
        guard let open = card(in: inboxes)?.target, let index = order.firstIndex(of: open) else { return [] }
        return Set([open] + order[..<index].suffix(1))
    }

    /// Opens a row's card, closing any other.
    public func open(_ inbox: Inbox) {
        guard answer == nil, opened?.holds(inbox) != true else { return }
        checks.animate(.open) { opened = Opening(inbox) }
    }

    /// Folds the open card back into its row. A reply holds its card until the reply ends.
    public func fold() {
        guard opened != nil else { return }
        checks.animate(.open) { opened = nil }
    }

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
        answer = Answer(inbox: inbox, isLifted: false, composer: composer, before: composer.draft.text, phase: .sending)
        await outbox.send(choice, to: inbox.channel.id, on: catalog.api.baseURL, answering: request.sequence)
        await sent(inbox)
    }

    /// Lifts the card with the channel's draft in its field for a typed reply. A reply to a member's
    /// message mentions them, as Reply in the transcript does, and anything else goes to the lead.
    public func reply(in inbox: Inbox, to sender: ChannelAgent? = nil, on catalog: ChannelCatalogStore) {
        guard answer == nil else { return }
        let composer = take(inbox, on: catalog)
        if let sender, sender.id != inbox.channel.id, sender.deleted != true { composer.reply(to: sender) }
    }

    @discardableResult
    private func take(_ inbox: Inbox, on catalog: ChannelCatalogStore, adding choice: String? = nil) -> ChannelComposerSession {
        let composer = composer(for: inbox, on: catalog)
        let before = composer.draft.text
        checks.animate(.open) {
            landing = nil
            opened = Opening(inbox)
            answer = Answer(inbox: inbox, isLifted: true, composer: composer, before: before, phase: .composing)
        }
        if let choice { add(choice, to: composer) }
        return composer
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
        // The card shrinks straight back into its row, which wears the check, and nothing else opens.
        // Each row's check settles on its own, so answering another card leaves this one's in place.
        checks.animate(.sent) {
            // The card ends with its answer, so if the reply ends Not sent, its inbox comes back as a
            // row without opening or moving the list.
            opened = nil
            checks.sent(inbox.target)
            if answer.isLifted { landing = inbox }
            close()
        }
        announce("Reply sent in \(inbox.channel.name)")
        guard landing?.target == inbox.target else { return }
        await checks.pause(.seconds(0.35))
        guard landing?.target == inbox.target else { return }
        landing = nil
    }

    /// Lowers a typed reply back into its row and takes back what was typed on the card.
    public func cancel() {
        guard let answer, answer.phase == .composing else { return }
        checks.animate(.open) {
            answer.composer.draft.text = answer.before
            close()
        }
    }

    /// Ends the reply when something takes the person away from the list. Its words stay in the
    /// channel's draft.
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
        /// The channel as the list shows it. The Inbox page keeps a channel whose inbox empties.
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

        /// The newest open request as a waiting row's line, after its sender's name when a member asked.
        public var question: String? {
            guard let request = messages.last(where: { $0.request == true }) else { return nil }
            let quote = ChannelRequestMessage(message: request, agents: agents).quote
            guard let sender = sender(of: request), sender.id != channel.id else { return quote }
            return "\(sender.name): \(quote)"
        }
    }
}

extension [ChannelCatalogStore] {
    /// Every channel with something in its inbox, by channel on its server. Like the waiting
    /// requests, it leaves out archived channels and a channel the outbox is answering, and reads an
    /// open channel from its own store.
    @MainActor public func inboxes(open: Set<ChannelTarget> = []) -> [ChannelTarget: InboxCards.Inbox] {
        var inboxes: [ChannelTarget: InboxCards.Inbox] = [:]
        for catalog in self {
            let server = ChannelTarget.normalizedServer(catalog.api.baseURL)
            let listing = ChannelListing(catalog: catalog,
                                         openChannelIDs: Set(open.filter { $0.serverURL == server }.map(\.channelID)))
            for listed in catalog.channels where listed.group != .archived {
                let channel = listing.channel(listed)
                // A reply settles everything in the inbox, so it reads as answered while it's sending.
                guard !channel.inbox.isEmpty,
                      catalog.outbox?.answers(channel.requestSequence ?? 0, in: channel.id, on: catalog.api.baseURL) != true,
                      let target = ChannelTarget(serverURL: server, channelID: channel.id)
                else { continue }
                inboxes[target] = InboxCards.Inbox(target: target, channel: channel, agents: listing.agents(channel))
            }
        }
        return inboxes
    }
}
