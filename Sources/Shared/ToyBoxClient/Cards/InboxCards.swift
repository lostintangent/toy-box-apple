import ToyBoxKit
import Foundation
import Observation

/// The inbox cards in the phone's channel list. A row with something in its inbox, or a widget, lifts its
/// card over the dimmed list on a tap, one at a time, and nothing opens on its own. Message opens any
/// row's card with the keyboard up for its reply. The card lists the channel's whole inbox as it changes,
/// with the channel's widget as a page of its own, and the app folds one you tapped open the moment
/// you've read through it with nothing typed, unless its widget is left to show. Its reply edits
/// the channel's own draft, so its words show in the channel too and leaving keeps every one. A choice
/// sends as written only while its request is the one open, decided as it's tapped, and otherwise joins
/// that reply. A reply or a widget's button goes to the outbox, so the card lands back in its row with
/// the check at once, and one that ends Not sent waits in its channel with Retry. Putting the keyboard
/// away lands a card from Message the same way, without the check. It holds the cards' rules, and the
/// app draws them and supplies their motion.
@MainActor @Observable
public final class InboxCards {
    /// The row whose card the person opened, which the card covers over the dimmed list.
    public private(set) var opened: ChannelTarget?
    /// True while the open card's reply is focused, with the keyboard up for it.
    public private(set) var isReplyFocused = false
    /// True while the open card came from Message, to type to its channel. It never folds on its own,
    /// and lowering it folds it.
    public private(set) var isMessaging = false
    /// The row a card shrinks back into once it sends, or once Message's lowers, until the shrink has
    /// played.
    package var landing: ChannelTarget? { currentLanding?.target }
    private var currentLanding: Beat?
    /// The row a card folds back into, reversing its open, until the fold has played.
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

    /// Opens a row's card, folding any other. Message opens it `messaging`, with the keyboard up for its
    /// reply, even once it's open. `order` is the list's channels, top to bottom.
    public func open(_ target: ChannelTarget, order: [ChannelTarget] = [], messaging: Bool = false) {
        guard !isReplyFocused, messaging || opened != target else { return }
        checks.clear(target)
        self.order = order
        checks.animate(.open) {
            opened = target
            isReplyFocused = messaging
            isMessaging = messaging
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
        // Only the inbox page has messages to tap, so reading its last folds a card with a widget too.
        read.widget = nil
        // One that leaves you some starts outside any beat, as a read from elsewhere arrives, so the
        // card resizes in its row's own motion.
        guard isReadThrough(read, on: catalog) else { return markRead() }
        // The catalog shows a read the moment it starts, so starting it here puts that in the fold.
        fold(inbox.target, markRead)
    }

    /// Whether `inbox`'s card, tapped open, has been read through with nothing typed, so it folds back
    /// into its row. A read here folds it as it reads, and the app folds one read anywhere else. A
    /// card with its reply focused, as Message's always is, waits for that reply. One with a widget
    /// shows that instead, since looking at a widget reads nothing and the card never folds on its own
    /// while it shows.
    package func isReadThrough(_ inbox: Inbox, on catalog: ChannelCatalogStore) -> Bool {
        opened == inbox.target && !isReplyFocused && inbox.messages.isEmpty && inbox.widget == nil
            && !composer(for: inbox, on: catalog).draft.hasContent
    }

    /// Whether `inbox`'s card is on its way back into its row: from the moment it's read through until
    /// its fold has played, unless it opens again. A read anywhere else empties it before it folds, so
    /// it keeps what it last showed through this, as a tap folds it.
    package func isFolding(_ inbox: Inbox, on catalog: ChannelCatalogStore) -> Bool {
        isReadThrough(inbox, on: catalog) || folding == inbox.target && opened != inbox.target
    }

    /// Folds the open card back into its row, or only `target`'s, putting any keyboard away with its
    /// words kept in the channel's draft.
    public func fold(_ target: ChannelTarget? = nil) {
        guard let opened, target == nil || target == opened else { return }
        fold(opened) {}
    }

    /// Plays `change` in the fold that reverses `target`'s open, with its row holding until it has.
    private func fold(_ target: ChannelTarget, _ change: () -> Void) {
        let fold = Beat(target)
        checks.animate(.open) {
            change()
            isReplyFocused = false
            close()
            currentFold = fold
            currentLanding = nil
        } completion: { [weak self] in
            if self?.currentFold == fold { self?.currentFold = nil }
        }
    }

    /// Focuses the open card's reply, raising the keyboard.
    public func focusReply(_ target: ChannelTarget) {
        guard opened == target, !isReplyFocused else { return }
        checks.animate(.open) {
            isReplyFocused = true
            currentLanding = nil
        }
    }

    /// Puts the keyboard away, with the reply's words in the channel's draft, and the card stays open.
    /// Leaving the app does too. A card from Message lands back in its row as a send does.
    public func lower() {
        guard isReplyFocused, let opened else { return }
        land(isMessaging ? opened : nil) {
            isReplyFocused = false
            if isMessaging { close() }
        }
    }

    /// Steps back once, as the card's name, a tap on the dimmed list or Escape does: putting the
    /// keyboard away while the reply is focused, as `lower()` does, and otherwise folding the card.
    public func back() {
        if isReplyFocused { lower() } else { fold() }
    }

    /// Folds the card when the person goes somewhere from the list, or its row leaves the list, as
    /// when its server collapses, and ends any landing.
    public func leave() {
        if let opened {
            fold(opened) {}
        } else if currentLanding != nil {
            checks.animate(.open) { currentLanding = nil }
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

    /// A choice tapped in its open card, which sends as the catalog decides, landing the card, and
    /// otherwise joins the reply, focusing it.
    public func choose(_ choice: String, answering request: Int, in inbox: Inbox, on catalog: ChannelCatalogStore) async {
        guard opened == inbox.target,
              await !catalog.choose(choice, answering: request, in: inbox.channel.id, if: { takeReply(from: inbox) })
        else { return }
        addition = Addition(target: inbox.target, words: choice)
        focusReply(inbox.target)
    }

    /// A widget button tapped in its open card, which sends its message through the outbox as a reply
    /// does, landing the card with its check.
    public func send(_ button: ChannelWidget.Button, in inbox: Inbox, on catalog: ChannelCatalogStore) async {
        guard let outbox = catalog.outbox, takeReply(from: inbox) else { return }
        await outbox.send(button.send, to: inbox.channel.id, on: catalog.api.baseURL)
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
        land(inbox.target) {
            isReplyFocused = false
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
    /// A card folding or shrinking back into `target`'s row, each one its own, so one that ends never
    /// ends a newer one, as when the card opens and folds again before it has folded.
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
        /// The channel's widget, its newest, which its card shows as a page of its own.
        public var widget: ChannelWidgetFile?

        public init(target: ChannelTarget, channel: Channel, agents: [ChannelAgent], widget: ChannelWidgetFile? = nil) {
            self.target = target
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

        /// Whether its row opens a card rather than the channel: it has something waiting or a widget.
        public var opensCard: Bool { !messages.isEmpty || widget != nil }

        /// The card's pages: its inbox while that has something or there's no widget, then its widget.
        /// It opens on the first, and it switches between them only when it has both.
        public var pages: [Page] {
            (messages.isEmpty && widget != nil ? [] : [.inbox]) + (widget == nil ? [] : [.widget])
        }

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

    /// Whether a choice sends as written: its request is the one open as the catalog has it now,
    /// counting any the outbox is still answering, though the inbox no longer shows them. Otherwise it
    /// joins the reply. What a choice shows and what its tap does both ask this.
    public func choiceSends(answering request: Int, in channelID: String) -> Bool {
        channels.first { $0.id == channelID }?.choiceSends(answering: request) == true
    }

    /// A choice tapped in a channel's inbox, decided as it's tapped: false when it joins the reply, for the
    /// field beside it to put in so Undo takes it out, and otherwise sent as written once `takes` claims it,
    /// unless the outbox is already answering its request, as when a tap was already on its way.
    public func choose(_ choice: String, answering request: Int, in channelID: String,
                       if takes: () -> Bool) async -> Bool {
        guard choiceSends(answering: request, in: channelID) else { return false }
        guard let outbox, !outbox.answers(request, in: channelID, on: api.baseURL), takes() else { return true }
        await outbox.send(choice, to: channelID, on: api.baseURL, answering: request)
        return true
    }
}
