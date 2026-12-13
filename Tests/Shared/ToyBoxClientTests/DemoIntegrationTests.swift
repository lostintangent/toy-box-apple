import ToyBoxKit
import Foundation
import Testing
@testable import ToyBoxClient

// One demo serves every test, and several post to studio-demo and wait for their own echo.
@Suite(.serialized)
struct DemoIntegrationTests {
    static var demoURL: String? { ProcessInfo.processInfo.environment["TOY_BOX_DEMO_URL"] }

    @Test(.enabled(if: demoURL != nil))
    func modelCatalogEnablesTheConfiguredChoice() async throws {
        let api = try ChannelAPI(serverURL: #require(Self.demoURL))
        let models = try await api.models()
        let catalog = try await api.catalog()
        let channel = try #require(catalog.channels.first)
        let selection = ChannelModelSelection(model: channel.model, catalog: models)
        #expect(selection.isEnabled)
        #expect(selection.selected?.id == channel.model.name)
        #expect(selection.selected?.provider == channel.model.provider)
    }

    @Test(.enabled(if: demoURL != nil), .timeLimit(.minutes(1)))
    @MainActor func theFirstAddressThatAnswersAsToyBoxConnects() async throws {
        let demo = try #require(Self.demoURL)
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let servers = ChannelServers(nil, savingTo: defaults, outbox: ChannelOutbox(folder: folder),
                                     connections: ChannelConnections(), isActive: false, streamsInBackground: false)
        // Nothing listens on port 1, a silent port accepts and never answers, and a channel's own
        // path answers, but not as Toy Box.
        let silent = try SilentPort()
        defer { silent.close() }
        let notToyBox = demo + "/api/v1/channels/studio-demo"
        let started = ContinuousClock.now
        let connected = await servers.connectFirst(of: ["http://127.0.0.1:1", silent.address, notToyBox, demo])
        #expect(ContinuousClock.now - started < .seconds(5), "A silent port gets 2 s, not URLSession's minute")
        #expect(connected?.api.baseURL == (try ChannelAPI(serverURL: demo)).baseURL)
        #expect(servers.catalogs.count == 1 && ChannelServers.saved(in: defaults) == connected?.api.baseURL.absoluteString)
        #expect(await servers.connectFirst(of: ["http://127.0.0.1:1"]) == nil)
    }

    @Test(.enabled(if: demoURL != nil))
    func theDemoFilesAPinnedAndAnArchivedChannelAndRefilesOneWithoutMovingIt() async throws {
        let api = try ChannelAPI(serverURL: #require(Self.demoURL))
        try #require(api.baseURL.port != 3100 && ["localhost", "127.0.0.1"].contains(api.baseURL.host))
        let channels = try await api.catalog().channels
        #expect(channels.contains { $0.group == .pinned })
        let archived = try #require(channels.first { $0.group == .archived })
        #expect(try await api.editChannel(id: archived.id, changes: .init(group: .clear)).group == nil)
        #expect(try await api.catalog().channels.first { $0.id == archived.id }?.group == nil)
        let refiled = try await api.editChannel(id: archived.id, changes: .init(group: .set(.archived)))
        #expect(refiled.group == .archived && refiled.updatedAt == archived.updatedAt)
    }

    @Test(.enabled(if: demoURL != nil), .timeLimit(.minutes(1)))
    func aCreatedChannelOpensEmptyAndTakesAMemberWithTheServersEvents() async throws {
        let api = try ChannelAPI(serverURL: #require(Self.demoURL))
        try #require(api.baseURL.port != 3100 && ["localhost", "127.0.0.1"].contains(api.baseURL.host))
        var catalog = api.subscribeToCatalog().makeAsyncIterator()
        guard case .event(.snapshot(let before)) = try await catalog.next() else {
            Issue.record("The catalog stream opens with a snapshot")
            return
        }
        let model = try #require(before.channels.first?.model)
        let created = try await api.createChannel(.init(name: " Launch site ", purpose: "Ship it.", model: model))
        #expect(created.name == "Launch site" && created.latestSequence == 0 && created.group == nil)
        var listed: Channel?
        while listed == nil, let item = try await catalog.next() {
            if case .event(.channelUpserted(let channel, _)) = item, channel.id == created.id { listed = channel }
        }
        #expect(listed == created)

        var channel = api.subscribe(channelId: created.id).makeAsyncIterator()
        guard case .snapshot(let opened) = try await channel.next() else {
            Issue.record("The new channel's stream opens with a snapshot")
            return
        }
        #expect(opened.channel.purpose == "Ship it." && opened.members.isEmpty && opened.messages.isEmpty)
        let member = try await api.createMember(channelId: created.id, input: .init(name: "Nova"))
        #expect(member.channelId == created.id && member.model == model, "The workspace's default model")
        guard case .change(.message(let joined), _) = try await channel.next() else {
            Issue.record("The join comes back as a message event")
            return
        }
        #expect(joined.system?.type == "member_joined" && joined.system?.member == member)
        var added: ChannelAgent?
        while added == nil, let item = try await catalog.next() {
            if case .event(.memberUpserted(let agent)) = item { added = agent }
        }
        #expect(added == member)
        await #expect(throws: ChannelAPIError.http(status: 422, message: "Nova already uses the @nova mention.")) {
            try await api.createMember(channelId: created.id, input: .init(name: "nova"))
        }
    }

    @Test(.enabled(if: demoURL != nil))
    func aPictureSentToAnyChannelLoadsAtTheLinkItEchoes() async throws {
        let api = try ChannelAPI(serverURL: #require(Self.demoURL))
        try #require(api.baseURL.port != 3100 && ["localhost", "127.0.0.1"].contains(api.baseURL.host))
        let channels = try await api.catalog().channels
        let main = try #require(channels.first { $0.id == "studio-demo" })
        let pinned = try #require(channels.first { $0.group == .pinned })
        let created = try await api.createChannel(.init(name: "Darkroom", model: main.model))
        for channel in [main, pinned, created] {
            let picture = Data(channel.id.utf8)
            let sent = try await api.post(channelId: channel.id, content: "", attachments: [
                ChannelAttachment(mimeType: "image/png", base64: picture.base64EncodedString()),
            ])
            let link = try #require(sent.attachments?.first?.url.flatMap(api.resourceURL))
            let (data, response) = try await api.session.data(from: link)
            #expect((response as? HTTPURLResponse)?.statusCode == 200 && data == picture, "\(channel.id)")
        }
    }

    @Test(.enabled(if: demoURL != nil), .timeLimit(.minutes(1)))
    func requestsStayOpenUntilOneReplySettlesThemAllAndOnlyWordsForYouReachTheInbox() async throws {
        let api = try ChannelAPI(serverURL: #require(Self.demoURL))
        try #require(api.baseURL.port != 3100 && ["localhost", "127.0.0.1"].contains(api.baseURL.host))
        func lead(_ content: String, request: Bool = false) async throws -> ChannelMessage {
            var post = URLRequest(url: api.baseURL.appending(path: "demo/lead"))
            post.httpMethod = "POST"
            post.setValue("application/json", forHTTPHeaderField: "Content-Type")
            post.httpBody = try JSONEncoder().encode(["content": JSONValue.string(content), "request": .bool(request)])
            return try JSONDecoder().decode(ChannelMessage.self, from: try await api.session.data(for: post).0)
        }
        var catalog = api.subscribeToCatalog().makeAsyncIterator()
        guard case .event(.snapshot(let opened)) = try await catalog.next() else {
            Issue.record("The catalog stream opens with a snapshot")
            return
        }
        let before = try #require(opened.channels.first { $0.id == "studio-demo" })
        let first = try await lead("Which palette should the signage use?", request: true)
        let second = try await lead("And which typeface?", request: true)
        _ = try await lead("@ada, check the signage proofs.")
        let credit = try await lead("The proofs are in, thanks to @ada.")
        var inbox: [ChannelMessage]?
        while inbox?.last?.id != credit.id, let item = try await catalog.next() {
            if case .event(.channelUpserted(let channel, let next?)) = item, channel.id == "studio-demo" { inbox = next }
        }
        let listed = try #require(inbox)
        #expect(listed.filter { $0.request == true }.map(\.id) == before.requests.map(\.id) + [first.id, second.id])
        #expect(listed.last?.id == credit.id && !listed.contains { $0.text.hasPrefix("@ada") }, "A handoff stays out")

        var channel = api.subscribe(channelId: "studio-demo").makeAsyncIterator()
        guard case .snapshot(var state) = try await channel.next() else {
            Issue.record("The channel's stream opens with a snapshot")
            return
        }
        #expect(state.channel.requestSequence == second.sequence)
        _ = try await api.post(channelId: "studio-demo", content: "Blue, and Inter.")
        while state.channel.requestSequence != nil, let event = try await channel.next() {
            state = state.applying(event)
        }
        #expect(state.channel.requestSequence == nil, "One reply settles every open request")
        while inbox?.contains(where: { $0.request == true }) != false, let item = try await catalog.next() {
            if case .event(.channelUpserted(let channel, let next?)) = item, channel.id == "studio-demo" { inbox = next }
        }
        #expect(inbox == [], "Replying reads the channel through itself, so nothing waits")
    }

    @Test(.enabled(if: demoURL != nil))
    func catalogSnapshotPostRepeatReadAndResume() async throws {
        let api = try ChannelAPI(serverURL: #require(Self.demoURL))
        // Any loopback demo, including one on its own TOY_BOX_DEMO_PORT, but never the live server.
        try #require(api.baseURL.port != 3100 && ["localhost", "127.0.0.1"].contains(api.baseURL.host))
        let catalog = try await api.catalog()
        let channel = try #require(catalog.channels.first)
        #expect(channel.id == "studio-demo")
        #expect(catalog.working.sorted() == ["ada-engineer", "iris-systems", "moss-reviewer", "pixel-designer"])
        let stream = api.subscribe(channelId: channel.id)
        var iterator = stream.makeAsyncIterator()
        guard case .snapshot(let snapshot) = try await iterator.next() else {
            Issue.record("The stream opens with a snapshot")
            return
        }
        #expect(snapshot.members.count == 8)
        let id = UUID().uuidString
        let posted = try await api.post(channelId: channel.id, id: id, content: "Mac client fixture integration")
        #expect(posted.id == id)
        #expect(posted.sender == .user)
        guard case .change(.message(let echo), let revision) = try await iterator.next() else {
            Issue.record("The post comes back as a message event")
            return
        }
        #expect(echo.id == id)
        let repeated = try await api.post(channelId: channel.id, id: id, content: "Not duplicated")
        #expect(repeated == posted)
        let listed = try await api.catalog().channels.first { $0.id == channel.id }
        #expect(listed?.seenThrough == posted.sequence, "Posting reads the channel through the message")
        let seen = try await api.markRead(channelId: channel.id, sequence: posted.sequence)
        #expect(seen == posted.sequence)
        let resumedStream = api.subscribe(channelId: channel.id, after: revision)
        var resumed = resumedStream.makeAsyncIterator()
        #expect(try await resumed.next() == .resumed, "A read that changes nothing publishes no event")

        #expect(snapshot.bookmarks == [9, 15])
        try await api.bookmark(channelId: channel.id, sequence: 12, bookmarked: true)
        try await api.bookmark(channelId: channel.id, sequence: 12, bookmarked: true)
        try await api.bookmark(channelId: channel.id, sequence: 12, bookmarked: false)
        await #expect(throws: ChannelAPIError.http(status: 422, message: "Bookmark a user or agent message in this Channel.")) {
            try await api.bookmark(channelId: channel.id, sequence: 1, bookmarked: true)
        }
        var bookmarks: [[Int]] = []
        while bookmarks.count < 2, let event = try await iterator.next() {
            if case .change(.bookmarks(let sequences), _) = event { bookmarks.append(sequences) }
        }
        #expect(bookmarks == [[9, 12, 15], [9, 15]])
    }
}

/// A port that accepts connections and never answers: the kernel completes each handshake into the
/// listen queue, and nothing ever reads it.
private struct SilentPort {
    let descriptor: Int32
    let address: String

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var bound = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                                sin_port: 0, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listening = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 8) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard descriptor >= 0, listening else { throw POSIXError(.EADDRNOTAVAIL) }
        self.descriptor = descriptor
        address = "http://127.0.0.1:\(UInt16(bigEndian: bound.sin_port))"
    }

    func close() { Darwin.close(descriptor) }
}
