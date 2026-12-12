import ToyBoxKit
import Foundation
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

@MainActor
@Suite("Waiting requests", .timeLimit(.minutes(1)))
struct ChannelWaitingRequestsTests {
    private func listed(_ id: String, request: ChannelMessage?, sequence: Int? = nil, updated: String = "08:00") -> Channel {
        Channel(id: id, name: id, model: .init(provider: "test", name: "test"),
                requestSequence: sequence ?? request?.sequence, inbox: request.map { [$0] } ?? [],
                updatedAt: "2026-10-22T\(updated):00Z")
    }

    private func asked(_ sequence: Int, in channel: String, _ text: String, at time: String,
                       replies: [String]? = nil) -> ChannelMessage {
        .init(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-22T\(time):00Z", sender: .agent(channel),
              content: .text(text), request: true, replies: replies)
    }

    @Test func requestsComeFromTheListOrAnOpenChannelNewestFirstWithoutReadingHistory() async throws {
        let list = ChannelCatalog(lead: testLeadProfile, channels: [
            listed("test", request: asked(5, in: "test", "Still there?", at: "07:00")),
            listed("a", request: asked(12, in: "a", "Ship it?", at: "11:00", replies: ["Yes", "Not yet"])),
            listed("b", request: nil, sequence: 9, updated: "10:00"),
            listed("c", request: nil),
        ])
        let transport = MockTransport { _, _ in try .json(list) }
        let catalog = ChannelCatalogStore(api: try transport.api())
        await catalog.refresh()
        // The open channel's own stream has a newer request than the list does.
        let newer = asked(7, in: "test", "Where should it sit?", at: "09:00", replies: ["Near the entrance", "By the window"])
        var state = testState(revision: 1, messages: [newer])
        state.channel.requestSequence = newer.sequence
        state.requests = [newer]
        _ = try catalog.channel(id: "test").apply(.snapshot(state))

        let open = catalog.waitingRequests(openChannelIDs: ["test"])
        // One without its message sorts by its channel's last activity.
        #expect(open.map(\.channel.id) == ["a", "b", "test"])
        #expect(open.map(\.request?.quote) == ["Ship it?", nil, "Where should it sit?"])
        #expect(open.map(\.request?.requester?.name) == ["Lead", nil, "Lead"])
        #expect(open.map { $0.request?.message.suggestedReplies } == [["Yes", "Not yet"], nil, ["Near the entrance", "By the window"]])
        #expect(open[0].requestedAt == (try? Date("2026-10-22T11:00:00Z", strategy: .iso8601)))
        #expect(catalog.waitingRequests().last?.request?.quote == "Still there?")
        #expect(transport.requests.compactMap(\.url?.path).allSatisfy { !$0.hasSuffix("/messages") })
        #expect(catalog.existingChannel(id: "a") == nil, "Reading a request never opens its channel")
    }

    @Test func anArchivedChannelsRequestIsLeftOutLikeTheServersBadge() async throws {
        var archived = listed("old", request: asked(8, in: "old", "Still need this?", at: "12:00"))
        archived.group = .archived
        let list = ChannelCatalog(lead: testLeadProfile, channels: [
            listed("a", request: asked(4, in: "a", "Ship it?", at: "09:00")), archived,
        ])
        let transport = MockTransport { _, _ in try .json(list) }
        let catalog = ChannelCatalogStore(api: try transport.api())
        await catalog.refresh()
        #expect(catalog.waitingRequests().map(\.channel.id) == ["a"])
    }

    @Test func aChannelWaitsOnItsNewestRequestWithEveryOpenOneFromItsInboxOrItsOpenStore() async throws {
        let news = ChannelMessage(id: "m5", sequence: 5, timestamp: "2026-10-22T08:05:00Z", sender: .agent("test"),
                                  content: .text("The layout shipped."))
        var channel = listed("test", request: asked(6, in: "test", "Ship it?", at: "08:06"))
        channel.inbox = [asked(4, in: "test", "Which font?", at: "08:04"), news] + channel.inbox
        let list = ChannelCatalog(lead: testLeadProfile, channels: [channel])
        let transport = MockTransport { _, _ in try .json(list) }
        let catalog = ChannelCatalogStore(api: try transport.api())
        await catalog.refresh()
        let waiting = try #require(catalog.waitingRequests().first)
        #expect(waiting.sequence == 6 && waiting.question == "Ship it?")
        #expect(waiting.requests.map(\.message.sequence) == [4, 6] && !waiting.choiceSends)

        // The open channel's stream already has a third.
        var state = testState(revision: 1, messages: [])
        state.requests = [asked(4, in: "test", "Which font?", at: "08:04"), asked(6, in: "test", "Ship it?", at: "08:06"),
                          asked(7, in: "test", "And the color?", at: "08:07")]
        state.channel.requestSequence = 7
        _ = try catalog.channel(id: "test").apply(.snapshot(state))
        let open = try #require(catalog.waitingRequests(openChannelIDs: ["test"]).first)
        #expect(open.sequence == 7 && open.requests.map(\.message.sequence) == [4, 6, 7])
        #expect(ChannelListing(catalog: catalog, openChannelIDs: ["test"]).channel(channel).inbox.map(\.sequence)
                == [4, 5, 6, 7], "The open channel's requests join the list's other news")
    }

    @Test func everyServersRequestsMergeNewestFirstEachOnItsOwnServer() async throws {
        let workList = ChannelCatalog(lead: testLeadProfile, channels: [
            listed("test", request: asked(3, in: "test", "Work's?", at: "09:00")),
            listed("a", request: asked(4, in: "a", "Older?", at: "07:00")),
        ])
        let homeList = ChannelCatalog(lead: testLeadProfile, channels: [
            listed("test", request: asked(8, in: "test", "Home's?", at: "09:00")),
            listed("b", request: asked(9, in: "b", "Newest?", at: "10:00")),
        ])
        let work = MockTransport { _, _ in try .json(workList) }
        let home = MockTransport { _, _ in try .json(homeList) }
        let catalogs = [ChannelCatalogStore(api: try work.api()), ChannelCatalogStore(api: try home.api())]
        for catalog in catalogs { await catalog.refresh() }
        let servers = catalogs.map { ChannelTarget.normalizedServer($0.api.baseURL) }
        let homeTarget = try #require(ChannelTarget(serverURL: servers[1], channelID: "test"))
        var state = testState(revision: 1, messages: [])
        state.channel.requestSequence = nil
        _ = try catalogs[1].channel(id: "test").apply(.snapshot(state))

        let merged = catalogs.waitingRequests()
        #expect(merged.map(\.sequence) == [9, 3, 8, 4], "A tie keeps Settings order")
        #expect(merged.map(\.target.serverURL) == [servers[1], servers[0], servers[1], servers[0]])
        #expect(Set(merged.map(\.id)).count == 4, "One channel ID on two servers is two requests")
        let open = catalogs.waitingRequests(open: [homeTarget])
        #expect(open.map(\.sequence) == [9, 3, 4], "Only the open channel's own server reads its stream")
    }
}
