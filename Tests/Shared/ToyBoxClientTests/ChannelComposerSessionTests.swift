import ToyBoxKit
import Foundation
import Observation
import Synchronization
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChannelComposerSessionTests {
    @Test func replyInsertsTheHandleOnceAndKeepsTheDraft() throws {
        let draft = ComposerDraft(imageIsReadable: { _ in false })
        draft.text = "Keep these words"
        let store = ChannelStore(id: "test", api: try ChannelAPI(serverURL: "http://localhost:3210"))
        let session = ChannelComposerSession(store: store, draft: draft)
        let agent = ChannelAgent(id: "ada", name: "Ada Lovelace")
        #expect(session.reply(to: agent))
        #expect(draft.text == "@ada-lovelace Keep these words")
        #expect(session.reply(to: agent))
        #expect(draft.text == "@ada-lovelace Keep these words")
    }

    @Test func addingToTheReplyReplacesOnlyItsTrailingWhitespaceSoTheTextViewCanUndoIt() throws {
        let draft = ComposerDraft(imageIsReadable: { _ in false })
        draft.text = "Keep these words \n"
        let store = ChannelStore(id: "test", api: try ChannelAPI(serverURL: "http://localhost:3210"))
        let session = ChannelComposerSession(store: store, draft: draft)
        var edits: [String] = []
        #expect(session.addToReply(" 16 px\n") { range, text in
            edits.append("\(range.location),\(range.length):\(text)")
            return true
        })
        #expect(edits == ["16,2:\n\n16 px"])
        #expect(draft.text == "Keep these words \n", "The text view's edit reaches the draft as typing does")
        #expect(session.addToReply("16 px"))
        #expect(draft.text == "Keep these words\n\n16 px")
        #expect(!session.addToReply(" \n"))
    }

    @Test func aChoiceJoinsTheReplyOnce() throws {
        let draft = ComposerDraft(imageIsReadable: { _ in false })
        let session = ChannelComposerSession(store: ChannelStore(id: "test", api: try ChannelAPI(serverURL: "http://localhost:3210")),
                                             draft: draft)
        #expect(session.addToReply("Inter"))
        #expect(!session.addToReply("Inter"))
        #expect(draft.text == "Inter")
    }

    @Test func aSendHandsTheDraftToTheOutboxAndHoldsEverySessionOnItUntilSavedNotUntilItsRequestEnds() async throws {
        let folder = ChannelOutboxTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let served = ChannelOutboxTests.Served(ChannelOutboxTests.catalog())
        let mock = ChannelOutboxTests.transport(served) { number, request in
            struct Body: Decodable { var id: String }
            let id = try JSONDecoder().decode(Body.self, from: requestBody(request)).id
            var response = try MockResponse.json(ChannelOutboxTests.userMessage(id: id, sequence: number))
            response.keepOpen = true
            return response
        }
        let outbox = ChannelOutbox(folder: folder)
        let catalog = ChannelCatalogStore(api: try mock.api())
        await catalog.refresh()
        catalog.outbox = outbox
        let store = catalog.channel(id: "test")
        store.connect()
        defer { store.disconnect() }
        try await eventually { store.phase.isConnected }
        let posts = "/api/v1/channels/test/messages"

        let draft = ComposerDraft(imageIsReadable: { _ in false })
        let session = ChannelComposerSession(store: store, draft: draft)
        // Like the channel's own composer while its inbox card sends.
        let other = ChannelComposerSession(store: store, draft: draft)
        draft.text = " First "
        let changed = Mutex(false)
        withObservationTracking { _ = other.canSend() } onChange: { changed.withLock { $0 = true } }
        var changedBeforeTaking = true
        let sending = Task.immediate {
            await session.send {
                changedBeforeTaking = changed.withLock { $0 }
                return true
            }
        }
        #expect(!changedBeforeTaking, "Nothing a view reads changes before `takes`, so a card lands in one update")
        #expect(!other.canSend(), "Another session on the draft can't send the words being saved")
        #expect(await sending.value != nil)
        #expect(draft.text.isEmpty)
        try await eventually(observing: mock) { mock.pendingCount(for: posts) == 1 }
        draft.text = "Second"
        #expect(session.canSend() && other.canSend())
        #expect(await other.send() != nil)
        #expect(store.sending.map(\.text) == ["First", "Second"])
        #expect(served.posted.map(\.content) == ["First"])

        mock.finishPendingResponses()
        try await eventually(observing: mock) { served.posted.count == 2 && mock.pendingCount(for: posts) == 1 }
        mock.finishPendingResponses()
        try await eventually { store.sending.isEmpty }
        #expect(served.posted.map(\.content) == ["First", "Second"])
    }
}
