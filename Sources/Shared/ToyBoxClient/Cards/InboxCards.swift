import ToyBoxKit
import Foundation
import Observation

/// The inbox cards in the phone's channel list. A row with something in its inbox opens its card in
/// place on a tap, one at a time, and nothing opens on its own. Message opens any row's card lifted
/// for its reply. The card lists the channel's whole inbox as it changes, and the app folds one you
/// tapped open the moment you've read through it with nothing typed. Its reply edits the channel's
/// own draft, so its words show in the channel too and leaving keeps every one, and focusing it lifts
/// the card above the dimmed list. A choice sends as written only while its request is the one open,
/// decided as it's tapped, and otherwise joins that reply. A reply goes to the outbox, so the card
/// lands back in its row with the check at once, and one that ends Not sent waits in its channel with
/// Retry. Putting the keyboard away lands it the same way, without the check. It holds the cards'
/// rules, and the app draws them and supplies their motion.
@MainActor @Observable
public final class InboxCards {
    /// The row whose card the person opened.
    public private(set) var opened: ChannelTarget?
    /// True while the open card's reply is focused, lifted above the list with every other row dimmed.
    public private(set) var isLifted = false
    /// True while the open card came from Message, to type to its channel. It never folds on its own,
    /// and lowering it folds it.
    public private(set) var isMessaging = false
    /// The row a lifted card shrinks back into from above the list, once it sends or lowers.
    package var landing: ChannelTarget? { currentLanding?.target }
    private var currentLanding: Beat?
    /// The row whose card the person tapped open, until the open has played, so the list scrolls the
    /// whole card into view once it has its height.
    package var opening: ChannelTarget? { currentOpen?.target }
    private var currentOpen: Beat?
    /// The row a card tapped open folds back into, until the fold has played.
    package var folding: ChannelTarget? { currentFold?.target }
    private var currentFold: Beat?
    /// The latest choice to join a reply, which the card's field puts in through its own editor, so
    /// Undo takes it back out.
    public private(set) var addition: Addition?
    /// The list's order as the last card opened.
    private var order: [ChannelTarget]?
    /// The row the last reply went to, whose check holds the list's order until it settles.
    private var answered: ChannelTarget?
    @ObservationIgnored private var composer: ChannelComposerSession?
    @ObservationIgnored private let checks: CardChecks
    @ObservationIgnored private let draft: @MainActor (ChannelStore) -> ComposerDraft
    @ObservationIgnored private let announce: @MainActor (String) -> Void

    /// - Parameters:
    ///   - checks: The list's done checks, which a row wears once its reply sends, and the cards' motion.
    ///   - draft: The channel's composer draft, which the reply field edits.
    ///   - announce: Speaks a VoiceOver announcement.
    public init(checks: CardChecks, draft: @escaping @MainActor (ChannelStore) -> ComposerDraft,
                announce: @escaping @MainActor (String) -> Void = CardMotion.announce) {
        self.checks = checks
        self.draft = draft
        self.announce = announce
    }

    /// Opens a row's card, folding any other. `order` is the list's channels, top to bottom.
    public func open(_ target: ChannelTarget, order: [ChannelTarget] = []) {
        guard !isLifted, opened != target else { return }
        checks.clear(target)
        self.order = order
        let open = Beat(target)
        checks.animate(.open) {
            opened = target
            currentOpen = open
            currentLanding = nil
        } completion: { [weak self] in
            if self?.currentOpen == open { self?.currentOpen = nil }
        }
    }

    /// Opens a row's card from Message, lifted for its reply, folding any other. `order` is the list's
    /// channels, top to bottom.
    public func message(_ target: ChannelTarget, order: [ChannelTarget] = []) {
        guard !isLifted else { return }
        checks.clear(target)
        self.order = order
        checks.animate(.open) {
            opened = target
            isLifted = true
            isMessaging = true
            currentLanding = nil
        }
    }

    /// Reads `inbox`'s channel through `sequence`, so its messages through it leave as its card shrinks
    /// around the rest, as a read on another device does, or as it folds, once nothing is left for you,
    /// just as a tap folds it.
    public func read(through sequence: Int, in inbox: Inbox, on catalog: ChannelCatalogStore) {
        func markRead() { Task.immediate { await catalog.markRead(inbox.channel.id, through: sequence) } }
        var read = inbox
        if var channel = catalog.channels.first(where: { $0.id == inbox.channel.id }) {
            channel.read(through: sequence)
            read.channel.inbox = catalog.unanswered(channel)
        }
        // One that leaves you some starts outside any beat, as a read from elsewhere arrives, so the
        // card resizes in its row's own motion.
        guard isReadThrough(read, on: catalog) else { return markRead() }
        let fold = Beat(inbox.target)
        // The catalog shows a read the moment it starts, so starting it here puts that in the fold.
        checks.animate(.open) {
            markRead()
            close()
            currentFold = fold
        } completion: { [weak self] in
            if self?.currentFold == fold { self?.currentFold = nil }
        }
    }

    /// Whether `inbox`'s card, tapped open, has been read through with nothing typed, so it folds back
    /// into its row. A read here folds it as it reads, and the app folds one read anywhere else. A
    /// lifted card, as Message's always is, waits for its reply.
    package func isReadThrough(_ inbox: Inbox, on catalog: ChannelCatalogStore) -> Bool {
        opened == inbox.target && !isLifted && inbox.messages.isEmpty
            && !composer(for: inbox, on: catalog).draft.hasContent
    }

    /// Whether `inbox`'s card is on its way back into its row: from the moment it's read through until
    /// its fold has played, unless it opens again. A read anywhere else empties it before it folds, so
    /// it keeps what it last showed through this, as a tap folds it.
    package func isFolding(_ inbox: Inbox, on catalog: ChannelCatalogStore) -> Bool {
        isReadThrough(inbox, on: catalog) || folding == inbox.target && opened != inbox.target
    }

    /// Folds the open card back into its row, or only `target`'s, unless its reply is lifted.
    public func fold(_ target: ChannelTarget? = nil) {
        guard let opened, target == nil || target == opened, !isLifted else { return }
        let fold = Beat(opened)
        checks.animate(.open) {
            close()
            currentFold = fold
        } completion: { [weak self] in
            if self?.currentFold == fold { self?.currentFold = nil }
        }
    }

    /// Lifts the open card above the list for its reply.
    public func lift(_ target: ChannelTarget) {
        guard opened == target, !isLifted else { return }
        checks.animate(.open) {
            isLifted = true
            currentLanding = nil
        }
    }

    /// Lowers the lifted card, landing it back in its row as a send does, with its words in the
    /// channel's draft. Leaving the app lowers it too, and the card stays open, unless it came from
    /// Message, which folds.
    public func lower() {
        guard isLifted, let opened else { return }
        land(opened) {
            isLifted = false
            if isMessaging { close() }
        }
    }

    /// Lowers and folds the card when the person goes somewhere from the list, or its row leaves the
    /// list, as when its server collapses.
    public func leave() {
        guard opened != nil || currentLanding != nil else { return }
        checks.animate(.open) {
            isLifted = false
            close()
            currentLanding = nil
        }
    }

    private func close() {
        opened = nil
        isMessaging = false
    }

    /// A server's channels in the order they had as the card opened, with any new ones after them,
    /// while a card is open, landing or folding and until the row its reply went to settles its check,
    /// so no activity moves a row out from under the card or its check, where a row moved mid-fold
    /// would jump to its new size and leave a gap.
    package func ordered(_ channels: [Channel], on server: URL) -> [Channel] {
        let holds = opened != nil || landing != nil || folding != nil || answered.map { checks[$0] != nil } == true
        return ChannelListing.ordered(channels, holding: holds ? order : nil, on: server)
    }

    /// The rows whose bottom line the open card covers: its own, and the one above, whose line is the
    /// card's top. `order` is the list's channels, top to bottom.
    package func hiddenLines(order: [ChannelTarget]) -> Set<ChannelTarget> {
        guard let opened, let index = order.firstIndex(of: opened) else { return [] }
        return Set([opened] + order[..<index].suffix(1))
    }

    /// The channel's own reply, which the card's field edits.
    public func composer(for inbox: Inbox, on catalog: ChannelCatalogStore) -> ChannelComposerSession {
        let store = catalog.channel(id: inbox.channel.id)
        if let composer, composer.store === store { return composer }
        // The card sends without opening the channel, so it waits for the channel list's connection.
        // The draft is shared, so a card opened again picks up the words its last one left.
        let composer = ChannelComposerSession(store: store, draft: draft(store)) { [unowned catalog] in
            catalog.phase.failure == nil
        }
        self.composer = composer
        return composer
    }

    /// Whether a choice sends as written: its request is the one open as the catalog has it now,
    /// counting any the outbox is still answering, though the list no longer shows them. Otherwise it
    /// joins the reply. What a choice shows and what its tap does both ask this.
    public static func choiceSends(answering request: Int, channelID: String, on catalog: ChannelCatalogStore) -> Bool {
        catalog.channels.first { $0.id == channelID }?.choiceSends(answering: request) == true
    }

    /// A choice tapped in its open card, decided when it's tapped. It sends as written while its
    /// request is the one open, and otherwise joins the reply, lifting its card.
    public func choose(_ choice: String, answering request: Int, in inbox: Inbox, on catalog: ChannelCatalogStore) async {
        guard opened == inbox.target else { return }
        guard Self.choiceSends(answering: request, channelID: inbox.channel.id, on: catalog) else {
            addition = Addition(target: inbox.target, words: choice)
            lift(inbox.target)
            return
        }
        guard let outbox = catalog.outbox, takeReply(from: inbox) else { return }
        await outbox.send(choice, to: inbox.channel.id, on: catalog.api.baseURL, answering: request)
    }

    /// Takes the choice waiting to join `target`'s reply, once, for the field to put in.
    public func takeAddition(for target: ChannelTarget) -> String? {
        guard let addition, addition.target == target else { return nil }
        self.addition = nil
        return addition.words
    }

    /// Takes `inbox`'s reply as the outbox takes it, before the save, landing the card in the update
    /// that shows the reply. False once the card has closed, so a tap already on its way, like a
    /// second choice, doesn't send again. The reply settles every open request and reads the channel.
    public func takeReply(from inbox: Inbox) -> Bool {
        guard opened == inbox.target else { return false }
        // The card shrinks straight back into its row, which wears the check, and nothing else opens.
        // Each row's check settles on its own, so answering another card leaves this one's in place.
        land(isLifted ? inbox.target : nil) {
            isLifted = false
            close()
            checks.sent(inbox.target)
            answered = inbox.target
        }
        announce("Reply sent in \(inbox.channel.name)")
        return true
    }

    /// Plays `change` in the shrink a sent card makes, with `target`'s card, if any, landing in its row
    /// until the shrink has played.
    private func land(_ target: ChannelTarget?, _ change: () -> Void) {
        let landing = target.map(Beat.init)
        checks.animate(.sent) {
            change()
            if let landing { currentLanding = landing }
        } completion: { [weak self] in
            if let landing, self?.currentLanding == landing { self?.currentLanding = nil }
        }
    }
}

extension InboxCards {
    /// A card opening from `target`'s row, folding or shrinking back into it, each one its own, so one
    /// that ends never ends a newer one, as when the card lifts and lowers again before it lands, or
    /// opens and folds again.
    private struct Beat: Equatable {
        let target: ChannelTarget
        private let id = UUID()

        init(_ target: ChannelTarget) {
            self.target = target
        }
    }

    /// Words for a channel's reply, each tap its own, so the same choice tapped again still asks.
    public struct Addition: Equatable, Sendable {
        public let target: ChannelTarget
        public let words: String
        private let id = UUID()
    }

    /// A channel's inbox on its server, as its card shows it.
    public struct Inbox: Equatable, Identifiable, Sendable {
        public let target: ChannelTarget
        /// The channel as the list shows it.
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
        /// card doesn't name.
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
