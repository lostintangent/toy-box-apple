import ToyBoxKit
import Foundation
import Synchronization
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

/// The phone's inbox cards, from a tap opening one to a reply shrinking back into its row and its
/// check settling, with the inbox rule, the outbox and beats the test ends.
@Suite(.timeLimit(.minutes(1))) @MainActor
struct InboxCardsTests {
    let beats: CardBeats
    let checks: CardChecks
    let draft = ComposerDraft(imageIsReadable: { _ in false })

    init() {
        beats = CardBeats()
        checks = CardChecks(animate: beats.animate, pause: beats.pause)
    }

    @Test func aChoiceClosesItsCardWithTheCheckOnceTheOutboxHasItAndNothingElseOpens() async throws {
        let server = try await CardServer.start(waiting: [("a", 12), ("b", 7)]) { post, number in
            try CardServer.accepted(post, keepOpen: number == 1)
        }
        defer { server.end() }
        var announcements: [String] = []
        let cards = cards { announcements.append($0) }
        let target = server.target
        let inboxes = [server.catalog].inboxes()
        let (a, b) = try (#require(inboxes[target("a")]), #require(inboxes[target("b")]))
        #expect(cards.card(in: inboxes) == nil, "Nothing opens until the person taps a row")
        cards.open(b)
        #expect(cards.card(in: inboxes) == b)
        #expect(cards.rows(in: inboxes) == [target("a"): .waiting(a), target("b"): .card(b)],
                "The open card replaces its row")
        #expect(cards.hiddenLines(in: inboxes, order: ["a", "x", "b", "y"].map(target)) == [target("x"), target("b")],
                "The open card's row and the row above it hide their lines")

        await cards.send("Near the entrance", to: try #require(b.messages.last), in: b, on: server.catalog)
        #expect(server.outbox.messages(in: "b", on: server.catalog.api.baseURL).map(\.text) == ["Near the entrance"])
        #expect(server.outbox.messages(in: "b", on: server.catalog.api.baseURL).map(\.request) == [7],
                "A choice answers its request")
        #expect(cards.replying == nil && cards.phase == nil,
                "The card shrinks straight back into its row while the reply is still sending")
        #expect(checks.rows == [target("b"): .sent], "Its row wears the check")
        #expect([server.catalog].inboxes() == [target("a"): a], "Its inbox goes as the outbox takes the reply")
        #expect(cards.card(in: [target("a"): a]) == nil, "Answering a card never opens the next")
        #expect(announcements == ["Reply sent in b"])

        try await eventually(observing: server.mock) { server.mock.pendingResponseCount == 1 }
        #expect(server.posts.map(\.content) == ["Near the entrance"], "A choice goes as written")
        server.mock.finishPendingResponses()
        try await eventually { server.outbox.messages(in: "b", on: server.catalog.api.baseURL).isEmpty }
        #expect([server.catalog].inboxes() == [target("a"): a], "A confirmed answer never reopens while the catalog catches up")

        cards.open(a)
        await cards.send("Beside the desks", to: try #require(a.messages.last), in: a, on: server.catalog)
        #expect(checks.rows == [target("b"): .sent, target("a"): .sent], "Answering another card leaves the first check in place")
        #expect([server.catalog].inboxes().isEmpty)
        try await beats.end(.seconds(2.35))
        try await eventually { checks[target("b")] == .settling }
        #expect(checks[target("a")] == .sent, "Each row settles on its own")
        try await beats.end(.seconds(2.35))
        try await beats.end(.seconds(0.45))
        try await beats.end(.seconds(0.45))
        try await eventually { checks.rows.isEmpty }
        #expect(beats.motions == [.open, .sent, .open, .sent, .settle, .settle])
        try await eventually { server.outbox.messages(in: "a", on: server.catalog.api.baseURL).isEmpty }
        #expect(Set(server.posts.map(\.id)).count == 2)
    }

    @Test func aCardOpensOnlyWhenTappedTakesNewMessagesAndNeverReopensOnItsOwn() async throws {
        let message = CardServer.message(4, in: "c")
        let server = try await CardServer.start(waiting: [("a", 12), ("b", 7)], channels: ["c"], inbox: ["c": [message]])
        defer { server.end() }
        let cards = cards()
        let target = server.target
        let inboxes = [server.catalog].inboxes()
        let (a, b, c) = try (#require(inboxes[target("a")]), #require(inboxes[target("b")]), #require(inboxes[target("c")]))
        #expect(cards.rows(in: inboxes) == [target("a"): .waiting(a), target("b"): .waiting(b)],
                "A channel whose inbox holds no request stays an ordinary row")

        cards.open(c)
        #expect(cards.rows(in: inboxes)[target("c")] == .card(c), "Its count opens its card")
        cards.open(b)
        cards.open(a)
        #expect(cards.rows(in: inboxes) == [target("a"): .card(a), target("b"): .waiting(b)], "One card is open at a time")
        var grown = inboxes
        grown[target("a")]?.channel.inbox.append(CardServer.message(13, in: "a"))
        #expect(cards.card(in: grown) == grown[target("a")], "A new message joins the open card")
        var emptied = inboxes
        emptied[target("a")]?.channel.inbox = []
        #expect(cards.card(in: emptied) == nil, "An emptied inbox closes its card")
        emptied[target("a")]?.channel.inbox = [CardServer.message(13, in: "a")]
        #expect(cards.card(in: emptied) == nil, "and it stays closed when a message fills it again")

        cards.fold()
        #expect(cards.card(in: inboxes) == nil, "A tap on its words folds it back into its row")
        cards.fold()
        #expect(beats.motions == [.open, .open, .open, .open], "Each in the opening's spring, and nothing more once folded")

        cards.reply(in: a, on: server.catalog)
        cards.fold()
        #expect(cards.card(in: inboxes) == a, "A typed reply holds its card")
        cards.leave()
        #expect(cards.card(in: inboxes) == nil, "Going anywhere from the list ends the reply and closes its card")
    }

    @Test func eachRowIsItsChannelOnItsServer() async throws {
        let home = try await CardServer.start(waiting: [("a", 12)], newestAt: 58)
        defer { home.end() }
        let work = try await CardServer.start(waiting: [("a", 7)])
        defer { work.end() }
        let cards = cards()
        let inboxes = [home.catalog, work.catalog].inboxes()
        let (homeA, workA) = try (#require(inboxes[home.target("a")]), #require(inboxes[work.target("a")]))
        #expect(home.target("a") != work.target("a"))
        #expect(cards.rows(in: inboxes) == [work.target("a"): .waiting(workA), home.target("a"): .waiting(homeA)],
                "One channel ID on two servers is two rows")
        cards.open(workA)
        #expect(cards.rows(in: inboxes) == [work.target("a"): .card(workA), home.target("a"): .waiting(homeA)])
        #expect(cards.hiddenLines(in: inboxes, order: [home.target("a"), home.target("x"), work.target("a")])
                    == [home.target("x"), work.target("a")])

        await cards.send("Near the entrance", to: try #require(workA.messages.last), in: workA, on: work.catalog)
        #expect(checks.rows == [work.target("a"): .sent], "Only the answered server's row wears the check")
        #expect([home.catalog, work.catalog].inboxes() == [home.target("a"): homeA],
                "The other server's request still waits")
        try await eventually(observing: work.mock) { work.posts.count == 1 }
        #expect(home.posts.isEmpty)
    }

    @Test func aTypedReplyGoesToTheLeadAndShrinksBackIntoItsRow() async throws {
        let server = try await CardServer.start(waiting: [("a", 12), ("b", 7)])
        defer { server.end() }
        let cards = cards()
        let inboxes = [server.catalog].inboxes()
        let (a, b) = try (#require(inboxes[server.target("a")]), #require(inboxes[server.target("b")]))
        cards.reply(in: a, to: a.sender(of: try #require(a.messages.last)), on: server.catalog)
        #expect(cards.isLifted && cards.phase == .composing)
        let typed = try #require(cards.typedReply)
        #expect(typed === draft && typed.text.isEmpty, "The card edits the channel's draft, with no mention for the lead")
        typed.text = "  "
        #expect(!cards.canSend)
        typed.text = "Beside the desks"
        #expect(cards.canSend)
        cards.open(b)
        #expect(cards.card(in: inboxes) == a, "A lifted reply holds the list")

        let sending = Task { await cards.send() }
        try await eventually { cards.landing == a }
        #expect(!cards.isLifted && cards.replying == nil && checks[server.target("a")] == .sent,
                "The lifted card lowers in the sent beat, onto its row wearing the check")
        #expect(cards.card(in: [server.catalog].inboxes()) == nil, "Nothing opens beneath it")
        try await beats.end(.seconds(0.35))
        await sending.value
        #expect(cards.landing == nil, "The card is gone once it has shrunk into its row")
        #expect(beats.motions == [.open, .sent])
        try await eventually(observing: server.mock) { server.posts.count == 1 }
        #expect(server.posts.map(\.content) == ["Beside the desks"], "An unaddressed reply goes to the lead")
        #expect(draft.text.isEmpty)
        try await beats.end(.seconds(2.35))
        try await beats.end(.seconds(0.45))
        try await eventually { checks.rows.isEmpty }
    }

    @Test func aReplyToAMembersMessageMentionsThem() async throws {
        let server = try await CardServer.start(channels: ["c"], inbox: ["c": [CardServer.message(4, in: "c", from: "ada")]])
        defer { server.end() }
        let cards = cards()
        let inbox = try #require([server.catalog].inboxes()[server.target("c")])
        let ada = ChannelAgent(id: "ada", name: "Ada")
        cards.reply(in: inbox, to: ada, on: server.catalog)
        #expect(cards.typedReply?.text == "@ada ")
    }

    @Test func withSeveralRequestsOpenChoicesBuildOneReplyThatAnswersThemAll() async throws {
        let older = CardServer.message(11, in: "a", request: true, replies: ["Near the entrance", "By the window"])
        let server = try await CardServer.start(waiting: [("a", 12)], inbox: ["a": [older]]) { post, _ in
            try CardServer.accepted(post, keepOpen: true)
        }
        defer { server.end() }
        let cards = cards()
        let a = try #require([server.catalog].inboxes()[server.target("a")])
        let newer = try #require(a.messages.last)
        #expect(a.messages.map(\.sequence) == [11, 12] && !a.choiceSends)

        await cards.send("Near the entrance", to: older, in: a, on: server.catalog)
        #expect(cards.isLifted && cards.phase == .composing, "A choice starts a typed reply instead of sending")
        await cards.send("Beside the desks", to: newer, in: a, on: server.catalog)
        #expect(cards.typedReply?.text == "Near the entrance\n\nBeside the desks", "Another choice adds to it")
        await cards.send("Near the entrance", to: older, in: a, on: server.catalog)
        #expect(cards.typedReply?.text == "Near the entrance\n\nBeside the desks", "A checked choice is already in it")
        #expect(server.outbox.messages(in: "a", on: server.catalog.api.baseURL).isEmpty)

        let sending = Task { await cards.send() }
        try await eventually { cards.landing == a }
        #expect(server.outbox.messages(in: "a", on: server.catalog.api.baseURL).map(\.request) == [12],
                "The reply answers through the newest open request")
        #expect([server.catalog].inboxes().isEmpty)
        try await beats.end(.seconds(0.35))
        await sending.value
        try await eventually(observing: server.mock) { server.posts.count == 1 }
        #expect(server.posts.map(\.content) == ["Near the entrance\n\nBeside the desks"])
    }

    @Test func aReplyThatEndsNotSentBringsItsInboxBackAsAWaitingRow() async throws {
        let server = try await CardServer.start(waiting: [("a", 12), ("b", 7)]) { _, _ in
            MockResponse(status: 422, body: Data(#"{"error":"Reply rejected"}"#.utf8))
        }
        defer { server.end() }
        var announcements: [String] = []
        let cards = cards { announcements.append($0) }
        let inboxes = [server.catalog].inboxes()
        let b = try #require(inboxes[server.target("b")])
        let store = server.catalog.channel(id: "b")
        cards.open(b)
        await cards.send("Near the entrance", to: try #require(b.messages.last), in: b, on: server.catalog)
        #expect([server.catalog].inboxes()[server.target("b")] == nil && checks.rows == [server.target("b"): .sent])

        try await eventually { store.sending.map(\.state) == [.notSent] }
        let returned = [server.catalog].inboxes()
        #expect(returned == inboxes, "The inbox comes back where it was")
        #expect(cards.card(in: returned) == nil, "As a waiting row that stays closed, so the list doesn't move")
        #expect(cards.replying == nil && announcements == ["Reply sent in b"],
                "The card says nothing more, since the reply waits in its channel with Retry")
    }

    @Test(arguments: [false, true])
    func endingATypedReplyNeverPostsAndOnlyLeavingKeepsItsWords(leaves: Bool) async throws {
        let server = try await CardServer.start(waiting: [("a", 12)]) { _, _ in
            Issue.record("Ending a reply must not post")
            return MockResponse(status: 500)
        }
        defer { server.end() }
        draft.text = "An earlier draft"
        let cards = cards()
        let a = try #require([server.catalog].inboxes()[server.target("a")])
        cards.reply(in: a, on: server.catalog)
        draft.append("Beside the desks")
        if leaves { cards.leave() } else { cards.cancel() }
        #expect(cards.replying == nil && !cards.isLifted && cards.typedReply == nil)
        #expect(draft.text == (leaves ? "An earlier draft\n\nBeside the desks" : "An earlier draft"))
        #expect(cards.card(in: [server.catalog].inboxes()) == a, "The request still waits, with its card open")
        #expect(server.outbox.messages(in: "a", on: server.catalog.api.baseURL).isEmpty && server.posts.isEmpty)
    }

    private func cards(announce: @escaping @MainActor (String) -> Void = { _ in }) -> InboxCards {
        let draft = draft
        return InboxCards(checks: checks, draft: { _ in draft }, announce: announce)
    }
}

/// A server for the cards' journeys: a catalog that lists each waiting channel's request, the
/// waiting rule over it, and an outbox in a scratch folder. Each post is logged, then answered.
@MainActor final class CardServer {
    struct Post: Equatable, Sendable {
        var channel: String
        var id: String
        var content: String
    }
    private struct Body: Decodable { var id: String; var content: String }
    private final class Log: Sendable { let posts = Mutex<[Post]>([]) }

    let mock: MockTransport
    let catalog: ChannelCatalogStore
    let outbox: ChannelOutbox
    private let log: Log
    private let folder: URL

    var posts: [Post] { log.posts.withLock { $0 } }

    /// A channel on this server.
    func target(_ channelID: String) -> ChannelTarget {
        ChannelTarget(serverURL: catalog.api.baseURL.absoluteString, channelID: channelID)!
    }

    private init(mock: MockTransport, catalog: ChannelCatalogStore, outbox: ChannelOutbox, log: Log, folder: URL) {
        self.mock = mock
        self.catalog = catalog
        self.outbox = outbox
        self.log = log
        self.folder = folder
    }

    /// `waiting` is each waiting channel and its request's sequence, newest first, a minute apart
    /// from `newestAt` past ten, and `channels` any others. `answer` takes each post and its number,
    /// and accepts it by default.
    static func start(waiting: [(channel: String, sequence: Int)] = [], newestAt minute: Int = 59,
                      channels: [String] = [], inbox extra: [String: [ChannelMessage]] = [:],
                      answer: (@Sendable (Post, Int) throws -> MockResponse)? = nil) async throws -> CardServer {
        var listed: [Channel] = []
        for (index, request) in waiting.enumerated() {
            let time = String(format: "2026-11-07T10:%02d:00Z", minute - index)
            var channel = Channel(id: request.channel, name: request.channel, model: .init(provider: "test", name: "test"),
                                  latestSequence: request.sequence, updatedAt: time)
            channel.requestSequence = request.sequence
            // The Lead's ID is its channel's.
            channel.inbox = [ChannelMessage(id: "m\(request.sequence)", sequence: request.sequence, timestamp: time,
                                            sender: .agent(request.channel),
                                            content: .text("Where should the library sit?"), request: true)]
            listed.append(channel)
        }
        listed += channels.map {
            Channel(id: $0, name: $0, model: .init(provider: "test", name: "test"), updatedAt: "2026-11-07T09:00:00Z")
        }
        for index in listed.indices {
            var channel = listed[index]
            channel.inbox = (channel.inbox + (extra[channel.id] ?? [])).sorted { $0.sequence < $1.sequence }
            channel.requestSequence = channel.requests.last?.sequence
            channel.latestSequence = max(channel.latestSequence, channel.inbox.last?.sequence ?? 0)
            listed[index] = channel
        }
        let served = ChannelCatalog(lead: testLeadProfile, channels: listed)
        let log = Log()
        let mock = MockTransport { request, _ in
            let path = request.url?.path ?? ""
            if path == "/api/v1/channels" {
                // Like the server, a post settles its channel's requests.
                let settled = Set(log.posts.withLock { $0.map(\.channel) })
                var current = served
                for index in current.channels.indices where settled.contains(current.channels[index].id) {
                    current.channels[index].requestSequence = nil
                    current.channels[index].inbox = []
                }
                return try .json(current)
            }
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count == 5, parts[4] == "messages", request.httpMethod == "POST" else {
                throw URLError(.unsupportedURL)
            }
            let body = try JSONDecoder().decode(Body.self, from: requestBody(request))
            let post = Post(channel: parts[3], id: body.id, content: body.content)
            let number = log.posts.withLock { $0.append(post); return $0.count }
            return try answer?(post, number) ?? accepted(post)
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        await catalog.refresh()
        let folder = FileManager.default.temporaryDirectory.appending(path: "tbm-cards-\(UUID())", directoryHint: .isDirectory)
        let outbox = ChannelOutbox(folder: folder, retryWindow: 120)
        catalog.outbox = outbox
        // An app's outbox has read its folder long before anyone replies.
        try await eventually { outbox.isLoaded }
        return CardServer(mock: mock, catalog: catalog, outbox: outbox, log: log, folder: folder)
    }

    /// A message for the user in a channel's inbox, from its lead unless `sender` names a member.
    nonisolated static func message(_ sequence: Int, in channel: String, from sender: String? = nil,
                                    request: Bool = false, replies: [String]? = nil) -> ChannelMessage {
        ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-11-07T09:\(10 + sequence % 50):00Z",
                       sender: .agent(sender ?? channel), content: .text(request ? "Where should it sit?" : "Done."),
                       request: request ? true : nil, replies: replies)
    }

    /// The server's acceptance, which `keepOpen` holds until the test finishes it.
    nonisolated static func accepted(_ post: Post, keepOpen: Bool = false) throws -> MockResponse {
        let message = ChannelMessage(id: post.id, sequence: 90, timestamp: "2026-11-07T11:00:00Z",
                                     sender: .user, content: .text(post.content))
        var response = try MockResponse.json(message, status: 201)
        response.keepOpen = keepOpen
        return response
    }

    func end() {
        mock.finishPendingResponses()
        try? FileManager.default.removeItem(at: folder)
    }
}
