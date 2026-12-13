@testable import ToyBoxIntelligence
import ToyBoxKit
import Foundation
import Testing

@MainActor
@Suite("Shared catch-up session", .serialized)
struct CatchUpSessionTests {
    let server = URL(string: "https://summary-\(UUID().uuidString.lowercased()).invalid/prefix")!

    private func make(_ state: ChannelState = summarySessionState(), unreadAfter: Int? = 10,
                      filter: TranscriptFilter = .all, boundaryIsLoaded: Bool = true, isOn: Bool = true,
                      using service: any ChannelIntelligenceService = ScriptedIntelligence(),
                      timeout: Duration = .seconds(15)) -> TranscriptCatchUpSession? {
        TranscriptCatchUpSession.make(server: server, state: state, openRequests: [], unreadAfter: unreadAfter, filter: filter,
                                     boundaryIsLoaded: boundaryIsLoaded, isOn: isOn, using: service, timeout: timeout)
    }

    private func key(through: Int = 30) throws -> CatchUpRequest.Key {
        try #require(CatchUpRequest(server: server, state: summarySessionState(through: through), unreadAfter: 10)).key
    }

    @Test func eligibilityRequiresTheLoadedBoundaryAvailableModelSettingAndAllFilter() throws {
        let session = try #require(make())
        #expect(session.phase == .loading)
        #expect(session.summary == nil)
        #expect(session.generation != nil)
        #expect(session.isGenerating && !session.isFading)
        #expect(session.title == "Summarizing 20 new messages")
        #expect(make(boundaryIsLoaded: false) == nil)
        #expect(make(isOn: false) == nil)
        #expect(make(filter: .yours) == nil)
        #expect(make(using: ScriptedIntelligence(availability: .unavailable(.modelNotReady))) == nil)
    }

    @Test func cachedResultsAreReadyOnTheFirstFrameAndCachedDeclinesShowNoCard() async throws {
        let service = ScriptedIntelligence(cached: [try key(): summarySessionResult()])
        let session = try #require(make(using: service))
        #expect(session.phase == .ready(.init(catchUp: summarySessionResult(), count: 20)))
        #expect(session.title == "Summary of 20 new messages")
        #expect(session.generation == nil)
        await session.run()
        #expect(await service.count == 0)
        #expect(make(using: ScriptedIntelligence(cached: [try key(): nil])) == nil)
    }

    @Test func aCachedUpdateIsReadySynchronouslyAndACachedDeclineKeepsTheSummary() async throws {
        let service = ScriptedIntelligence(cached: [
            try key(): summarySessionResult(), try key(through: 36): summarySessionResult(through: 36),
        ])
        let session = try #require(make(using: service))
        session.update(from: summarySessionState(through: 36), openRequests: [], server: server)
        #expect(session.phase == .ready(.init(catchUp: summarySessionResult(through: 36), count: 26)))
        #expect(session.request.through == 36)
        #expect(session.generation == nil)
        await session.run()
        #expect(await service.count == 0)

        let declined = try #require(make(using: ScriptedIntelligence(cached: [
            try key(): summarySessionResult(), try key(through: 36): nil,
        ])))
        let first = declined.phase
        declined.update(from: summarySessionState(through: 36), openRequests: [], server: server)
        #expect(declined.phase == first)
        #expect(declined.request.through == 30)
        #expect(declined.generation == nil)
    }

    @Test func dismissalsAreScopedToServerChannelAndUnreadBoundary() async throws {
        let session = try #require(make(using: ScriptedIntelligence(results: [summarySessionResult()])))
        session.dismiss()
        #expect(session.generation == nil)
        #expect(make() == nil)
        #expect(make(unreadAfter: 9) != nil)
        #expect(make(summarySessionState(channel: "another")) != nil)
        let otherServer = URL(string: server.absoluteString + "/another")!
        #expect(TranscriptCatchUpSession.make(
            server: otherServer, state: summarySessionState(), openRequests: [], unreadAfter: 10, filter: .all,
            boundaryIsLoaded: true, isOn: true, using: ScriptedIntelligence()) != nil)
        await session.run()
        #expect(session.summary == nil)
    }

    @Test func aDismissedReadySummaryCannotStartAnotherUpdateBeforeItsFade() async throws {
        let session = try #require(make(using: ScriptedIntelligence(results: [summarySessionResult()])))
        await session.run()
        session.dismiss()
        session.update(from: summarySessionState(through: 36), openRequests: [], server: server)
        #expect(session.generation == nil)
        #expect(session.request.through == 30)
        #expect(make() == nil)
    }

    @Test func anInitialNonresultFadesAndCollapses() async throws {
        let session = try #require(make(using: ScriptedIntelligence(results: [nil])))
        await session.run()
        #expect(session.phase == .collapsed)
        #expect(session.isFading)
    }

    @Test func updateRequiresFourNewAgentMessagesAndPreservesItsOriginalScope() async throws {
        let session = try #require(make(using: ScriptedIntelligence(results: [summarySessionResult()])))
        await session.run()
        let first = session.phase
        let summary = try #require(session.summary)
        #expect(summary.newerMessageCount(in: summarySessionState(through: 33).messages) == nil)
        #expect(summary.newerMessageCount(in: summarySessionState(through: 34).messages) == 4)
        session.update(from: summarySessionState(through: 33), openRequests: [], server: server)
        #expect(session.phase == first)
        #expect(session.request.through == 30)
        session.update(from: summarySessionState(through: 36, channel: "another"), openRequests: [], server: server)
        session.update(from: summarySessionState(through: 36), openRequests: [], server: URL(string: server.absoluteString + "/other")!)
        #expect(session.phase == first)
        #expect(session.request.through == 30)
        session.update(from: summarySessionState(through: 34), openRequests: [], server: server)
        #expect(session.phase == .updating(try #require(session.summary)))
        #expect(session.request.through == 34)
    }

    @Test func aFailedUpdateRestoresBothSummaryAndCoverageAndCanRetry() async throws {
        let service = ScriptedIntelligence(results: [
            summarySessionResult(), nil, summarySessionResult(through: 36),
        ])
        let session = try #require(make(using: service))
        await session.run()
        let first = try #require(session.summary)
        let oldGeneration = session.generation
        session.update(from: summarySessionState(through: 36), openRequests: [], server: server)
        #expect(session.phase == .updating(first))
        #expect(session.title == "Summarizing 26 new messages")
        #expect(session.generation != oldGeneration)
        await session.run()
        #expect(session.phase == .ready(first))
        #expect(session.request.through == 30)
        #expect(session.title == "Summary of 20 new messages")
        session.update(from: summarySessionState(through: 36), openRequests: [], server: server)
        await session.run()
        #expect(session.summary?.catchUp.through == 36)
        #expect(session.summary?.count == 26)
        #expect(await service.count == 3)
    }

    @Test func dismissingAnInFlightGenerationNeverPublishesItsLateResult() async throws {
        let service = ScriptedIntelligence(holding: true)
        let session = try #require(make(using: service))
        let run = Task { await session.run() }
        await service.waitForCalls(1)
        session.dismiss()
        await service.answer(0, with: summarySessionResult())
        await run.value
        #expect(session.summary == nil)
        #expect(session.generation == nil)
    }

    @Test func aCancelledRunLeavesTheCardLoadingForTheNextRun() async throws {
        let service = ScriptedIntelligence(holding: true)
        let session = try #require(make(using: service))
        let first = Task { await session.run() }
        await service.waitForCalls(1)
        first.cancel()
        await first.value
        #expect(session.phase == .loading)
        let second = Task { await session.run() }
        await service.waitForCalls(2)
        await service.answer(0, with: summarySessionResult(through: 99))
        #expect(session.phase == .loading)
        await service.answer(1, with: summarySessionResult())
        await second.value
        #expect(session.summary?.count == 20)
        #expect(session.summary?.catchUp.through == 30)
    }

    @Test func aTimedOutSummaryCollapsesAndIgnoresALateAnswer() async throws {
        let service = ScriptedIntelligence(holding: true)
        let session = try #require(make(using: service, timeout: .zero))
        await session.run()
        #expect(session.phase == .collapsed)
        #expect(session.isFading)
        await service.answerAll(with: summarySessionResult())
        #expect(session.summary == nil)
    }

    @Test func aTimedOutUpdateKeepsItsOldResultAndCoverageDespiteALateAnswer() async throws {
        let service = ScriptedIntelligence(cached: [try key(): summarySessionResult()], holding: true)
        let session = try #require(make(using: service, timeout: .zero))
        let previous = try #require(session.summary)
        session.update(from: summarySessionState(through: 36), openRequests: [], server: server)
        await session.run()
        #expect(session.phase == .ready(previous))
        #expect(session.request.through == 30)
        await service.answerAll(with: summarySessionResult(through: 36))
        #expect(session.phase == .ready(previous))
    }

    @Test func cachedSummariesKeepServerChannelBoundaryAndSequenceDistinct() throws {
        let service = ScriptedIntelligence(cached: [try key(): summarySessionResult()])
        #expect(make(using: service)?.summary != nil)
        #expect(make(summarySessionState(channel: "another"), using: service)?.phase == .loading)
        #expect(make(unreadAfter: 9, using: service)?.phase == .loading)
        #expect(make(summarySessionState(through: 31), using: service)?.phase == .loading)
        let otherServer = URL(string: server.absoluteString + "/another")!
        let other = TranscriptCatchUpSession.make(
            server: otherServer, state: summarySessionState(), openRequests: [], unreadAfter: 10, filter: .all,
            boundaryIsLoaded: true, isOn: true, using: service)
        #expect(other?.phase == .loading)
    }

    @Test func slotsUseTheFirstGroundedSourceOrTheExplicitRequestState() {
        let agent = summarySessionState().messages[11]
        let event = ChannelMessage(id: "event", sequence: 40, timestamp: agent.timestamp, sender: .system,
                                   content: .system(.init(type: "tasks_completed")))
        let messages = [agent, event]
        #expect(TranscriptCatchUpSlot(line: .init(text: "Line", sources: [12, 40]),
                                     messages: messages, isReplied: nil) == .avatar("lead"))
        #expect(TranscriptCatchUpSlot(line: .init(text: "Line", sources: [40, 12]),
                                     messages: messages, isReplied: nil) == .event("tasks_completed"))
        #expect(TranscriptCatchUpSlot(line: .init(text: "Line", sources: [40]),
                                     messages: messages, isReplied: false) == .need(isReplied: false))
        #expect(TranscriptCatchUpSlot(line: .init(text: "Line", sources: [99]),
                                     messages: messages, isReplied: nil) == .unknown)
    }
}

private func summarySessionResult(through: Int = 30) -> CatchUp {
    CatchUp(needsYou: nil, changes: [.init(text: "Lead verified the reconnect fix.", sources: [12])], through: through)
}

private func summarySessionState(through latest: Int = 30, channel: String = "summary") -> ChannelState {
    let channel = Channel(id: channel, name: "Catch-up", model: .init(provider: "test", name: "test"),
                          latestSequence: latest, seenThrough: 10, updatedAt: "2026-10-22T12:00:00Z")
    return ChannelState(revision: 1, channel: channel, lead: ChannelAgent(id: "lead", name: "Lead"),
                        messages: (1...latest).map {
        ChannelMessage(id: "m\($0)", sequence: $0, timestamp: "2026-10-22T12:00:00Z", sender: .agent("lead"),
                       content: .text("Update \($0) moves the launch checklist forward, with the reconnect fix verified "
                                      + "and the badge holding at zero unread."))
    })
}
