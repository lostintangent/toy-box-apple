import Foundation
import Synchronization
import Testing
import ToyBoxKit
@testable import ToyBoxClient
import ToyBoxTesting

@MainActor
@Suite("Inboxes", .timeLimit(.minutes(1)))
struct InboxesTests {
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

        let inboxes = try #require(Inboxes().listed(in: [work, home]))

        #expect(inboxes.map(\.channel.id) == ["newest", "asked", "told", "older"])
        #expect(inboxes.map { $0.channel.attention == .waiting } == [true, true, false, false])
        #expect(inboxes.map { $0.catalog === work } == [false, true, true, false])
    }

    @Test func theChannelYouAreInNeverMovesUntilYouPickAnotherOrItLeaves() async throws {
        let (catalog, list) = try await server([
            listed("asked", at: "09:00", inbox: [message(6, at: "09:00", request: true)]),
            listed("told", at: "10:00", inbox: [message(4, at: "10:00")]),
            listed("later", at: "07:00"),
        ])
        let inbox = Inboxes()
        let opened = try #require(inbox.listed(in: [catalog]))
        #expect(inbox.selected(in: opened)?.channel.id == "asked", "Opening the page starts at the first channel.")

        // The request is answered, and a newer request arrives elsewhere, which sorts first.
        list.channels.withLock { $0 = [listed("asked", at: "11:00"), listed("told", at: "10:00", inbox: [message(4, at: "10:00")]),
                              listed("later", at: "12:00", inbox: [message(8, at: "12:00", request: true)])] }
        await catalog.refresh()
        let answered = try #require(inbox.listed(in: [catalog]))
        #expect(answered.map(\.channel.id) == ["later", "asked", "told"])
        let yours = try #require(inbox.selected(in: answered))
        #expect(yours.channel.id == "asked" && yours.messages.isEmpty,
                "Yours stays, caught up, while one that arrives later joins the list without moving you.")
        #expect(inbox.next(in: answered)?.channel.id == "later", "Next goes to the first other channel with something.")

        inbox.selection = answered[2].target
        let picked = try #require(inbox.listed(in: [catalog]))
        #expect(picked.map(\.channel.id) == ["later", "told"], "An emptied channel leaves once you pick another.")
        #expect(inbox.selected(in: picked)?.channel.id == "told")

        list.channels.withLock { $0.removeAll { $0.id == "told" } }
        await catalog.refresh()
        let deleted = try #require(inbox.listed(in: [catalog]))
        #expect(inbox.selected(in: deleted)?.channel.id == "later", "After yours is deleted, the first is yours.")
        #expect(Inboxes().listed(in: [catalog])?.map(\.channel.id) == ["later"])
    }

    @Test func aListThatShowsNoChannelKeepsOnlyTheOneYouPickOnceItEmpties() async throws {
        let (catalog, list) = try await server([
            listed("asked", at: "09:00", inbox: [message(6, at: "09:00", request: true)]),
            listed("told", at: "10:00", inbox: [message(4, at: "10:00")]),
        ])
        let menu = Inboxes()
        #expect(menu.listed(in: [catalog])?.map(\.channel.id) == ["asked", "told"])

        list.channels.withLock { $0[0] = listed("asked", at: "11:00") }
        await catalog.refresh()
        #expect(menu.listed(in: [catalog])?.map(\.channel.id) == ["told"],
                "Like the menu bar's list, it keeps no channel it hasn't shown.")

        menu.selection = try #require(menu.listed(in: [catalog])?.first).target
        list.channels.withLock { $0[1] = listed("told", at: "12:00") }
        await catalog.refresh()
        #expect(menu.listed(in: [catalog])?.map(\.channel.id) == ["told"], "The one you pick stays once it empties.")
    }

    @Test func thePageNeverSaysYouAreCaughtUpBeforeEveryServerAnswersButShowsWhatOneHas() async throws {
        let (quiet, _) = try await server([listed("quiet")])
        let silent = ChannelCatalogStore(api: try MockTransport(catalogOnly: true) { _, _ in
            throw URLError(.cannotConnectToHost)
        }.api())
        #expect(Inboxes().listed(in: [quiet, silent]) == nil)

        await silent.refresh()
        #expect(silent.connection == .cannotConnect)
        #expect(Inboxes().listed(in: [quiet, silent])?.isEmpty == true)

        let (asked, _) = try await server([listed("asked", inbox: [message(6, at: "09:00", request: true)])])
        let waiting = ChannelCatalogStore(api: try MockTransport(catalogOnly: true) { _, _ in try .json([String]()) }.api())
        #expect(Inboxes().listed(in: [waiting, asked])?.map(\.channel.id) == ["asked"],
                "A server's channels show as soon as it answers.")
    }

    @Test func theMarkShowsTheRequestWhileAnyChannelNeedsYouThenTheDotUntilAllAreCaughtUp() async throws {
        let unanswered = ChannelCatalogStore(api: try MockTransport(catalogOnly: true) { _, _ in try .json([String]()) }.api())
        #expect(Inboxes.attention(in: [unanswered]) == nil, "Says nothing before a server answers.")
        let (catalog, list) = try await server([
            listed("Pixels", inbox: [message(6, at: "09:00", request: true)]),
            listed("Thrush", inbox: [message(4, at: "10:00")]),
            listed("Shelved", inbox: [message(9, at: "12:00", request: true)], group: .archived),
            listed("Quiet"),
        ])
        #expect(Inboxes.attention(in: [unanswered, catalog]) == .waiting, "A loaded server needn't wait on another.")

        list.channels.withLock { $0.removeFirst() }
        await catalog.refresh()
        #expect(Inboxes.attention(in: [catalog]) == .unread, "An archived channel's request doesn't count.")

        list.channels.withLock { $0.removeFirst() }
        await catalog.refresh()
        #expect(Inboxes.attention(in: [catalog]) == nil)
    }
}

private extension Inboxes {
    func listed(in catalogs: [ChannelCatalogStore]) -> [Inbox]? {
        listed(in: catalogs) { ChannelListing(catalog: $0, openChannelIDs: []) }
    }
}
