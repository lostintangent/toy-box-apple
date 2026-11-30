import ToyBoxKit
import Foundation
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct BookmarkTests {
    /// The change shows while it's written, and stays until the stream echoes it, in either order.
    @Test func aBookmarkShowsAtOnceAndTheEchoConfirmsIt() async throws {
        let mock = MockTransport { _, _ in MockResponse(status: 204, keepOpen: true) }
        let store = try connectedStore(mock, bookmarks: [])

        let first = Task { await store.setBookmarked(true, sequence: 2) }
        try await eventually(observing: mock) { mock.pendingResponseCount == 1 }
        #expect(store.bookmarks == [2])
        #expect(mock.finishPendingResponses() == 1)
        await first.value
        #expect(store.state?.bookmarks == [2])
        #expect(store.bookmarks == [2])
        _ = try store.apply(.change(.bookmarks([2]), revision: 11))
        #expect(store.bookmarks == [2])

        let second = Task { await store.setBookmarked(true, sequence: 3) }
        try await eventually(observing: mock) { mock.pendingResponseCount == 1 }
        _ = try store.apply(.change(.bookmarks([2, 3]), revision: 12))
        #expect(mock.finishPendingResponses() == 1)
        await second.value
        #expect(store.bookmarks == [2, 3])

        // Another device clears them, and nothing local holds either one.
        _ = try store.apply(.change(.bookmarks([]), revision: 13))
        #expect(store.bookmarks == [])
        #expect(mock.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" } == [
            "PUT /api/v1/channels/test/bookmarks/2", "PUT /api/v1/channels/test/bookmarks/3",
        ])
    }

    @Test func aRefusedChangeGoesBack() async throws {
        let mock = MockTransport { _, _ in
            MockResponse(status: 422, body: Data(#"{"error":"Bookmark a user or agent message in this Channel."}"#.utf8))
        }
        let store = try connectedStore(mock, bookmarks: [2])
        await store.setBookmarked(false, sequence: 2)
        #expect(store.bookmarks == [2])
        #expect(mock.requests.count == 1)
    }

    /// Each change goes out at once, and its write's answer settles only that change, so a refused
    /// first bookmark can't clear the same bookmark chosen again after it.
    @Test func aWritesAnswerSettlesOnlyItsOwnChange() async throws {
        let mock = MockTransport { _, count in MockResponse(status: count == 1 ? 500 : 204, keepOpen: count != 2) }
        let store = try connectedStore(mock, bookmarks: [])
        let first = Task { await store.setBookmarked(true, sequence: 2) }
        try await eventually(observing: mock) { mock.pendingResponseCount == 1 }
        await store.setBookmarked(false, sequence: 2)
        let last = Task { await store.setBookmarked(true, sequence: 2) }
        try await eventually(observing: mock) { mock.pendingResponseCount == 2 }
        #expect(mock.requests.map(\.httpMethod) == ["PUT", "DELETE", "PUT"])
        #expect(mock.finishPendingResponses(limit: 1) == 1)
        await first.value
        #expect(store.bookmarks == [2])
        #expect(mock.finishPendingResponses() == 1)
        await last.value
        #expect(store.bookmarks == [2] && store.state?.bookmarks == [2])
    }

    /// A write that lands is what the server has, so it shows once a later change to the message fails.
    @Test func aLandedWriteShowsWhenALaterChangeFails() async throws {
        let mock = MockTransport { _, count in MockResponse(status: count == 1 ? 204 : 500, keepOpen: true) }
        let store = try connectedStore(mock, bookmarks: [])
        let put = Task { await store.setBookmarked(true, sequence: 2) }
        try await eventually(observing: mock) { mock.pendingResponseCount == 1 }
        let delete = Task { await store.setBookmarked(false, sequence: 2) }
        try await eventually(observing: mock) { mock.pendingResponseCount == 2 }
        #expect(mock.finishPendingResponses(limit: 1) == 1)
        await put.value
        #expect(store.bookmarks == [])
        #expect(mock.finishPendingResponses() == 1)
        await delete.value
        #expect(store.bookmarks == [2])
    }

    /// The list follows each change at once, and an entry fills in when its page of history loads.
    @Test func theListShowsChangesAtOnceAndFillsInAsHistoryLoads() async throws {
        let mock = MockTransport { request, _ in
            guard request.url?.path.hasSuffix("/messages") == true else { return MockResponse(status: 204) }
            return try .json(ChannelHistoryPage(revision: 10, messages: (1...4).map { testMessage($0) }))
        }
        let store = ChannelStore(id: "test", api: try mock.api())
        var state = testState(revision: 10, messages: [testMessage(5), testMessage(6, text: "Newest")])
        state.bookmarks = [2, 6]
        _ = try store.apply(.snapshot(state))
        #expect(store.bookmarkList == [.init(sequence: 6, message: store.messages[1]), .init(sequence: 2, message: nil)])

        await store.setBookmarked(true, sequence: 5)
        #expect(store.bookmarkList.map(\.id) == [6, 5, 2])
        let oldest = try #require(store.bookmarkList.last)
        #expect(await store.loadOlder(until: { store.hasLoaded(through: oldest.sequence) }) == nil)
        #expect(store.bookmarkList.map(\.message?.sequence) == [6, 5, 2])
        #expect(store.bookmarkList.map { $0.preview(agents: store.roster) } == ["Newest", "Progress", "Progress"])
    }

    /// A store connected to a channel with messages 1 to 3, as if its stream had just opened.
    private func connectedStore(_ mock: MockTransport, bookmarks: [Int]) throws -> ChannelStore {
        let store = ChannelStore(id: "test", api: try mock.api())
        var state = testState(revision: 10, messages: [testMessage(1), testMessage(2), testMessage(3)])
        state.bookmarks = bookmarks
        _ = try store.apply(.snapshot(state))
        return store
    }
}
