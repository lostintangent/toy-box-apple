import Foundation
import Synchronization
import Testing
import ToyBoxKit
@testable import ToyBoxClient
import ToyBoxTesting

@MainActor
@Suite("Inbox", .timeLimit(.minutes(1)))
struct InboxTests {
    private func listed(_ id: String, inbox: [ChannelMessage] = [], group: Channel.Group? = nil) -> Channel {
        Channel(id: id, name: id, model: .init(provider: "test", name: "test"),
                requestSequence: inbox.last { $0.request == true }?.sequence, inbox: inbox, group: group,
                updatedAt: "2026-10-22T08:00:00Z")
    }

    private func message(_ sequence: Int, at time: String, request: Bool = false) -> ChannelMessage {
        .init(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-22T\(time):00Z", sender: .agent("lead"),
              content: .text("Message \(sequence)"), request: request ? true : nil)
    }

    /// A server's channel list, which a test changes before the catalog reads it again.
    private final class List: Sendable {
        let channels: Mutex<[Channel]>
        init(_ channels: [Channel]) { self.channels = Mutex(channels) }
    }

    private func server(_ channels: [Channel]) async throws -> (ChannelCatalogStore, List) {
        let list = List(channels)
        let transport = MockTransport(catalogOnly: true) { _, _ in
            try .json(ChannelCatalog(lead: testLeadProfile, channels: list.channels.withLock { $0 }))
        }
        let catalog = ChannelCatalogStore(api: try transport.api())
        await catalog.refresh()
        return (catalog, list)
    }

    @Test func requestsComeFirstThenTheNewestAcrossServersLeavingOutQuietAndArchivedChannels() async throws {
        let (work, _) = try await server([
            listed("told", inbox: [message(4, at: "10:00")]),
            listed("asked", inbox: [message(6, at: "09:00", request: true)]),
            listed("quiet"),
            listed("shelved", inbox: [message(9, at: "12:00", request: true)], group: .archived),
        ])
        let (home, _) = try await server([
            listed("newest", inbox: [message(3, at: "08:00", request: true), message(5, at: "11:00")]),
            listed("older", inbox: [message(2, at: "07:00")]),
        ])

        let groups = try #require(Inbox().groups(in: [work, home], readingPeers: false))

        // A request sorts by when it asked, so "newest" ranks by its 08:00 request, not its 11:00 message.
        #expect(groups.map(\.channel.id) == ["asked", "newest", "told", "older"])
        #expect(groups.map(\.isWaiting) == [true, true, false, false])
        #expect(groups.map { $0.catalog === work } == [true, false, true, false])
    }

    @Test func theOrderHoldsStillWhileThePageShowsAndRefreshesOnTheNextVisit() async throws {
        let (catalog, list) = try await server([
            listed("asked", inbox: [message(6, at: "09:00", request: true)]),
            listed("told", inbox: [message(4, at: "10:00")]),
            listed("later"),
        ])
        let inbox = Inbox()
        #expect(inbox.groups(in: [catalog], readingPeers: false)?.map(\.channel.id) == ["asked", "told"])

        // The request is answered, and a newer request arrives elsewhere.
        list.channels.withLock { $0 = [listed("asked"), listed("told", inbox: [message(4, at: "10:00")]),
                              listed("later", inbox: [message(8, at: "11:00", request: true)])] }
        await catalog.refresh()
        let held = try #require(inbox.groups(in: [catalog], readingPeers: false))
        #expect(held.map(\.channel.id) == ["asked", "told", "later"])
        #expect(held.map(\.isCaughtUp) == [true, false, false])

        // A channel archived or deleted while the page shows leaves it.
        list.channels.withLock { $0.removeAll { $0.id == "told" } }
        await catalog.refresh()
        #expect(inbox.groups(in: [catalog], readingPeers: false)?.map(\.channel.id) == ["asked", "later"])

        #expect(Inbox().groups(in: [catalog], readingPeers: false)?.map(\.channel.id) == ["later"])
    }

    @Test func thePageWaitsForEveryServerAndItsPeersThenHoldsWhenOneJoinsLate() async throws {
        let (catalog, _) = try await server([listed("asked", inbox: [message(6, at: "09:00", request: true)])])
        let silent = ChannelCatalogStore(api: try MockTransport(catalogOnly: true) { _, _ in
            throw URLError(.cannotConnectToHost)
        }.api())
        let inbox = Inbox()
        #expect(inbox.groups(in: [catalog, silent], readingPeers: false) == nil)

        await silent.refresh()
        #expect(silent.connection == .cannotConnect)
        #expect(inbox.groups(in: [catalog, silent], readingPeers: true) == nil)
        #expect(inbox.groups(in: [catalog, silent], readingPeers: false)?.map(\.channel.id) == ["asked"])

        // A peer that answers after the page shows is new, so the page stays and its channels join below.
        let (late, _) = try await server([listed("later", inbox: [message(8, at: "11:00", request: true)])])
        let joining = ChannelCatalogStore(api: try MockTransport(catalogOnly: true) { _, _ in try .json([String]()) }.api())
        #expect(inbox.groups(in: [catalog, silent, joining], readingPeers: true)?.map(\.channel.id) == ["asked"])
        #expect(inbox.groups(in: [catalog, silent, late], readingPeers: false)?.map(\.channel.id) == ["asked", "later"])
    }

    @Test func theRowsSummaryCountsChannelsRightNowAndNamesOneOrTwo() async throws {
        let (catalog, _) = try await server([
            listed("Pixels", inbox: [message(6, at: "09:00", request: true)]),
            listed("Thrush", inbox: [message(4, at: "10:00")]),
            listed("GistPad", inbox: [message(3, at: "08:00")]),
            listed("Quiet"),
        ])
        let unanswered = ChannelCatalogStore(api: try MockTransport(catalogOnly: true) { _, _ in try .json([String]()) }.api())
        #expect(Inbox.summary(in: [unanswered]) == nil)
        let summary = try #require(Inbox.summary(in: [unanswered, catalog]))
        #expect(summary.text == "Pixels needs you, and 2 channels have messages")
        #expect(summary.channelCount == 3 && summary.needsYou)

        #expect(Inbox.Summary(waiting: [], messages: []).text == "You’re caught up")
        #expect(Inbox.Summary(waiting: [], messages: ["GistPad"]).text == "GistPad has messages")
        #expect(Inbox.Summary(waiting: ["Pixels", "Thrush"], messages: []).text == "Pixels and Thrush need you")
        #expect(Inbox.Summary(waiting: ["Pixels"], messages: ["GistPad"]).text == "Pixels needs you, and 1 channel has messages")
        #expect(Inbox.Summary(waiting: [], messages: ["A", "B", "C", "D"]).text == "A, B and 2 more have messages")
    }
}
