import ToyBoxKit
import Foundation
import Synchronization
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

/// The Inbox page's cards, from a choice or a typed reply to the outbox taking it, with the choice
/// rule, the channel's own draft and beats the test ends.
@Suite(.timeLimit(.minutes(1))) @MainActor
struct InboxCardsTests {
    let beats: CardBeats
    let draft = ComposerDraft(imageIsReadable: { _ in false })

    init() {
        beats = CardBeats()
    }

    @Test func aChoiceSendsAsWrittenAndAnswersItsRequestOnItsOwnServer() async throws {
        let home = try await CardServer.start(waiting: [("a", 12)])
        defer { home.end() }
        let work = try await CardServer.start(waiting: [("a", 7)]) { post, _ in
            try CardServer.accepted(post, keepOpen: true)
        }
        defer { work.end() }
        var announcements: [String] = []
        let cards = cards { announcements.append($0) }
        let a = work.inbox("a")

        await cards.send("Near the entrance", to: try #require(a.messages.last), in: a, on: work.catalog)
        #expect(work.outbox.messages(in: "a", on: work.catalog.api.baseURL).map(\.request) == [7],
                "A choice answers its request")
        #expect(cards.replying == nil && cards.phase == nil, "The card lets the reply go while it's still sending")
        #expect(announcements == ["Reply sent in a"] && beats.motions == [.sent])

        try await eventually(observing: work.mock) { work.mock.pendingResponseCount == 1 }
        #expect(work.posts.map(\.content) == ["Near the entrance"], "A choice goes as written")
        #expect(home.posts.isEmpty, "The other server's request still waits")
        work.mock.finishPendingResponses()
        try await eventually { work.outbox.messages(in: "a", on: work.catalog.api.baseURL).isEmpty }
    }

    @Test func aTypedReplyEditsTheChannelsDraftAndGoesToTheLead() async throws {
        let server = try await CardServer.start(waiting: [("a", 12), ("b", 7)])
        defer { server.end() }
        let cards = cards()
        let (a, b) = (server.inbox("a"), server.inbox("b"))
        cards.reply(in: a, on: server.catalog)
        #expect(cards.replying == a && cards.phase == .composing)
        let typed = try #require(cards.typedReply)
        #expect(typed === draft && typed.text.isEmpty, "The card edits the channel's draft")
        typed.text = "  "
        #expect(!cards.canSend)
        typed.text = "Beside the desks"
        #expect(cards.canSend)
        cards.reply(in: b, on: server.catalog)
        #expect(cards.replying == a, "One reply at a time")

        await cards.send()
        #expect(cards.replying == nil && cards.phase == nil)
        #expect(beats.motions == [.open, .sent])
        try await eventually(observing: server.mock) { server.posts.count == 1 }
        #expect(server.posts.map(\.content) == ["Beside the desks"], "A reply goes to the lead")
        #expect(server.posts.map(\.channel) == ["a"] && draft.text.isEmpty)
    }

    @Test func withSeveralRequestsOpenChoicesBuildOneReplyThatAnswersThemAll() async throws {
        let older = CardServer.message(11, in: "a", request: true, replies: ["Near the entrance", "By the window"])
        let server = try await CardServer.start(waiting: [("a", 12)], inbox: ["a": [older]]) { post, _ in
            try CardServer.accepted(post, keepOpen: true)
        }
        defer { server.end() }
        let cards = cards()
        let a = server.inbox("a")
        let newer = try #require(a.messages.last)
        #expect(a.messages.map(\.sequence) == [11, 12] && !a.choiceSends)

        await cards.send("Near the entrance", to: older, in: a, on: server.catalog)
        #expect(cards.phase == .composing, "A choice starts a typed reply instead of sending")
        await cards.send("Beside the desks", to: newer, in: a, on: server.catalog)
        #expect(cards.typedReply?.text == "Near the entrance\n\nBeside the desks", "Another choice adds to it")
        await cards.send("Near the entrance", to: older, in: a, on: server.catalog)
        #expect(cards.typedReply?.text == "Near the entrance\n\nBeside the desks", "A checked choice is already in it")
        #expect(server.outbox.messages(in: "a", on: server.catalog.api.baseURL).isEmpty)

        await cards.send()
        #expect(server.outbox.messages(in: "a", on: server.catalog.api.baseURL).map(\.request) == [12],
                "The reply answers through the newest open request")
        try await eventually(observing: server.mock) { server.posts.count == 1 }
        #expect(server.posts.map(\.content) == ["Near the entrance\n\nBeside the desks"])
    }

    @Test func aReplyThatEndsNotSentWaitsInItsChannelWithoutAnotherWord() async throws {
        let server = try await CardServer.start(waiting: [("b", 7)]) { _, _ in
            MockResponse(status: 422, body: Data(#"{"error":"Reply rejected"}"#.utf8))
        }
        defer { server.end() }
        var announcements: [String] = []
        let cards = cards { announcements.append($0) }
        let b = server.inbox("b")
        let store = server.catalog.channel(id: "b")
        await cards.send("Near the entrance", to: try #require(b.messages.last), in: b, on: server.catalog)

        try await eventually { store.sending.map(\.state) == [.notSent] }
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
        cards.reply(in: server.inbox("a"), on: server.catalog)
        draft.append("Beside the desks")
        if leaves { cards.leave() } else { cards.cancel() }
        #expect(cards.replying == nil && cards.typedReply == nil)
        #expect(draft.text == (leaves ? "An earlier draft\n\nBeside the desks" : "An earlier draft"))
        #expect(server.outbox.messages(in: "a", on: server.catalog.api.baseURL).isEmpty && server.posts.isEmpty)
    }

    private func cards(announce: @escaping @MainActor (String) -> Void = { _ in }) -> InboxCards {
        let draft = draft
        return InboxCards(draft: { _ in draft }, animate: beats.animate, announce: announce)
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

    /// A channel's inbox, as the Inbox page shows it.
    func inbox(_ channelID: String) -> InboxCards.Inbox {
        let channel = catalog.channels.first { $0.id == channelID }!
        return InboxCards.Inbox(target: target(channelID), channel: channel,
                                agents: ChannelListing(catalog: catalog, openChannelIDs: []).agents(channel))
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
