import ToyBoxKit
import Foundation
import Observation

@MainActor @Observable
public final class ChannelComposerSession {
    public let store: ChannelStore
    public let draft: ComposerDraft
    public var isSubmitting: Bool { draft.isSubmitting }
    private let isConnected: @MainActor () -> Bool

    /// `isConnected` is the channel's own connection by default. QuickSend and the menu bar pass the
    /// catalog's, since they send without opening the channel.
    public init(store: ChannelStore, draft: ComposerDraft, isConnected: (@MainActor () -> Bool)? = nil) {
        self.store = store
        self.draft = draft
        self.isConnected = isConnected ?? { [unowned store] in store.phase.isConnected }
    }

    /// The outbox queues several messages in order, so only the save itself holds Send.
    public func canSend(isBlocked: @autoclosure () -> Bool = false,
                        hasAdditionalContent: @autoclosure () -> Bool = false) -> Bool {
        // Connection comes first, so an offline session never observes what would block it.
        guard isConnected(), !isBlocked(), store.outbox != nil else { return false }
        return !isSubmitting && draft.isSendable(hasAdditionalContent: hasAdditionalContent())
    }

    /// Hands the draft to the outbox and clears it once the message is saved, unless it changed
    /// meanwhile. `takes` runs as the outbox takes the message, before the save, so a card can land
    /// in the same update that shows it, or keep the draft when its reply has already gone. Returns
    /// the message's ID.
    @discardableResult
    public func send(if takes: () -> Bool = { true }) async -> UUID? {
        guard canSend(), let outbox = store.outbox else { return nil }
        let revision = draft.revision
        // Before anything a view reads changes, the outbox's append included, since SwiftUI draws a
        // change already waiting in an update of its own before the card's landing animates.
        guard takes() else { return nil }
        draft.isSubmitting = true
        defer { draft.isSubmitting = false }
        let attachments = draft.attachments.map(\.attachment)
        // A sending video has no address to read a poster from, so it starts with the tray's.
        for (image, attachment) in zip(draft.attachments, attachments) where image.isVideo {
            if let poster = draft.thumbnail(for: image) {
                ChannelThumbnails.remember(poster, for: attachment, api: store.api)
            }
        }
        let id = await outbox.send(draft.text, attachments: attachments, to: store.id, on: store.api.baseURL)
        draft.clear(ifUnchanged: revision)
        return id
    }

    @discardableResult
    public func reply(to agent: ChannelAgent, insertingPrefix: ((String) -> Bool)? = nil) -> Bool {
        let prefix = "@\(agent.handle) "
        guard !draft.text.hasPrefix(prefix) else { return true }
        if let insertingPrefix {
            return insertingPrefix(prefix)
        }
        draft.text = prefix + draft.text
        return true
    }

    /// Puts words, trimmed, after the reply, a blank line apart, the way a choice joins it while
    /// several requests are open, once. `replacing` makes the edit through the text view, so Undo takes
    /// the words back out. Without it, the draft changes directly. False when nothing was added.
    @discardableResult
    public func addToReply(_ words: String, replacing: ((NSRange, String) -> Bool)? = nil) -> Bool {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.holds(choice: words), let edit = ComposerDraft.joining(words, to: draft.text) else { return false }
        if let replacing { return replacing(edit.range, edit.text) }
        draft.text = (draft.text as NSString).replacingCharacters(in: edit.range, with: edit.text)
        return true
    }
}
