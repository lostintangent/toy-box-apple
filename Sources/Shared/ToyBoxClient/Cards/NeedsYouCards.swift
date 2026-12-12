import ToyBoxKit
import Foundation
import Observation

/// The Needs You cards in the phone's channel list: a waiting channel's row shows its question, a tap
/// opens its card, one at a time, and a choice or a typed reply answers it without opening the
/// channel. A choice sends at once only while its request is the only one open. Nothing opens on its
/// own. A reply goes to the outbox, so the card closes with its check at once, and a reply that ends
/// Not sent brings its request back as a waiting row. It holds the cards' rules, and the app draws
/// them and supplies their motion.
@MainActor @Observable
public final class NeedsYouCards {
    public enum Phase: Equatable {
        /// The card lifted above the list, with the field for a typed reply.
        case composing
        /// The outbox is saving the reply, which holds the card for that moment.
        case sending
    }

    /// What a waiting channel's row shows.
    package enum Row: Equatable {
        /// The open card, with its whole question, choices and Reply.
        case card(ChannelWaitingRequest)
        /// A waiting row, with its question in one line.
        case question(ChannelWaitingRequest)
    }

    /// An answer from the open card, from its start until it's sent, cancelled or left.
    private struct Answer {
        let entry: ChannelWaitingRequest
        let isLifted: Bool
        let store: ChannelStore
        /// Leads a typed reply, so it goes to the requester.
        let handle: String?
        var phase: Phase
    }

    private var answer: Answer?
    /// The typed reply, kept while its card lands, or the chosen reply once it's sending.
    public var words = ""
    /// The card the person opened, which stays open while its request waits.
    public private(set) var opened: ChannelWaitingRequest.ID?
    /// A sent typed reply's card while it shrinks from above the list back into its row.
    package private(set) var landing: ChannelWaitingRequest?
    @ObservationIgnored private let checks: CardChecks
    @ObservationIgnored private let draft: @MainActor (ChannelStore) -> ComposerDraft
    @ObservationIgnored private let announce: @MainActor (String) -> Void

    /// - Parameters:
    ///   - checks: The list's done checks, which a row wears once its reply sends, and the cards' motion.
    ///   - draft: The channel's composer draft, which keeps a typed reply left mid-way.
    ///   - announce: Speaks a VoiceOver announcement.
    public init(checks: CardChecks, draft: @escaping @MainActor (ChannelStore) -> ComposerDraft,
                 announce: @escaping @MainActor (String) -> Void = CardMotion.announce) {
        self.checks = checks
        self.draft = draft
        self.announce = announce
    }

    /// The request being answered, as it was when the answer began, since the waiting requests drop
    /// it once the outbox has the answer.
    public var replying: ChannelWaitingRequest? { answer?.entry }
    public var phase: Phase? { answer?.phase }
    /// True while a typed reply holds the list, with its card lifted and every other row dimmed.
    public var isLifted: Bool { answer?.isLifted == true }

    /// The open card among every server's waiting requests: the one being answered, otherwise the
    /// one the person opened while it waits. A request opens only once its words are known.
    public func card(in waiting: [ChannelWaitingRequest]) -> ChannelWaitingRequest? {
        if let replying { return waiting.first { $0.id == replying.id } ?? replying }
        return waiting.first { $0.id == opened && $0.request != nil }
    }

    /// What each waiting row shows, by channel on its server. A request whose words aren't known yet
    /// leaves its channel an ordinary row.
    package func rows(in waiting: [ChannelWaitingRequest]) -> [ChannelTarget: Row] {
        var rows: [ChannelTarget: Row] = [:]
        for entry in waiting where entry.request != nil { rows[entry.target] = .question(entry) }
        if let open = card(in: waiting) { rows[open.target] = .card(open) }
        return rows
    }

    /// The rows whose bottom line the open card covers: its own, and the one above, whose line is the
    /// card's top. `order` is the list's channels, top to bottom.
    package func hiddenLines(in waiting: [ChannelWaitingRequest], order: [ChannelTarget]) -> Set<ChannelTarget> {
        guard let open = card(in: waiting)?.target, let index = order.firstIndex(of: open) else { return [] }
        return Set([open] + order[..<index].suffix(1))
    }

    /// Opens a waiting row's card, closing any other.
    public func open(_ request: ChannelWaitingRequest.ID) {
        guard answer == nil, opened != request else { return }
        checks.animate(.open) { opened = request }
    }

    /// Folds the open card back into its row. A reply holds its card until the reply ends.
    public func fold() {
        guard opened != nil else { return }
        checks.animate(.open) { opened = nil }
    }

    /// Sends a choice at once as written while its request is the only one open. A reply answers every
    /// open request, so with several, the choice lifts the card into a typed reply that starts with it.
    public func send(_ choice: String, to entry: ChannelWaitingRequest, on store: ChannelStore) async {
        guard answer == nil else { return }
        guard entry.choiceSends else { return lift(entry, on: store, words: choice) }
        guard store.outbox != nil else { return }
        opened = entry.id
        answer = Answer(entry: entry, isLifted: false, store: store, handle: nil, phase: .sending)
        words = choice
        await deliver(choice)
    }

    /// Lifts the card above the list with an empty field for a typed reply, which goes to the
    /// requester by leading with their handle.
    public func reply(to entry: ChannelWaitingRequest, on store: ChannelStore) {
        guard answer == nil else { return }
        lift(entry, on: store, words: "")
    }

    private func lift(_ entry: ChannelWaitingRequest, on store: ChannelStore, words: String) {
        checks.animate(.open) {
            landing = nil
            opened = entry.id
            answer = Answer(entry: entry, isLifted: true, store: store, handle: entry.request?.requester?.handle,
                            phase: .composing)
            self.words = words
        }
    }

    /// True when the typed reply has words to send.
    public var canSend: Bool {
        phase == .composing && answer?.store.outbox != nil
            && ChannelNotification.Reply(words, to: answer?.handle) != nil
    }

    /// Sends the typed reply.
    public func send() async {
        guard canSend, let content = ChannelNotification.Reply(words, to: answer?.handle)?.content else { return }
        await deliver(content)
    }

    private func deliver(_ content: String) async {
        guard let answer, let outbox = answer.store.outbox else { return }
        let entry = answer.entry
        self.answer?.phase = .sending
        // The request stops waiting as the outbox takes the reply, and the card holds until it's saved.
        await outbox.send(content, to: entry.channel.id, on: answer.store.api.baseURL, answering: entry.sequence)
        guard self.answer?.entry.id == entry.id, self.answer?.phase == .sending else { return }
        // The card shrinks straight back into its row, which wears the check, and nothing else opens.
        // Each row's check settles on its own, so answering another card leaves this one's in place.
        // A typed reply's words fade with its card rather than blanking as it lands.
        checks.animate(.sent) {
            // The card ends with its answer, so if the reply ends Not sent, its request comes back
            // as a waiting row without opening or moving the list.
            opened = nil
            checks.sent(entry.target)
            if answer.isLifted {
                landing = entry
                self.answer = nil
            } else {
                close()
            }
        }
        announce("Reply sent in \(entry.channel.name)")
        guard landing?.id == entry.id else { return }
        await checks.pause(.seconds(0.35))
        guard landing?.id == entry.id else { return }
        landing = nil
        if self.answer == nil { words = "" }
    }

    /// Lowers a typed reply back into its row and discards its words.
    public func cancel() {
        guard phase == .composing else { return }
        checks.animate(.open) { close() }
    }

    /// Ends the reply when something takes the person away from the list. A typed reply's words
    /// become the channel's draft, after any draft already there.
    public func leave() {
        if phase == .composing, let store = answer?.store { draft(store).append(words) }
        if phase != .sending { close() }
    }

    private func close() {
        answer = nil
        words = ""
    }
}
