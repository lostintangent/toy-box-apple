import Foundation
import Synchronization
import Testing
import ToyBoxKit
@testable import ToyBoxClient
import ToyBoxTesting

@MainActor
@Suite("Inbox", .timeLimit(.minutes(1)))
struct InboxTests {
    /// A channel last active at `time` that day.
    private func listed(_ id: String, at time: String = "08:00", inbox: [ChannelMessage] = [],
                        group: Channel.Group? = nil) -> Channel {
        Channel(id: id, name: id, model: .init(provider: "test", name: "test"),
                requestSequence: inbox.last { $0.request == true }?.sequence, inbox: inbox, group: group,
                updatedAt: "2026-10-22T\(time):00Z")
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

    @Test func requestsComeFirstThenTheMostRecentlyActiveAcrossServersLeavingOutQuietAndArchivedChannels() async throws {
        let (work, _) = try await server([
            listed("told", at: "10:00", inbox: [message(4, at: "10:00")]),
            listed("asked", at: "09:00", inbox: [message(6, at: "09:00", request: true)]),
            listed("quiet", at: "12:00"),
            listed("shelved", at: "12:00", inbox: [message(9, at: "12:00", request: true)], group: .archived),
        ])
        let (home, _) = try await server([
            listed("newest", at: "11:00", inbox: [message(3, at: "08:00", request: true), message(5, at: "11:00")]),
            listed("older", at: "07:00", inbox: [message(2, at: "07:00")]),
        ])

        let groups = try #require(Inbox().groups(in: [work, home]))

        #expect(groups.map(\.channel.id) == ["newest", "asked", "told", "older"])
        #expect(groups.map(\.isWaiting) == [true, true, false, false])
        #expect(groups.map { $0.catalog === work } == [false, true, true, false])
    }

    @Test func theChannelYouAreInNeverMovesUntilYouPickAnotherOrItLeaves() async throws {
        let (catalog, list) = try await server([
            listed("asked", at: "09:00", inbox: [message(6, at: "09:00", request: true)]),
            listed("told", at: "10:00", inbox: [message(4, at: "10:00")]),
            listed("later", at: "07:00"),
        ])
        let inbox = Inbox()
        let opened = try #require(inbox.groups(in: [catalog]))
        #expect(inbox.selected(in: opened)?.channel.id == "asked", "Opening the page starts at the first channel.")

        // The request is answered, and a newer request arrives elsewhere, which sorts first.
        list.channels.withLock { $0 = [listed("asked", at: "11:00"), listed("told", at: "10:00", inbox: [message(4, at: "10:00")]),
                              listed("later", at: "12:00", inbox: [message(8, at: "12:00", request: true)])] }
        await catalog.refresh()
        let answered = try #require(inbox.groups(in: [catalog]))
        #expect(answered.map(\.channel.id) == ["later", "asked", "told"])
        let yours = try #require(inbox.selected(in: answered))
        #expect(yours.channel.id == "asked" && yours.isCaughtUp,
                "Yours stays, caught up, while one that arrives later joins the list without moving you.")
        #expect(inbox.next(in: answered)?.channel.id == "later", "Next goes to the first other channel with something.")

        inbox.selection = answered[2].target
        let picked = try #require(inbox.groups(in: [catalog]))
        #expect(picked.map(\.channel.id) == ["later", "told"], "An emptied channel leaves once you pick another.")
        #expect(inbox.selected(in: picked)?.channel.id == "told")

        list.channels.withLock { $0.removeAll { $0.id == "told" } }
        await catalog.refresh()
        let deleted = try #require(inbox.groups(in: [catalog]))
        #expect(inbox.selected(in: deleted)?.channel.id == "later", "After yours is deleted, the first is yours.")
        #expect(Inbox().groups(in: [catalog])?.map(\.channel.id) == ["later"])
    }

    @Test func thePageNeverSaysYouAreCaughtUpBeforeEveryServerAnswersButShowsWhatOneHas() async throws {
        let (quiet, _) = try await server([listed("quiet")])
        let silent = ChannelCatalogStore(api: try MockTransport(catalogOnly: true) { _, _ in
            throw URLError(.cannotConnectToHost)
        }.api())
        #expect(Inbox().groups(in: [quiet, silent]) == nil)

        await silent.refresh()
        #expect(silent.connection == .cannotConnect)
        #expect(Inbox().groups(in: [quiet, silent])?.isEmpty == true)

        let (asked, _) = try await server([listed("asked", inbox: [message(6, at: "09:00", request: true)])])
        let waiting = ChannelCatalogStore(api: try MockTransport(catalogOnly: true) { _, _ in try .json([String]()) }.api())
        #expect(Inbox().groups(in: [waiting, asked])?.map(\.channel.id) == ["asked"],
                "A server's channels show as soon as it answers.")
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
