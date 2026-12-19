import Foundation
import Synchronization
import Testing
import ToyBoxKit
@testable import ToyBoxClient
import ToyBoxTesting

/// The card, the popover, the menu bar and the Inbox page all show a channel's inbox through this, so
/// its pages and its prompt are decided once.
@MainActor
struct InboxTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")

    /// A host never moves or empties under you: only what you do in an inbox finishes it.
    @Test func aVisitOpensOnWhatWaitsAndAnInboxEmptiedElsewhereStaysWithItsSwitch() throws {
        let catalog = ChannelCatalogStore(api: try MockTransport { _, _ in .init() }.api())
        var channel = testState().channel
        channel.inbox = [ChannelMessage(id: "m12", sequence: 12, timestamp: "2026-10-22T08:00:00Z",
                                        sender: .agent("ada"), content: .text("Ship it?"), request: true)]
        var inbox = Inbox(target: try #require(catalog.target(channel.id)), catalog: catalog, channel: channel, agents: [])
        #expect(!inbox.switches(.init(inbox)) && inbox.shown(.init(page: .widget)) == .inbox,
                "Without a widget it's the inbox alone")

        inbox.widget = widget(for: inbox.target)
        var visit = Inbox.Visit(inbox)
        #expect(inbox.shown(visit) == .inbox && inbox.switches(visit), "With both, it opens on what waits")
        var emptied = inbox
        emptied.channel.inbox = []
        #expect(emptied.shown(visit) == .inbox && emptied.switches(visit) && emptied.isCaughtUp(visit),
                "Emptied elsewhere, it stays caught up under its switch")
        visit.page = .widget
        #expect(emptied.shown(visit) == .widget && emptied.switches(visit), "and on its widget it stays there")

        let quiet = Inbox.Visit(emptied)
        #expect(emptied.shown(quiet) == .widget && !emptied.switches(quiet) && !emptied.isCaughtUp(quiet),
                "A quiet channel opens on its widget alone")
        #expect(inbox.switches(quiet), "until something arrives for you")
        #expect(emptied.isCaughtUp(Inbox.Visit()), "The Inbox page and menu bar open only inboxes with something")
    }

    @Test func eachListedInboxComesWithItsWidgetOnceItCanBeDrawnAndAsksItsLeadByName() async throws {
        var listed = testState().channel
        listed.inbox = [ChannelMessage(id: "m12", sequence: 12, timestamp: "2026-10-22T08:00:00Z",
                                       sender: .agent(listed.id), content: .text("Ship it?"), request: true)]
        let served = ChannelCatalog(lead: testLeadProfile, channels: [listed])
        let broken = Mutex(false)
        let mock = MockTransport(catalogOnly: true) { request, _ in
            guard request.url?.path.hasPrefix("/api/serve/") == true else { return try .json(served) }
            let widget = broken.withLock { $0 } ? #"{ "small": [] }"# : #"{ "small": [{ "text": "Hi" }], "medium": [{ "text": "Hi" }] }"#
            return MockResponse(body: Data(widget.utf8))
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        await catalog.refresh()
        let file = widget(for: try #require(catalog.target(listed.id)))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode([file]).write(to: folder.appending(path: "Widgets.json"))
        defer { try? FileManager.default.removeItem(at: folder) }
        let widgets = ChannelWidgets(folder: folder, session: MockTransport.session())
        let listing = ChannelListing(catalog: catalog, openChannelIDs: [], widgets: widgets)
        #expect(listing.inbox(listed)?.widget == nil, "Until it loads, there's no widget page")

        await widgets.load(file)
        let inbox = try #require(listing.inbox(listed))
        #expect(inbox.widget == file && inbox.agents.map(\.name) == [testLeadProfile.name])
        broken.withLock { $0 = true }
        await widgets.load(file)
        #expect(listing.inbox(listed)?.widget == nil, "A broken widget is no widget, rather than an error in the inbox")

        #expect(inbox.prompt.text == "Reply to \(testLeadProfile.name)" && inbox.prompt.short == "Reply")
        var unnamed = inbox
        unnamed.agents = []
        #expect(unnamed.prompt.text == "Reply to Lead", "A lead the catalog hasn't named yet is the Lead")
        var answered = inbox
        answered.channel.inbox = []
        #expect(answered.prompt.text == "Message the team" && answered.prompt.short == "Message")
    }

    private func widget(for target: ChannelTarget) -> ChannelWidgetFile {
        let server = URL(string: target.serverURL)!
        return ChannelWidgetFile(server: server, channelID: target.channelID, channelName: target.channelID,
                                 artifactID: "Shipping.widget", title: "Shipping",
                                 url: server.appending(path: "api/serve/\(target.channelID)/Shipping.widget"))
    }
}
