import ToyBoxKit
import Foundation
import Observation
import Synchronization
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

@Suite(.timeLimit(.minutes(1)))
struct CatalogTests {
    private final class Announcements: Sendable {
        let names = Mutex<Set<String>>([])
    }

    /// The observed properties that announced a change while `work` ran.
    @MainActor private func announcements(in catalog: ChannelCatalogStore,
                                          during work: () async -> Void) async -> Set<String> {
        let announcements = Announcements()
        let reads: [(String, () -> Void)] = [
            ("state", { _ = catalog.state }),
            ("working", { _ = catalog.working }),
            ("phase", { _ = catalog.phase }),
            ("lastRefreshedAt", { _ = catalog.lastRefreshedAt }),
        ]
        for (name, read) in reads {
            withObservationTracking(read) { announcements.names.withLock { _ = $0.insert(name) } }
        }
        await work()
        return announcements.names.withLock { $0 }
    }

    @Test func aFailureReconnectsOnlyWithRowsLoadedAndNeverAfterARefusal() {
        func connection(_ phase: ChannelCatalogPhase, loaded: Bool) -> ChannelCatalogStore.Connection {
            .init(phase: phase, isLoaded: loaded)
        }
        let offline = URLError(.cannotConnectToHost)
        #expect(connection(.connecting, loaded: false) == .connecting)
        #expect(connection(.connected, loaded: true) == .connected)
        #expect(connection(.failed(offline), loaded: true) == .reconnecting)
        #expect(connection(.failed(ChannelAPIError.http(status: 502, message: "Bad Gateway")), loaded: true) == .reconnecting)
        #expect(connection(.failed(offline), loaded: false) == .cannotConnect)
        for status in [401, 403] {
            #expect(connection(.failed(ChannelAPIError.http(status: status, message: "Refused")), loaded: true)
                == .cannotConnect, "A refused sign-in never looks temporary")
        }
    }

    @Test func severalServersSumUpAsTheLeastHealthy() {
        func summary(_ connections: ChannelCatalogStore.Connection...) -> ChannelCatalogStore.Connection.Summary {
            .init(servers: connections.enumerated().map { ("s\($0.offset)", $0.element, nil) })
        }
        let healthy = summary(.connected, .connected)
        #expect(healthy.title == "2 servers")
        #expect(healthy.connection == .connected)
        #expect(healthy.status == "Connected to 2 servers")
        #expect(summary(.connected).title == "1 server")
        #expect(summary(.connected).status == "Connected to s0", "One server is named")
        #expect(summary(.connecting).status == "Connecting to s0")

        #expect(summary(.connected, .connecting).status == "Connecting to s1")
        #expect(summary(.connecting, .reconnecting, .connected).status == "Reconnecting to s1")
        #expect(summary(.reconnecting, .cannotConnect, .connecting).status == "Can't connect to s1")
        #expect(summary(.connected, .reconnecting, .reconnecting).status == "Reconnecting to s1",
                "The first of the least healthy wins")
    }

    @Test @MainActor func aCatalogThatChangesNothingAnnouncesOnlyItsTime() async throws {
        let served = ChannelCatalog(lead: testLeadProfile, channels: [testState().channel], working: ["test"])
        let mock = MockTransport { _, _ in try .json(served) }
        let catalog = ChannelCatalogStore(api: try mock.api())
        #expect(await announcements(in: catalog) { await catalog.refresh() }
                == ["state", "working", "phase", "lastRefreshedAt"])
        #expect(await announcements(in: catalog) { await catalog.refresh() } == ["lastRefreshedAt"])
        #expect(catalog.state == served)
        #expect(mock.requests.count == 2)
    }

    @Test @MainActor func aFailureKeepsTheRowsAndAnnouncesOnlyWhatChanged() async throws {
        let initial = ChannelCatalog(lead: testLeadProfile, channels: [testState().channel], working: ["test"])
        let recovered = ChannelCatalog(lead: testLeadProfile)
        let mock = MockTransport { _, count in
            switch count {
            case 1: try .json(initial)
            case 2, 3: Self.unavailable()
            case 4: MockResponse(status: 401, body: Data(#"{"error":"Sign in."}"#.utf8))
            default: try .json(recovered)
            }
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        await catalog.refresh()
        let refreshedAt = catalog.lastRefreshedAt
        #expect(await announcements(in: catalog) { await catalog.refresh() } == ["phase", "working"])
        #expect(await announcements(in: catalog) { await catalog.refresh() }.isEmpty)
        #expect(catalog.phase == .failed(ChannelAPIError.http(status: 503, message: "Catalog unavailable.")))
        #expect(catalog.state == initial)
        #expect(catalog.working.isEmpty, "Nobody shows as working on a catalog that's unavailable")
        #expect(catalog.lastRefreshedAt == refreshedAt)

        #expect(await announcements(in: catalog) { await catalog.refresh() } == ["phase"])
        #expect(catalog.phase == .failed(ChannelAPIError.http(status: 401, message: "Sign in.")))

        #expect(await announcements(in: catalog) { await catalog.refresh() }
                == ["state", "phase", "lastRefreshedAt"])
        #expect(catalog.phase == .connected)
        #expect(catalog.state == recovered)
    }

    @Test @MainActor func whoIsWorkingReachesEveryChannelsPresenceUntilTheCatalogFails() async throws {
        var state = testState(revision: 1)
        state.members = [.init(id: "member", name: "Member", status: .init(state: "working", text: "Reading"))]
        let channel = state.channel
        let mock = MockTransport { _, count in
            count == 2 ? Self.unavailable()
                : try .json(ChannelCatalog(lead: testLeadProfile, channels: [channel], working: ["test", "member"]))
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        let opened = catalog.channel(id: "test")
        _ = try opened.apply(.snapshot(state))
        let idle: [String: ChannelAgent.Status] = ["test": .init(state: "idle"), "member": .init(state: "idle")]
        let working: [String: ChannelAgent.Status] = [
            "test": .init(state: "working"), "member": .init(state: "working", text: "Reading"),
        ]
        #expect(opened.presence == idle)

        await catalog.refresh()
        #expect(catalog.working == ["test", "member"])
        #expect(catalog.channel(id: "test") === opened)
        #expect(opened.presence == working)
        let later = catalog.channel(id: "later")
        _ = try later.apply(.snapshot(state))
        #expect(later.presence == working, "A store opened later starts with who's working")

        await catalog.refresh()
        #expect(catalog.phase.failure != nil)
        #expect(opened.presence == idle && later.presence == idle)
        await catalog.refresh()
        #expect(opened.presence == working)
    }

    private static let served = ChannelCatalog(lead: testLeadProfile, channels: [testState().channel])

    @Test @MainActor func theStreamOpensWithTheCatalogAndAppliesEachChange() async throws {
        let mock = MockTransport(catalogOnly: true) { _, _ in try .catalogStream(Self.served) }
        let catalog = ChannelCatalogStore(api: try mock.api())
        catalog.connect()
        defer { catalog.disconnect() }
        try await eventually { catalog.state == Self.served }
        #expect(catalog.phase == .connected)
        let request = try #require(mock.requests.first)
        #expect(request.url?.path == "/api/v1/channels")
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")

        var newer = testState().channel
        newer.id = "newer"
        newer.updatedAt = "2026-10-02T00:00:00Z"
        let member = ChannelAgent(id: "member", name: "Member", channelId: "newer")
        let changes = try catalogFrame("channel.upserted", ("channel", newer), ("revision", 2))
            + catalogFrame("channel.member.upserted", ("member", member))
            + catalogFrame("working", ("working", ["newer"]))
        #expect(mock.sendPendingBody(changes) == 1)
        try await eventually { catalog.working == ["newer"] }
        #expect(catalog.channels.map(\.id) == ["newer", "test"])
        #expect(catalog.members == [member])

        #expect(mock.sendPendingBody(try catalogFrame("channel.deleted", ("channelId", "newer"))) == 1)
        try await eventually { catalog.channels.map(\.id) == ["test"] }
        #expect(catalog.members.isEmpty)
        #expect(catalog.phase == .connected)
        #expect(mock.requests.count == 1)
    }

    /// A catalog on its stream, whose channel writes answer with `answer` or a 500, held until the
    /// test finishes them.
    @MainActor private func catalogHoldingWrites(answer: MockResponse) async throws -> (ChannelCatalogStore, MockTransport) {
        let mock = MockTransport(catalogOnly: true) { request, _ in
            guard request.httpMethod != "GET" else { return try .catalogStream(Self.served) }
            var response = answer
            response.keepOpen = true
            return response
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        catalog.connect()
        try await eventually { catalog.isLoaded }
        return (catalog, mock)
    }

    /// Mark as Read clears a channel's inbox messages at once, but its open request stays until it's answered.
    @Test(arguments: [false, true])
    @MainActor func markingAChannelReadClearsItsMessagesAtOnceAndKeepsItsRequest(refused: Bool) async throws {
        func message(_ sequence: Int, request: Bool? = nil) -> ChannelMessage {
            .init(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-01T00:00:00Z", sender: .agent("test"),
                  content: .text("Update \(sequence)"), request: request)
        }
        var listed = testState().channel
        listed.latestSequence = 6
        listed.seenThrough = 2
        listed.requestSequence = 3
        listed.inbox = [message(3, request: true), message(5), message(6)]
        let served = ChannelCatalog(lead: testLeadProfile, channels: [listed])
        let mock = MockTransport(catalogOnly: true) { request, _ in
            guard request.httpMethod != "GET" else { return try .catalogStream(served) }
            var response = try refused ? MockResponse(status: 500) : MockResponse.json(["seenThrough": 6])
            response.keepOpen = true
            return response
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        catalog.connect()
        defer { catalog.disconnect() }
        try await eventually { catalog.isLoaded }

        let read = Task { await catalog.markRead("test") }
        try await eventually(observing: mock) { mock.pendingCount(for: "/api/v1/channels/test/read") == 1 }
        #expect(catalog.channels[0].inbox.map(\.sequence) == [3] && catalog.channels[0].seenThrough == 6)
        #expect(catalog.state?.channels[0].seenThrough == 2, "The list shows the read without changing what the server sent")
        mock.finishPendingResponses(path: "/api/v1/channels/test/read")
        await read.value
        #expect(catalog.channels[0].inbox.map(\.sequence) == (refused ? [3, 5, 6] : [3]),
                "A refused read shows the messages again, and an accepted one keeps them read")
        let body = try JSONDecoder().decode([String: Int].self, from: requestBody(try #require(mock.requests.last)))
        #expect(body == ["sequence": 6], "It reads through the latest message, as the transcript does")
    }

    /// Reading through one message clears it and leaves the requests around it, and a second read made
    /// before the first answers stays ahead of it until the server answers each.
    @Test(arguments: [false, true])
    @MainActor func readingThroughAMessageLeavesTheRequestsAroundItAndAQuickSecondReadStaysAhead(
        secondRefused: Bool
    ) async throws {
        func message(_ sequence: Int, request: Bool? = nil) -> ChannelMessage {
            .init(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-01T00:00:00Z", sender: .agent("test"),
                  content: .text("Update \(sequence)"), request: request)
        }
        var listed = testState().channel
        listed.latestSequence = 12
        listed.seenThrough = 9
        listed.requestSequence = 12
        listed.inbox = [message(10, request: true), message(11), message(12, request: true)]
        let served = ChannelCatalog(lead: testLeadProfile, channels: [listed])
        let path = "/api/v1/channels/test/read"
        let mock = MockTransport(catalogOnly: true) { request, _ in
            guard request.httpMethod != "GET" else { return try .catalogStream(served) }
            let sequence = try JSONDecoder().decode([String: Int].self, from: requestBody(request))["sequence"] ?? 0
            var response = try secondRefused && sequence == 12
                ? MockResponse(status: 500) : MockResponse.json(["seenThrough": sequence])
            response.keepOpen = true
            return response
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        catalog.connect()
        defer { catalog.disconnect() }
        try await eventually { catalog.isLoaded }

        let first = Task { await catalog.markRead("test", through: 11) }
        try await eventually(observing: mock) { mock.pendingCount(for: path) == 1 }
        #expect(catalog.channels[0].inbox.map(\.sequence) == [10, 12] && catalog.channels[0].seenThrough == 11,
                "Reading 11 leaves both requests and doesn't read 12")
        let second = Task { await catalog.markRead("test", through: 12) }
        try await eventually(observing: mock) { mock.pendingCount(for: path) == 2 }
        await catalog.markRead("test", through: 10)
        #expect(mock.pendingCount(for: path) == 2, "A read at or below what shows sends nothing")

        mock.finishPendingResponses(path: path, limit: 1)
        await first.value
        #expect(catalog.channels[0].seenThrough == 12, "The first answer doesn't take the second read back")
        mock.finishPendingResponses(path: path)
        await second.value
        #expect(catalog.channels[0].seenThrough == (secondRefused ? 11 : 12),
                "A refused second read falls back to the first, which the server has")
        #expect(catalog.channels[0].inbox.map(\.sequence) == [10, 12])
    }

    /// The answer here is the first the list hears of a request, which then shows with the edit.
    @Test(arguments: [false, true])
    @MainActor func anEditShowsAtOnceKeepsThroughTheStreamAndSettlesToTheServersAnswer(refused: Bool) async throws {
        var answer = testState().channel
        answer.name = "Renamed"
        answer.purpose = "Streamed"
        answer.group = .pinned
        answer.revision = 2
        answer.latestSequence = 9
        answer.requestSequence = 9
        let response = try refused ? MockResponse(status: 500) : MockResponse.json(answer)
        let (catalog, mock) = try await catalogHoldingWrites(answer: response)
        defer { catalog.disconnect() }
        let store = catalog.channel(id: "test")
        _ = try store.apply(.snapshot(testState()))
        let edit = Task { await catalog.edit(.init(name: "Renamed", group: .set(.pinned)), for: "test") }
        try await eventually(observing: mock) { mock.pendingCount(for: "/api/v1/channels/test") == 1 }
        #expect(store.details?.name == "Renamed" && catalog.channels.first?.group == .pinned)
        var streamed = testState().channel
        streamed.purpose = "Streamed"
        streamed.revision = 1
        #expect(mock.sendPendingBody(try catalogFrame("channel.upserted", ("channel", streamed)), path: "/api/v1/channels") == 1)
        try await eventually { catalog.channels.first?.purpose == "Streamed" }
        #expect(catalog.channels.first?.name == "Renamed" && catalog.channels.first?.group == .pinned)
        mock.finishPendingResponses(path: "/api/v1/channels/test")
        await edit.value
        #expect(catalog.channels.first == (refused ? streamed : answer))
        #expect(store.details?.name == catalog.channels.first?.name)
        let patch = try #require(mock.requests.first { $0.httpMethod == "PATCH" })
        #expect(try JSONDecoder().decode(JSONValue.self, from: requestBody(patch))
                == .object(["name": .string("Renamed"), "group": .string("pinned")]))
    }

    /// A row from a later revision already carries the edit, so a slow answer changes nothing, whether
    /// that row moved the model at the same sequence or brought a request.
    @Test(arguments: [false, true])
    @MainActor func anOlderAnswerKeepsTheListsLaterRow(bringsRequest: Bool) async throws {
        var answer = testState().channel
        answer.group = .pinned
        let (catalog, mock) = try await catalogHoldingWrites(answer: .json(answer))
        defer { catalog.disconnect() }
        let edit = Task { await catalog.edit(.init(group: .set(.pinned)), for: "test") }
        try await eventually(observing: mock) { mock.pendingCount(for: "/api/v1/channels/test") == 1 }
        var later = answer
        later.revision = 1
        if bringsRequest {
            later.latestSequence = 9
            later.requestSequence = 9
        } else {
            later.model = .init(provider: "test", name: "newer")
        }
        #expect(mock.sendPendingBody(try catalogFrame("channel.upserted", ("channel", later)), path: "/api/v1/channels") == 1)
        try await eventually { catalog.state?.channels.first?.revision == 1 }
        mock.finishPendingResponses(path: "/api/v1/channels/test")
        await edit.value
        #expect(catalog.channels.first == later)
    }

    @Test(arguments: [false, true])
    @MainActor func aDeleteRemovesTheChannelAtOnceAndSettlesToTheServersAnswer(refused: Bool) async throws {
        let (catalog, mock) = try await catalogHoldingWrites(answer: MockResponse(status: refused ? 500 : 204))
        defer { catalog.disconnect() }
        let delete = Task { await catalog.delete("test") }
        try await eventually(observing: mock) { mock.pendingCount(for: "/api/v1/channels/test") == 1 }
        #expect(catalog.channels.isEmpty)
        mock.finishPendingResponses(path: "/api/v1/channels/test")
        await delete.value
        #expect(catalog.channels.map(\.id) == (refused ? ["test"] : []))
        #expect(mock.requests.filter { $0.httpMethod == "DELETE" }.count == 1)
    }

    @Test @MainActor func keepalivesMoveTheRefreshTimeOnlyOnceTheCatalogHasArrivedAndAtMostEachInterval() async throws {
        let mock = MockTransport(catalogOnly: true) { _, count in
            switch count {
            case 1: .catalogStream()
            case 2: .catalogStream(body: Data("retry: 1000\n\n".utf8) + catalogKeepalive, keepOpen: false)
            default: try .catalogStream(Self.served)
            }
        }
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let catalog = ChannelCatalogStore(api: try mock.api(), reconnectPolicy: .init(initialDelay: 60, grace: 0),
                                          now: { clock })
        catalog.connect()
        defer { catalog.disconnect() }
        try await eventually(observing: mock) { mock.pendingResponseCount == 1 }
        await catalog.refresh()
        #expect(catalog.lastRefreshedAt == nil, "A keepalive before the catalog says nothing about it")
        #expect(catalog.phase == .failed(ChannelAPIError.streamEnded))

        await catalog.refresh()
        #expect(catalog.state == Self.served)
        let refreshedAt = catalog.lastRefreshedAt
        try await eventually(observing: mock) { mock.pendingResponseCount == 1 }
        clock += ChannelCatalogStore.keepaliveRefreshInterval
        let announced = await announcements(in: catalog) {
            #expect(mock.sendPendingBody(catalogKeepalive) == 1)
            try? await eventually { catalog.lastRefreshedAt != refreshedAt }
        }
        #expect(announced == ["lastRefreshedAt"])

        // The event that can't be read fails the stream after the keepalive, so the failure shows the
        // keepalive was read.
        let keptAt = catalog.lastRefreshedAt
        clock += ChannelCatalogStore.keepaliveRefreshInterval - 1
        #expect(mock.sendPendingBody(catalogKeepalive + Data("data: not json\n\n".utf8)) == 1)
        try await eventually { catalog.phase.failure != nil }
        #expect(catalog.lastRefreshedAt == keptAt, "A keepalive within the interval changes nothing")
        #expect(mock.requests.count == 3)
    }

    @Test @MainActor func aStreamThatDropsReconnectsWithoutReportingIt() async throws {
        let mock = MockTransport(catalogOnly: true) { _, _ in try .catalogStream(Self.served) }
        let catalog = ChannelCatalogStore(api: try mock.api(), reconnectPolicy: .init(initialDelay: 0.01, grace: 60))
        catalog.connect()
        defer { catalog.disconnect() }
        try await eventually(observing: mock) { catalog.phase == .connected && mock.pendingResponseCount == 1 }
        let refreshedAt = catalog.lastRefreshedAt
        let announced = await announcements(in: catalog) {
            #expect(mock.finishPendingResponses() == 1)
            try? await eventually(observing: mock) {
                mock.requests.count == 2 && catalog.lastRefreshedAt != refreshedAt
            }
        }
        #expect(announced == ["lastRefreshedAt"], "Only the fresh catalog's time changed")
        #expect(catalog.phase == .connected)
    }

    /// The tests move time themselves, so however long a held response takes to release never counts.
    @Test(arguments: [false, true])
    @MainActor func aStreamThatStaysDownReportsOnceTheGraceHasPassed(everDelivered: Bool) async throws {
        let mock = MockTransport(catalogOnly: true) { _, count in
            count == 1 && everDelivered ? try .catalogStream(Self.served) : .catalogStream()
        }
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let catalog = ChannelCatalogStore(api: try mock.api(), reconnectPolicy: .init(initialDelay: 0.01, grace: 3),
                                          now: { clock })
        catalog.connect()
        defer { catalog.disconnect() }
        if everDelivered {
            try await eventually(observing: mock) { catalog.isLoaded && mock.pendingResponseCount == 1 }
            #expect(mock.finishPendingResponses() == 1)
        }
        try await eventually(observing: mock) {
            mock.requests.count == (everDelivered ? 2 : 1) && mock.pendingResponseCount == 1
        }
        clock += 4
        #expect(mock.finishPendingResponses() == 1)
        try await eventually { catalog.phase.failure != nil }
        #expect(catalog.phase == .failed(ChannelAPIError.streamEnded))
        #expect(catalog.state == (everDelivered ? Self.served : nil))
    }

    @Test @MainActor func aCatalogBetweenFailuresStartsTheGraceOver() async throws {
        let mock = MockTransport(catalogOnly: true) { _, count in count <= 2 ? try .catalogStream(Self.served) : .catalogStream() }
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let catalog = ChannelCatalogStore(api: try mock.api(), reconnectPolicy: .init(initialDelay: 0.01, grace: 3),
                                          now: { clock })
        catalog.connect()
        defer { catalog.disconnect() }
        try await eventually(observing: mock) { catalog.isLoaded && mock.pendingResponseCount == 1 }
        #expect(mock.finishPendingResponses() == 1)
        let refreshedAt = catalog.lastRefreshedAt
        try await eventually(observing: mock) {
            mock.requests.count == 2 && mock.pendingResponseCount == 1 && catalog.lastRefreshedAt != refreshedAt
        }
        clock += 4
        #expect(mock.finishPendingResponses() == 1)
        try await eventually(observing: mock) { mock.requests.count == 3 && mock.pendingResponseCount == 1 }
        clock += 2
        #expect(mock.finishPendingResponses() == 1)
        try await eventually(observing: mock) { mock.requests.count == 4 }
        #expect(catalog.phase == .connected, "Only the time since the last catalog counts")
    }

    @Test @MainActor func timeAwayDoesNotCountTowardTheGrace() async throws {
        let mock = MockTransport { _, _ in .catalogStream() }
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let catalog = ChannelCatalogStore(api: try mock.api(), reconnectPolicy: .init(initialDelay: 0.01, grace: 3),
                                          now: { clock })
        catalog.connect()
        defer { catalog.disconnect() }
        try await eventually(observing: mock) { mock.pendingResponseCount == 1 }
        #expect(mock.finishPendingResponses() == 1)
        try await eventually(observing: mock) { mock.requests.count == 2 && mock.pendingResponseCount == 1 }
        // Away, as when the phone is in the background.
        catalog.disconnect()
        try await eventually(observing: mock) { mock.pendingResponseCount == 0 }
        clock += 4

        catalog.connect()
        try await eventually(observing: mock) { mock.requests.count == 3 && mock.pendingResponseCount == 1 }
        #expect(mock.finishPendingResponses() == 1)
        try await eventually(observing: mock) { mock.requests.count == 4 && mock.pendingResponseCount == 1 }
        #expect(catalog.phase.failure == nil, "This failure starts a new quiet period")

        clock += 4
        #expect(mock.finishPendingResponses() == 1)
        try await eventually { catalog.phase.failure != nil }
    }

    @Test(arguments: [false, true])
    @MainActor func aRequestedRefreshReportsItsFailureAtOnce(streaming: Bool) async throws {
        let mock = MockTransport(catalogOnly: true) { _, count in
            streaming && count == 1 ? try .catalogStream(Self.served) : Self.unavailable()
        }
        let catalog = ChannelCatalogStore(api: try mock.api(), reconnectPolicy: .init(initialDelay: 60, grace: 60))
        defer { catalog.disconnect() }
        if streaming {
            catalog.connect()
            try await eventually { catalog.phase == .connected }
        }
        await catalog.refresh()
        // A stream's failure carries only its status.
        let message = streaming ? nil : "Catalog unavailable."
        #expect(catalog.phase == .failed(ChannelAPIError.http(status: 503, message: message)))
        #expect(catalog.state == (streaming ? Self.served : nil))
        #expect(mock.requests.count == (streaming ? 2 : 1))
        #expect(!catalog.isFetching)
    }

    @Test @MainActor func aRefreshReopensTheStreamAndReturnsWithItsCatalog() async throws {
        var renamed = Self.served
        renamed.channels[0].name = "Renamed"
        let mock = MockTransport(catalogOnly: true) { _, count in count == 1 ? try .catalogStream(Self.served) : .catalogStream() }
        let catalog = ChannelCatalogStore(api: try mock.api(), reconnectPolicy: .init(initialDelay: 60, grace: 60))
        catalog.connect()
        defer { catalog.disconnect() }
        try await eventually(observing: mock) { catalog.state == Self.served && mock.pendingResponseCount == 1 }

        let first = Task { await catalog.refresh() }
        // URLSession stops the earlier stream and starts the new one in either order, so the one held
        // response is the new stream only once the earlier one's stop is recorded too.
        try await eventually(observing: mock) {
            catalog.isRequested && mock.requests.count == 2 && mock.stops == 1 && mock.pendingResponseCount == 1
        }
        // A refresh joins in one main-actor turn, so once this one starts it has joined.
        let joining = AsyncStream<Void>.makeStream()
        let second = Task {
            joining.continuation.yield()
            await catalog.refresh()
        }
        var started = joining.stream.makeAsyncIterator()
        _ = await started.next()
        #expect(mock.sendPendingBody(try catalogFrame("snapshot", ("catalog", renamed))) == 1)
        await first.value
        await second.value
        #expect(catalog.state == renamed)
        #expect(mock.requests.count == 2, "The second refresh joined the first")
    }

    @Test @MainActor func comingBackToTheAppEndsTheStreamsBackoffButLeavesALiveStream() async throws {
        let mock = MockTransport(catalogOnly: true) { _, count in
            switch count {
            case 1: Self.unavailable()
            case 2: try .catalogStream(Self.served)
            // A stream that replaced the live one never delivers, so the keepalive below couldn't land.
            default: .catalogStream()
            }
        }
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let catalog = ChannelCatalogStore(api: try mock.api(),
                                          reconnectPolicy: .init(initialDelay: 600, maximumDelay: 600, grace: 0),
                                          now: { clock })
        catalog.connect()
        defer { catalog.disconnect() }
        try await eventually { catalog.phase.failure != nil }
        catalog.setActive(false)
        catalog.setActive(true)
        try await eventually(observing: mock) { catalog.phase == .connected && mock.pendingResponseCount == 1 }

        catalog.setActive(false)
        catalog.setActive(true)
        let refreshedAt = catalog.lastRefreshedAt
        clock += ChannelCatalogStore.keepaliveRefreshInterval
        #expect(mock.sendPendingBody(catalogKeepalive) == 1)
        try await eventually { catalog.lastRefreshedAt != refreshedAt }
        #expect(mock.requests.count == 2)
    }

    @Test @MainActor func stoppingClosesTheStreamAndReturnsAWaitingRefresh() async throws {
        let mock = MockTransport { _, _ in .catalogStream() }
        let catalog = ChannelCatalogStore(api: try mock.api())
        catalog.connect()
        try await eventually(observing: mock) { mock.pendingResponseCount == 1 }
        let refresh = Task { await catalog.refresh() }
        try await eventually(observing: mock) {
            catalog.isRequested && mock.requests.count == 2 && mock.pendingResponseCount == 1
        }
        catalog.disconnect()
        await refresh.value
        #expect(!catalog.isStreaming)
        #expect(!catalog.isFetching)
        try await eventually(observing: mock) { mock.pendingResponseCount == 0 }
        #expect(catalog.phase == .connecting)
        #expect(catalog.lastRefreshedAt == nil)
    }

    @Test(arguments: [true, false])
    @MainActor func cancellingRefreshPreservesCachedStateAndPreviousFailure(hadFailure: Bool) async throws {
        let initial = ChannelCatalog(lead: testLeadProfile, channels: [testState().channel], working: ["test"])
        let expectedFailure = ChannelAPIError.http(status: 401, message: "Sign in.")
        let mock = MockTransport { _, count in
            if count == 1 { return try .json(initial) }
            if hadFailure && count == 2 {
                return MockResponse(status: 401, body: Data(#"{"error":"Sign in."}"#.utf8))
            }
            var pending = try MockResponse.json(ChannelCatalog(lead: testLeadProfile))
            pending.keepOpen = true
            return pending
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        await catalog.refresh()
        if hadFailure { await catalog.refresh() }
        let refreshedAt = catalog.lastRefreshedAt
        let refresh = Task { await catalog.refresh() }
        try await eventually(observing: mock) { mock.pendingResponseCount == 1 }
        refresh.cancel()
        await refresh.value
        #expect(!catalog.isFetching)
        #expect(catalog.state == initial)
        #expect(catalog.working == (hadFailure ? [] : ["test"]))
        #expect(catalog.lastRefreshedAt == refreshedAt)
        #expect(catalog.phase == (hadFailure ? .failed(expectedFailure) : .connected))
    }

    private static func unavailable() -> MockResponse {
        MockResponse(status: 503, body: Data(#"{"error":"Catalog unavailable."}"#.utf8))
    }

    @Test @MainActor func transportCancellationDoesNotBecomeACatalogFailure() async throws {
        let mock = MockTransport { _, _ in throw URLError(.cancelled) }
        let catalog = ChannelCatalogStore(api: try mock.api())
        await catalog.refresh()
        #expect(!catalog.isFetching)
        #expect(catalog.state == nil)
        #expect(catalog.lastRefreshedAt == nil)
        #expect(catalog.phase == .connecting)
        #expect(mock.requests.count == 1)
    }

    @Test @MainActor func malformedLeadPreservesCachedProfileAndSurfacesTheError() async throws {
        let profile = ChannelLeadProfile(name: "Guide", role: "A served role.",
                                         avatar: .init(mark: "M4 12H20", color: "#1e3a8a", ink: "#facc15"))
        let mock = MockTransport { _, count in
            if count == 1 { return try .json(ChannelCatalog(lead: profile)) }
            return MockResponse(body: Data(#"{"channels":[],"members":[],"working":[],"lead":{}}"#.utf8))
        }
        let store = ChannelCatalogStore(api: try mock.api())
        await store.refresh()
        let refreshedAt = store.lastRefreshedAt
        await store.refresh()
        #expect(store.state?.lead == profile)
        #expect(store.lastRefreshedAt == refreshedAt)
        #expect(store.phase.failure is DecodingError)
        #expect(mock.requests.count == 2)
    }

    @Test(arguments: [true, false])
    func memberModelsUseTheScopedRouteWithOrWithoutChoices(hasChoices: Bool) async throws {
        let choices = hasChoices ? #"{"id":"auto","name":"Auto","provider":"copilot"}"# : ""
        let body = Data("""
        {"provider":"copilot","models":[\(choices)],"defaultModel":null}
        """.utf8)
        let mock = MockTransport { _, _ in
            MockResponse(body: body)
        }
        let api = try mock.api()
        let models = try await api.memberModels(channelId: "test", agentId: "member")
        #expect(mock.requests.first?.url?.path == "/api/v1/channels/test/members/member/models")
        #expect(models.provider == "copilot")
        #expect(models.defaultModel == nil)
        #expect(models.models.map(\.configuration) == (hasChoices ? [.init(provider: "copilot", name: "auto")] : []))
    }

    @Test func globalModelsKeepTheProvidersWireContractAndEndpoint() async throws {
        let mock = MockTransport { _, _ in
            MockResponse(body: Data(#"""
            {"models":[{"id":"gpt-6.1-sol","name":"GPT-6.1 Sol","provider":"copilot",
              "providerName":"GitHub Copilot","supportedReasoningEfforts":["high","xhigh"],
              "supportedContextTiers":[{"name":"default","tokenWindow":128000}]}],
             "defaultModel":{"provider":"copilot","name":"gpt-6.1-sol","reasoningEffort":"xhigh","contextTier":"default"}}
            """#.utf8))
        }
        let models = try await mock.api().models()
        #expect(mock.requests.count == 1)
        #expect(mock.requests.first?.httpMethod == "GET")
        #expect(mock.requests.first?.url?.path == "/api/v1/models")
        #expect(models.provider == nil)
        #expect(models.defaultModel?.provider == "copilot")
        #expect(models.defaultModel?.options["reasoningEffort"] == .string("xhigh"))
        #expect(models.defaultModel?.options["contextTier"] == .string("default"))
    }

    @Test func theSavedServerListBecomesItsFirstAddressOnce() throws {
        let suite = "tbm-servers-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ChannelServers.saved(in: defaults) == nil)

        let list = #"[{"url":"https://work.test","name":"Work","id":"work"},{"url":"https://[::1]:8443"}]"#
        defaults.set(Data(list.utf8), forKey: "servers")
        #expect(ChannelServers.saved(in: defaults) == "https://work.test")
        #expect(defaults.object(forKey: "servers") == nil)
        defaults.set("https://elsewhere.test", forKey: "serverURL")
        #expect(ChannelServers.saved(in: defaults) == "https://elsewhere.test", "The list moves only the first time.")
    }

    @Test func aServerGoesByItsHostAndAnyPortUntilItAnswers() {
        #expect(ChannelCatalogStore.name(of: "http://127.0.0.1:3210") == "127.0.0.1:3210")
        #expect(ChannelCatalogStore.name(of: "https://[::1]:8443") == "[::1]:8443")
        #expect(ChannelCatalogStore.name(of: "https://studio.test:443/prefix") == "studio.test")
    }

    @Test @MainActor func choicesOfferThreeRecentsAcrossServersThenEachServersOthers() async throws {
        let channels = ["alpha", "beta", "gamma"].map { id in
            Channel(id: id, name: id.capitalized, model: .init(provider: "test", name: "test"), updatedAt: "2026-10-24T00:00:00Z")
        }
        let work = MockTransport { _, _ in try .json(ChannelCatalog(lead: testLeadProfile, channels: [channels[1], channels[0]])) }
        let home = MockTransport { _, _ in try .json(ChannelCatalog(lead: testLeadProfile, channels: [channels[2], channels[0]])) }
        let catalogs = [ChannelCatalogStore(api: try work.api()), ChannelCatalogStore(api: try home.api())]
        for catalog in catalogs { await catalog.refresh() }
        func target(_ id: String, _ server: Int) -> ChannelTarget? { catalogs[server].target(id) }
        let removed = try #require(ChannelTarget(serverURL: "https://removed.test", channelID: "alpha"))
        let recents = try [#require(target("alpha", 1)), removed, #require(target("beta", 0)), #require(target("gamma", 1))]

        let all = catalogs.choices(matching: "", recents: recents)
        #expect(all.recent.map(\.target) == [target("alpha", 1), target("beta", 0)],
                "A channel on a server you removed still counts toward the three")
        #expect(all.recent.map { $0.catalog === catalogs[1] } == [true, false])
        #expect(all.others.map { $0.map(\.target) } == [[target("alpha", 0)], [target("gamma", 1)]],
                "The same channel ID on another server is its own channel")
        let alpha = catalogs.choices(matching: "ALPHA", recents: recents)
        #expect(alpha.recent.map(\.target) == [target("alpha", 1)])
        #expect(alpha.others.map { $0.map(\.target) } == [[target("alpha", 0)], []])
    }
}
