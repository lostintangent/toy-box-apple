import ToyBoxKit
import Foundation
import Observation

/// One landing's on-device summary. Hosts own its geometry and animate only its contents.
@MainActor @Observable
public final class TranscriptCatchUpSession {
    public struct Boundary: Sendable, Hashable {
        public let server: String
        public let channelId: String
        public let unreadAfter: Int
    }

    public struct Summary: Sendable, Hashable {
        public let catchUp: CatchUp
        public let count: Int

        /// The agent messages after this summary once there are enough to earn an Update, else nil.
        public func newerMessageCount(in messages: [ChannelMessage]) -> Int? {
            let count = messages.agentMessageCount(after: catchUp.through)
            return count >= 4 ? count : nil
        }
    }

    public enum Phase: Sendable, Equatable {
        case loading
        case ready(Summary)
        case updating(Summary)
        case collapsed
    }

    public let boundary: Boundary
    public private(set) var request: CatchUpRequest
    public private(set) var phase: Phase
    public private(set) var isFading = false
    /// Hosts run generation in a task keyed on this, outside their lazy card's lifetime, so a new
    /// generation or a dismissal cancels the run in flight.
    public private(set) var generation: UUID?

    @ObservationIgnored private let service: any ChannelIntelligenceService
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private var updatingFrom: CatchUpRequest?

    private static var dismissed: Set<Boundary> = []

    /// A missing loaded boundary never triggers history loading just to make a summary, and a cached
    /// decline shows no card.
    public static func make(server: URL, state: ChannelState, openRequests: [ChannelMessage], unreadAfter: Int?,
                            filter: TranscriptFilter,
                            boundaryIsLoaded: Bool, isOn: Bool, using service: any ChannelIntelligenceService,
                            timeout: Duration = .seconds(15)) -> TranscriptCatchUpSession? {
        guard boundaryIsLoaded, service.availability.isAvailable, isOn, filter == .all,
              let request = CatchUpRequest(server: server, state: state, openRequests: openRequests,
                                           unreadAfter: unreadAfter) else { return nil }
        let session = TranscriptCatchUpSession(request: request, service: service, timeout: timeout)
        guard !dismissed.contains(session.boundary), session.phase != .collapsed else { return nil }
        return session
    }

    private init(request: CatchUpRequest, service: any ChannelIntelligenceService, timeout: Duration) {
        boundary = Boundary(server: request.key.server, channelId: request.key.channelId,
                            unreadAfter: request.key.unreadAfter)
        self.request = request
        self.service = service
        self.timeout = timeout
        switch service.cachedCatchUp(request) {
        case .some(let catchUp?):
            phase = .ready(Summary(catchUp: catchUp, count: request.unreadFromOthers))
        case .some(nil):
            phase = .collapsed
        case nil:
            phase = .loading
            generation = UUID()
        }
    }

    public var summary: Summary? {
        switch phase {
        case .ready(let summary), .updating(let summary): summary
        case .loading, .collapsed: nil
        }
    }

    public var isGenerating: Bool {
        switch phase {
        case .loading, .updating: true
        case .ready, .collapsed: false
        }
    }

    public var title: String {
        if isGenerating { return "Summarizing \(request.unreadFromOthers) new messages" }
        return "Summary of \(summary?.count ?? request.unreadFromOthers) new messages"
    }

    public func run() async {
        guard !Task.isCancelled, let generation, isGenerating, !isFading,
              !Self.dismissed.contains(boundary) else { return }
        let request = request
        let catchUp = await service.catchUp(request, within: timeout)
        guard !Task.isCancelled, generation == self.generation, request == self.request,
              !isFading, !Self.dismissed.contains(boundary) else { return }
        if let catchUp {
            phase = .ready(Summary(catchUp: catchUp, count: request.unreadFromOthers))
        } else if case .updating(let previous) = phase {
            if let updatingFrom { self.request = updatingFrom }
            updatingFrom = nil
            phase = .ready(previous)
        } else {
            await collapse()
        }
    }

    /// Explicitly replaces coverage, never in response to arrivals alone. A cached decline keeps the
    /// current summary.
    public func update(from state: ChannelState, openRequests: [ChannelMessage], server: URL) {
        guard case .ready(let current) = phase, !isFading, !Self.dismissed.contains(boundary),
              ChannelTarget.normalizedServer(server) == boundary.server, state.channel.id == boundary.channelId,
              current.newerMessageCount(in: state.messages) != nil,
              let request = CatchUpRequest(server: server, state: state, openRequests: openRequests,
                                           unreadAfter: boundary.unreadAfter),
              request.key.through > self.request.key.through else { return }
        switch service.cachedCatchUp(request) {
        case .some(let catchUp?):
            self.request = request
            phase = .ready(Summary(catchUp: catchUp, count: request.unreadFromOthers))
        case .some(nil):
            return
        case nil:
            updatingFrom = self.request
            self.request = request
            phase = .updating(current)
            generation = UUID()
        }
    }

    public func dismiss() {
        Self.dismissed.insert(boundary)
        generation = nil
        Task { await collapse() }
    }

    private func collapse() async {
        guard phase != .collapsed, !isFading else { return }
        isFading = true
        try? await Task.sleep(for: .milliseconds(150))
        phase = .collapsed
    }
}

/// The semantic identity leading a grounded line. Native hosts choose its symbol, color and size.
public enum TranscriptCatchUpSlot: Sendable, Equatable {
    case need(isReplied: Bool)
    case avatar(String)
    case event(String?)
    case unknown

    public init(line: CatchUp.Line, messages: [ChannelMessage], isReplied: Bool?) {
        self.init(sequence: line.sources.first, messages: messages, isReplied: isReplied)
    }

    /// `sequence` is the line's first source. A line with no source, or one that isn't in `messages`, is unknown.
    public init(sequence: Int?, messages: [ChannelMessage], isReplied: Bool?) {
        if let isReplied { self = .need(isReplied: isReplied); return }
        let source = messages.first { $0.sequence == sequence }
        if let agentId = source?.sender.agentId { self = .avatar(agentId) }
        else if let event = source?.system { self = .event(event.type) }
        else { self = .unknown }
    }
}
