import ToyBoxKit
import Foundation
import Testing
@testable import ToyBoxIntelligence

enum TestChannel {
    static let server = URL(string: "http://127.0.0.1:3210")!

    static func fixture(_ name: String) throws -> ChannelState {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(ChannelState.self, from: Data(contentsOf: url))
    }

    static func openRequests(_ state: ChannelState) -> [ChannelMessage] {
        state.messages.filter { $0.sequence == state.channel.requestSequence }
    }

    /// The studio demo's agents with the given messages.
    static func state(_ messages: [ChannelMessage], requestSequence: Int? = nil) throws -> ChannelState {
        var state = try fixture("studio-demo")
        state.messages = messages
        state.channel.requestSequence = requestSequence
        return state
    }

    /// The studio demo as a catch-up request, optionally trimmed to the messages through `requestSequence`.
    static func studioCatchUp(requestSequence: Int? = nil) throws -> CatchUpRequest {
        var state = try fixture("studio-demo")
        if let requestSequence {
            state.messages.removeAll { $0.sequence > requestSequence }
            state.channel.requestSequence = requestSequence
        }
        return try #require(CatchUpRequest(server: server, state: state, unreadAfter: 8,
                                           minimumUnread: 1, minimumCharacters: 0))
    }

    static func message(_ sequence: Int, from sender: String = "studio-demo", _ text: String,
                        request: Bool? = nil, images: Int = 0) -> ChannelMessage {
        ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-22T10:00:00.000Z",
                       sender: sender == "user" ? .user : .agent(sender), content: .text(text), request: request,
                       attachments: images == 0 ? nil : (0..<images).map { ChannelAttachment(name: "image-\($0).png") })
    }

    static func event(_ sequence: Int, _ content: ChannelSystemContent) -> ChannelMessage {
        ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-22T10:00:00.000Z",
                       sender: .system, content: .system(content))
    }

    static let paragraph = """
        Messages and reconnects now share one public Channel state, so a reconnect replays exactly what \
        the reader missed and nothing else. I also moved read receipts behind the same reducer, which \
        keeps them monotonic across tabs. The old polling path is gone, and the transcript no longer \
        flickers when a snapshot arrives late.
        """
}

/// Answers catch-ups in turn, then keeps the last result (declining when there are none), answers
/// `cachedCatchUp(_:)` from `cached`, and answers alt text with `text`. `count` tallies every model call. A `holding` service suspends each call until
/// the test answers it, so tests can interleave cancellation, timeouts and late answers. Like the live
/// queue, a cancelled catch-up declines at once, while alt text waits for its answer.
actor ScriptedIntelligence: ChannelIntelligenceService {
    nonisolated let availability: IntelligenceAvailability
    nonisolated let cached: [CatchUpRequest.Key: CatchUp?]
    private var results: [CatchUp?]
    private let text: String?
    private let holding: Bool
    private var catchUps: [CheckedContinuation<CatchUp?, Never>?] = []
    private var altTexts: [CheckedContinuation<String?, Never>?] = []
    private var waiters: [(calls: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private(set) var count = 0

    init(availability: IntelligenceAvailability = .available, results: [CatchUp?] = [],
         cached: [CatchUpRequest.Key: CatchUp?] = [:], text: String? = nil, holding: Bool = false) {
        self.availability = availability
        self.cached = cached
        self.results = results
        self.text = text
        self.holding = holding
    }

    func catchUp(_ request: CatchUpRequest) async -> CatchUp? {
        count += 1
        guard holding else { return results.count > 1 ? results.removeFirst() : results.first ?? nil }
        let index = catchUps.count
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                catchUps.append(continuation)
                resumeWaiters()
            }
        } onCancel: {
            Task { await self.answer(index, with: nil) }
        }
    }

    nonisolated func cachedCatchUp(_ request: CatchUpRequest) -> CatchUp?? { cached[request.key] }

    func altText(_ request: AltTextRequest) async -> String? {
        count += 1
        guard holding else { return text }
        return await withCheckedContinuation { continuation in
            altTexts.append(continuation)
            resumeWaiters()
        }
    }

    func waitForCalls(_ calls: Int) async {
        if count >= calls { return }
        await withCheckedContinuation { waiters.append((calls, $0)) }
    }

    func answer(_ index: Int, with result: CatchUp?) {
        let continuation = catchUps[index]
        catchUps[index] = nil
        continuation?.resume(returning: result)
    }

    func answerAll(with result: CatchUp?) {
        for index in catchUps.indices { answer(index, with: result) }
    }

    func answerAltText(_ result: String?) {
        for index in altTexts.indices {
            altTexts[index]?.resume(returning: result)
            altTexts[index] = nil
        }
    }

    private func resumeWaiters() {
        let ready = waiters.filter { $0.calls <= count }
        waiters.removeAll { $0.calls <= count }
        for waiter in ready { waiter.continuation.resume() }
    }
}

extension Grounding {
    func line(_ text: String, citing sequences: [Int], allowed: Set<Int>) -> CatchUp.Line? {
        guard case .kept(let line) = verdict(text, citing: sequences, allowed: allowed) else { return nil }
        return line
    }
}

extension CatchUpRequest {
    /// A test state's channel lists its loaded request at `requestSequence` as its one open request.
    init?(server: URL, state: ChannelState, unreadAfter: Int?,
          minimumUnread: Int = CatchUpRequest.defaultMinimumUnread,
          minimumCharacters: Int = CatchUpRequest.defaultMinimumCharacters, scope: Scope = .unread) {
        self.init(server: server, state: state, openRequests: TestChannel.openRequests(state), unreadAfter: unreadAfter,
                  minimumUnread: minimumUnread, minimumCharacters: minimumCharacters, scope: scope)
    }
}

extension CatchUpDigest {
    init(state: ChannelState, unreadAfter: Int?) {
        self.init(state: state, openRequests: TestChannel.openRequests(state), unreadAfter: unreadAfter)
    }
}
