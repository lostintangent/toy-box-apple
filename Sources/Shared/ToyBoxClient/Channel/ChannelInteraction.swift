import ToyBoxKit
import Foundation
import Observation

/// Cross-surface intents within one channel window. Each surface owns its own presentation and
/// only uses this object to ask another surface to do something, such as Reply or Reveal.
@MainActor @Observable
public final class ChannelInteraction {
    /// Transcript filter from the Message View menu. It never changes audience or read policy.
    public var messageView: TranscriptFilter = .all
    public var isInspectorPresented: Bool
    public var isArtifactViewerPresented = false
    private var requestPreviewCoverage: UUID?
    public var isRequestPreviewPresented: Bool { requestPreviewCoverage != nil }

    /// The composer consumes these. `token` changes on every request so repeats still fire.
    public private(set) var replyRequest: (agent: ChannelAgent, token: UUID)?
    /// Words to add to the reply and focus it, like a choice tapped while several requests are open.
    public private(set) var replyAddition: (words: String, token: UUID)?
    public private(set) var pendingComposerFocusRequest: UUID?

    /// The transcript consumes this to scroll to, page toward and briefly highlight a message.
    public private(set) var revealRequest: (sequence: Int, token: UUID)?
    /// How the latest reveal went. A caller compares the token `reveal(sequence:)` returned, so it
    /// never mistakes another reveal or an unrelated paging error for its own.
    public private(set) var revealProgress: RevealProgress?
    /// Consuming the request must not cancel the task handling it.
    public private(set) var revealRequestToken = UUID()
    public private(set) var jumpToLatestRequest = UUID()
    public private(set) var findRequest = UUID()
    public private(set) var findNavigation: (direction: Int, token: UUID)?
    /// Each transcript sets this while Find is open. The phone's Find bar takes the composer's place,
    /// and the Mac's reconnecting notice drops below its Find bar.
    public var isFinding = false
    /// The window presents this, for a preview that can't host a video or a file over itself, like
    /// a request's attachment in a popover that closes when covered.
    public var presentedAttachment: PresentedAttachment?

    public init(isInspectorPresented: Bool = true) {
        self.isInspectorPresented = isInspectorPresented
    }

    public func reply(to agent: ChannelAgent) {
        guard agent.deleted != true else { return }
        replyRequest = (agent, UUID())
    }

    public func addToReply(_ words: String) { replyAddition = (words, UUID()) }

    public func focusComposer() { pendingComposerFocusRequest = UUID() }
    public func consumeComposerFocusRequest(_ token: UUID) {
        if pendingComposerFocusRequest == token { pendingComposerFocusRequest = nil }
    }
    @discardableResult
    public func reveal(sequence: Int) -> UUID {
        revealRequestToken = UUID()
        revealRequest = (sequence, revealRequestToken)
        revealProgress = RevealProgress(token: revealRequestToken, sequence: sequence, outcome: .loading)
        return revealRequestToken
    }

    /// The transcript reports its reveal here. A later reveal replaces the progress, so a stale
    /// completion is ignored.
    public func finishReveal(_ token: UUID, _ outcome: RevealProgress.Outcome) {
        guard revealProgress?.token == token else { return }
        revealProgress?.outcome = outcome
    }

    public func consumeRevealRequest(_ token: UUID) {
        if revealRequest?.token == token { revealRequest = nil }
    }
    public func requestPreviewDidAppear(_ token: UUID) { requestPreviewCoverage = token }
    public func requestPreviewDidDisappear(_ token: UUID) {
        if requestPreviewCoverage == token { requestPreviewCoverage = nil }
    }
    public func jumpToLatest() { jumpToLatestRequest = UUID() }
    public func findInChannel() { findRequest = UUID() }
    public func findNext(_ direction: Int) { findNavigation = (direction, UUID()) }
}

extension ChannelInteraction {
    /// An attachment and where to show it from: a video's resource, or a file's downloaded copy.
    public struct PresentedAttachment: Identifiable {
        public let id = UUID()
        public let attachment: ChannelAttachment
        public let url: URL

        public init(attachment: ChannelAttachment, url: URL) {
            self.attachment = attachment
            self.url = url
        }
    }
}

public struct RevealProgress: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case loading
        /// Finished. A reveal never checks where it landed, so only a failed history page fails it.
        case revealed
        case failed(String)
    }

    public let token: UUID
    public let sequence: Int
    public var outcome: Outcome

    public init(token: UUID, sequence: Int, outcome: Outcome) {
        self.token = token
        self.sequence = sequence
        self.outcome = outcome
    }
}
