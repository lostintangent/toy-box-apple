import ToyBoxKit
import Foundation
import Observation
import Synchronization
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

@MainActor
struct ChannelListingTests {
    @Test func visibleChannelsUseLiveSlicesAndEveryChannelUsesTheCatalogsWorking() async throws {
        var listed = testState().channel
        listed.requestSequence = 12
        listed.inbox = [.init(id: "m12", sequence: 12, timestamp: "2026-10-01T00:00:00Z", sender: .agent("test"),
                              content: .text("Ship it?"), request: true)]
        let served = ChannelCatalog(lead: testLeadProfile, channels: [listed], working: ["test"])
        let mock = MockTransport { _, count in
            count == 2 ? MockResponse(status: 503) : try .json(served)
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        await catalog.refresh()
        let store = catalog.channel(id: listed.id)
        var live = testState(revision: 1)
        live.channel.updatedAt = "2026-10-02T00:00:00Z"
        live.channel.directory = "/live"
        live.channel.preview = .init(kind: "url", url: "/live-preview")
        live.lead.name = "Live lead"
        _ = try store.apply(.snapshot(live))

        let open = ChannelListing(catalog: catalog, openChannelIDs: ["test"])
        let closed = ChannelListing(catalog: catalog, openChannelIDs: [])
        #expect(open.channel(listed).updatedAt == listed.updatedAt)
        #expect(open.channel(listed).directory == "/live" && open.channel(listed).preview?.url == "/live-preview")
        #expect(closed.channel(listed) == listed)
        #expect(open.attention(listed) == .waiting && closed.attention(listed) == .waiting,
                "The list's requests hold for an open channel too")
        #expect(open.agents(listed).map(\.name) == ["Live lead"])
        #expect(closed.agents(listed).map(\.name) == ["Lead"])
        #expect(open.working(listed, agents: open.agents(listed)).map(\.name) == ["Live lead"])
        #expect(closed.working(listed, agents: closed.agents(listed)).map(\.name) == ["Lead"])
        #expect(store.presence["test"]?.state == "working")

        store.disconnect()
        #expect(open.working(listed, agents: open.agents(listed)).count == 1,
                "A quiet disconnect keeps who's working until the channel becomes unavailable")

        await catalog.refresh()
        #expect(catalog.phase.message != nil)
        #expect(closed.working(listed, agents: closed.agents(listed)).isEmpty)
        #expect(open.working(listed, agents: open.agents(listed)).isEmpty)
        #expect(store.presence["test"]?.state == "idle", "The transcript agrees with the sidebar")

        await catalog.refresh()
        #expect(open.working(listed, agents: open.agents(listed)).count == 1)
        _ = try store.apply(.deleted(channelId: "test"))
        #expect(store.phase.isUnavailable)
        #expect(open.working(listed, agents: open.agents(listed)).isEmpty)
        #expect(closed.working(listed, agents: closed.agents(listed)).count == 1)

        let absent = ChannelListing(catalog: nil, openChannelIDs: ["test"])
        #expect(absent.channel(listed) == listed)
        #expect(absent.agents(listed).isEmpty)
        #expect(absent.working(listed, agents: []).isEmpty)
        #expect(absent.attention(listed) == .waiting)
    }

    @Test func whoIsWorkingDoesNotInvalidateTheChannelProjection() async throws {
        let state = testState(revision: 1)
        let mock = MockTransport { _, count in
            try .json(ChannelCatalog(lead: testLeadProfile, channels: [state.channel], working: count == 1 ? [] : ["test"]))
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        await catalog.refresh()
        let store = catalog.channel(id: "test")
        _ = try store.apply(.snapshot(state))
        let projection = ChannelListing(catalog: catalog, openChannelIDs: ["test"])
        let changed = Mutex(false)
        withObservationTracking {
            _ = projection.channel(state.channel)
        } onChange: {
            changed.withLock { $0 = true }
        }
        await catalog.refresh()
        #expect(store.presence["test"]?.state == "working")
        #expect(!changed.withLock { $0 })
    }

    @Test func aCollapsedServerMarksAWaitingChannelOverAnUnreadOneAndNothingArchived() async throws {
        func channel(_ id: String, unread: Int? = nil, completed: Int? = nil, asks: Int? = nil,
                     archived: Bool = false) -> Channel {
            let inbox = [unread, asks].compactMap(\.self).map { sequence in
                ChannelMessage(id: "\(id)-\(sequence)", sequence: sequence, timestamp: "2026-10-22T08:00:00Z",
                               sender: .agent(id), content: .text("Ready?"), request: sequence == asks ? true : nil)
            }
            return Channel(id: id, name: id, model: .init(provider: "test", name: "test"), latestSequence: 9,
                           completedSequence: completed, requestSequence: asks, inbox: inbox,
                           group: archived ? .archived : nil, updatedAt: "2026-10-22T08:00:00Z")
        }
        func collapsed(_ channels: Channel...) async throws -> Channel.Attention? {
            let served = ChannelCatalog(lead: testLeadProfile, channels: channels)
            let mock = MockTransport { _, _ in try .json(served) }
            let catalog = ChannelCatalogStore(api: try mock.api())
            await catalog.refresh()
            return ChannelListing(catalog: catalog, openChannelIDs: []).collapsedAttention
        }

        #expect(try await collapsed(channel("quiet")) == nil)
        #expect(try await collapsed(channel("quiet"), channel("old", unread: 3, asks: 4, archived: true)) == nil)
        #expect(try await collapsed(channel("quiet"), channel("answered", unread: 3)) == .unread)
        #expect(try await collapsed(channel("done", completed: 3)) == nil,
                "A finished task with no message keeps to its row's check")
        #expect(try await collapsed(channel("answered", unread: 3), channel("asks", asks: 4)) == .waiting)
    }

    @Test func aReplyInTheOutboxTakesItsRequestOutOfTheRowAndItsCollapsedServer() async throws {
        let server = try await CardServer.start(waiting: [("a", 12)]) { post, _ in
            try CardServer.accepted(post, keepOpen: true)
        }
        defer { server.end() }
        let listing = ChannelListing(catalog: server.catalog, openChannelIDs: [])
        let a = try #require(server.catalog.channels.first)
        #expect(listing.attention(a) == .waiting && listing.collapsedAttention == .waiting)

        await server.outbox.send("Near the entrance", to: "a", on: server.catalog.api.baseURL, answering: 12)
        #expect(listing.channel(a).inbox.isEmpty, "The row, its card and VoiceOver read the inbox without it")
        #expect(listing.attention(a) == nil && listing.collapsedAttention == nil,
                "Neither waits on a reply that's already going")
    }

    @Test func aBarSlidingAwayNeverGrowsAnOpenCardsRoomButTheKeyboardAndANewWidthChangeIt() {
        let showing = CGRect(x: 0, y: 82, width: 402, height: 562)
        let slidAway = CGRect(x: 0, y: 24, width: 402, height: 620)
        let viewport = ChannelListViewport().applying(showing).applying(slidAway)
        #expect(viewport.frame == showing, "The list's top bar sliding away as it scrolls leaves the room as it was")
        #expect(viewport.applying(showing).frame == showing, "and so does it sliding back")

        let keyboard = viewport.applying(CGRect(x: 0, y: 24, width: 402, height: 350))
        #expect(keyboard.frame == CGRect(x: 0, y: 82, width: 402, height: 292), "The room's bottom follows the keyboard up")
        #expect(keyboard.applying(slidAway).frame == showing, "and back down")

        let unfolded = CGRect(x: 0, y: 50, width: 860, height: 700)
        #expect(viewport.applying(unfolded).frame == unfolded, "A new width measures the room afresh")
    }
}
