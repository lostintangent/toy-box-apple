import AVFoundation
import ToyBoxKit
import Foundation
import Observation
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

/// Journeys through a talk note, from the row's swipe to the row settling, with scripted words, the
/// outbox and beats the test ends.
@Suite(.timeLimit(.minutes(1))) @MainActor
struct TalkRecorderTests {
    let recognizer = ManualDictationRecognizer()
    let beats: CardBeats
    let checks: CardChecks
    let draft = ComposerDraft(imageIsReadable: { _ in false })
    let channels = ["new", "test", "b", "newer", "a"].map {
        Channel(id: $0, name: $0, model: .init(provider: "test", name: "test"), updatedAt: "")
    }

    init() {
        beats = CardBeats()
        checks = CardChecks(animate: beats.animate, pause: beats.pause)
    }

    @Test func aNoteSendsOnlyItsFinishedWordsOnceAndTalkingAgainFromTheCheckKeepsTheCard() async throws {
        let server = try await CardServer.start(channels: ["test"]) { post, number in
            try CardServer.accepted(post, keepOpen: number == 1)
        }
        defer { server.end() }
        let store = server.catalog.channel(id: "test")
        let (target, baseURL) = (server.target, server.catalog.api.baseURL)
        // Another server's channel with the same ID is another row.
        let elsewhere = try #require(ChannelTarget(serverURL: "https://elsewhere.test", channelID: "test"))
        let order = [elsewhere] + ["a", "test", "b"].map(target)
        draft.text = "My own draft"
        var announcements: [String] = []
        let recorder = try await start(on: store, order: order) { announcements.append($0) }
        defer { recorder.deactivate() }
        #expect(recorder.isLifted && recorder.hidesTrailingColumn)
        #expect(recorder.timeSlot == .counter)
        #expect(recorder.ordered(channels, on: baseURL).map(\.id) == ["a", "test", "b", "new", "newer"],
                "Activity can't move rows beneath the card, and new channels follow in server order")
        #expect(recorder.hiddenLines == Set(["a", "test", "b"].map(target)),
                "The lines above and below the held row and under the next row hide, so the card never crosses one")

        recognizer.send("Put the library", isFinal: true)
        recognizer.send("beside", isFinal: false)
        #expect(recorder.finalizedWords == "Put the library")
        #expect(recorder.tentativeWords == " beside")
        recognizer.finalWords = [("beside the desks", true)]
        var savedAsItLanded: [Int] = []
        beats.played = { motion in
            if motion == .open && recorder.phase == .sent { savedAsItLanded.append(server.savedCount) }
        }
        await recorder.send()
        beats.played = { _ in }
        #expect(savedAsItLanded == [0], "The card lands as the outbox takes the note, before it's saved")
        #expect(server.outbox.messages(in: "test", on: server.catalog.api.baseURL).map(\.text) == ["Put the library beside the desks"],
                "Plain words go to the outbox with no mention")
        #expect(recorder.phase == .sent && !recorder.isLifted && recorder.hidesTrailingColumn,
                "The card closes as soon as the outbox has the note, while it's still sending")
        #expect(beats.motions.last == .open && recorder.hiddenLines.isEmpty,
                "The card closes with Cancel's spring, and the lines return as it starts shrinking")
        #expect(recorder.timeSlot == nil, "The counter gives way to the row's own time, as on Cancel")
        #expect(recorder.isChecked)
        #expect(announcements == ["Sent to Lead in Studio"])
        #expect(draft.text == "My own draft")
        try await eventually(observing: server.mock) { server.mock.pendingResponseCount == 1 }
        server.mock.finishPendingResponses()

        try await beats.end(.seconds(0.45))
        try await eventually { recorder.phase == .landed }
        #expect(!recorder.hidesTrailingColumn)
        recorder.start(store, name: "Studio", order: order)
        #expect(recorder.phase == .recording)
        #expect(recorder.target == target("test") && checks[target("test")] == nil,
                "The row stays held, so its card stays up and the check swaps straight to the mic")
        #expect(recorder.finalizedWords.isEmpty)
        #expect(recorder.hiddenLines == Set(["a", "test", "b"].map(target)))
        try await eventually { beats.waiting.isEmpty }

        try await eventually { recorder.isListening }
        recognizer.send("And a lamp", isFinal: true)
        await recorder.send()
        try await beats.end(.seconds(0.45))
        try await eventually { recorder.phase == .landed }
        try await beats.end(.seconds(2.45))
        try await eventually { checks[target("test")] == .settling }
        #expect(!recorder.isChecked, "The check settles two seconds after the card lands")
        #expect(recorder.ordered(channels, on: baseURL).map(\.id) == ["a", "test", "b", "new", "newer"])
        try await beats.end(.seconds(0.45))
        try await eventually { recorder.phase == nil }
        #expect(recorder.target == nil)
        #expect(recorder.ordered(channels, on: baseURL).map(\.id) == channels.map(\.id), "Settling lets the row go")
        #expect(beats.motions == [.open, .open, .settle, .open, .open, .settle, .settle])
        #expect(announcements.count == 2)
        try await eventually { server.outbox.messages(in: "test", on: server.catalog.api.baseURL).isEmpty }
        #expect(server.posts.map(\.content) == ["Put the library beside the desks", "And a lamp"])
        #expect(Set(server.posts.map(\.id)).count == 2, "Each note is its own message")
    }

    @Test func aNoteThatEndsNotSentWaitsInItsChannelWithRetry() async throws {
        let server = try await CardServer.start(channels: ["test"]) { _, _ in
            MockResponse(status: 422, body: Data(#"{"error":"Reply rejected"}"#.utf8))
        }
        defer { server.end() }
        let store = server.catalog.channel(id: "test")
        var announcements: [String] = []
        let recorder = try await start(on: store, order: ["test", "a"].map(server.target)) { announcements.append($0) }
        defer { recorder.deactivate() }
        recognizer.send("Keep a reading nook", isFinal: true)
        await recorder.send()
        #expect(recorder.phase == .sent && recorder.isChecked && !recorder.isLifted)
        try await eventually { store.sending.map(\.state) == [.notSent] }
        #expect(recorder.phase == .sent && announcements == ["Sent to Lead in Studio"],
                "The card has closed, and the note waits in its channel with Retry")
        #expect(draft.text.isEmpty, "The note stays in the outbox, not the draft")
    }

    @Test(arguments: [false, true])
    func sendTurnsOnWithAGuessAndPostsOnlyWhatFinalizes(finalizes: Bool) async throws {
        let server = try await CardServer.start(channels: ["test"]) { post, _ in try CardServer.accepted(post) }
        defer { server.end() }
        let store = server.catalog.channel(id: "test")
        let recorder = try await start(on: store)
        defer { recorder.deactivate() }
        #expect(!recorder.canSend)
        recognizer.send("Move the lamp", isFinal: false)
        #expect(recorder.finalizedWords.isEmpty && recorder.canSend, "Send turns on with the first gray word")
        recognizer.finalWords = [(finalizes ? "Move the lamp" : "", true)]
        await recorder.send()
        if finalizes {
            #expect(recorder.phase == .sent)
            #expect(server.outbox.messages(in: "test", on: server.catalog.api.baseURL).map(\.text) == ["Move the lamp"])
        } else {
            #expect(recorder.phase == .recording && recorder.isLifted && recorder.canResume && !recorder.canSend,
                    "With no word finalized the card stays open, paused")
            #expect(server.posts.isEmpty && server.outbox.messages(in: "test", on: server.catalog.api.baseURL).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func endingANoteNeverPostsAndOnlyLeavingKeepsItsWords(leaves: Bool) async throws {
        let server = try await CardServer.start(channels: ["test"]) { _, _ in
            Issue.record("Ending a note must not post")
            return MockResponse(status: 500)
        }
        defer { server.end() }
        let store = server.catalog.channel(id: "test")
        draft.text = "An earlier draft"
        let recorder = try await start(on: store)
        defer { recorder.deactivate() }
        recognizer.send("Put the library", isFinal: true)
        recognizer.send("by the desks", isFinal: false)
        try await eventually { recorder.listeningSince != nil }
        let shown = recorder.elapsed(at: .now)
        if leaves { recorder.leave() } else { recorder.cancel() }
        #expect(!recorder.isLifted)
        if !leaves {
            let counter = recorder.elapsed(at: .now + 60)
            #expect(counter >= shown && counter > 0 && counter < 60, "Cancel's counter keeps its last time while it leaves")
        }
        #expect(recognizer.isCancelled)
        let kept = leaves ? "An earlier draft\n\nPut the library by the desks" : "An earlier draft"
        #expect(draft.text == kept)
        recognizer.send("Late words", isFinal: true)
        #expect(draft.text == kept)
        #expect(server.posts.isEmpty && server.outbox.messages(in: "test", on: server.catalog.api.baseURL).isEmpty)
    }

    @Test func leavingWhileSendWaitsKeepsTheNoteInTheDraftAndTheNextNoteSendsOnlyItself() async throws {
        let server = try await CardServer.start(channels: ["test"]) { post, _ in try CardServer.accepted(post) }
        defer { server.end() }
        let store = server.catalog.channel(id: "test")
        draft.text = "An earlier draft"
        let (left, next) = (LingeringRecognizer(), LingeringRecognizer())
        let recorder = try await start(on: store, recognizers: [left, next])
        defer { recorder.deactivate() }
        left.send("Put the library", isFinal: true)
        left.send("by the desks", isFinal: false)
        let leftSend = Task { await recorder.send() }
        try await eventually { recorder.phase == .sending }
        recorder.leave()
        let kept = "An earlier draft\n\nPut the library by the desks"
        #expect(!recorder.isLifted && draft.text == kept, "Leaving keeps every shown word in the draft, unsent")

        recorder.start(store, name: "Studio")
        try await eventually { recorder.isListening }
        next.send("And a lamp", isFinal: true)
        next.finalWords = [("by the window", true)]
        let nextSend = Task { await recorder.send() }
        try await eventually { recorder.phase == .sending }
        left.end()
        await leftSend.value
        #expect(recorder.phase == .sending, "The left note's Send leaves the next note's alone")
        next.end()
        await nextSend.value
        try await eventually { server.outbox.messages(in: "test", on: server.catalog.api.baseURL).isEmpty }
        #expect(server.posts.map(\.content) == ["And a lamp by the window"])
        #expect(draft.text == kept)
    }

    @Test func theCardStaysOnItsRowAndGrowsUpOnlyOnceItsBottomMeetsTheRooms() {
        let room = CGRect(x: 0, y: 8, width: 390, height: 600)
        let middle = CardPlacement(row: CGRect(x: 0, y: 200, width: 390, height: 72), room: room)
        #expect([72, 190, 330].map(middle.top(height:)) == [200, 200, 200], "A row with room below never moves")

        let bottom = CardPlacement(row: CGRect(x: 0, y: 500, width: 390, height: 72), room: room)
        #expect(bottom.top(height: 108) == 500, "The card stays on its row while it fits below")
        #expect(bottom.top(height: 190) == 418, "Then it holds its bottom on the room's and grows up")
        #expect(bottom.top(height: 330) == 278)
        #expect(bottom.top(height: 700) == 8, "It never rises past the room's top")

        let scrolledUnder = CardPlacement(row: CGRect(x: 0, y: 0, width: 390, height: 72), room: room)
        #expect(scrolledUnder.top(height: 700) == 0, "A row under the room's top is never pushed down")
    }

    /// Opens the recorder on the store's row, as the swipe does, once it's listening.
    /// Each note listens through the next of `recognizers`, or the shared one once they run out.
    private func start(on store: ChannelStore, order: [ChannelTarget] = [], recognizers: [LingeringRecognizer] = [],
                       announce: @escaping @MainActor (String) -> Void = { _ in }) async throws -> TalkRecorder {
        var system = DictationSystem.scripted()
        var recognizers = recognizers
        system.makeRecognizer = { [recognizer] _, _, _ in recognizers.isEmpty ? recognizer as any DictationRecognizing : recognizers.removeFirst() }
        // A last pass ends when the test ends it, never on the clock.
        system.finalizeTimeout = .seconds(50)
        system.refreshNotifications = []
        let draft = draft
        let recorder = TalkRecorder(system: system, checks: checks, draft: { _ in draft }, announce: announce)
        await recorder.dictation.refreshLanguageSupport()
        recorder.start(store, name: "Studio", order: order)
        try await eventually { recorder.isListening }
        return recorder
    }
}

/// A transcriber whose last pass ends only when the test ends it, even after Cancel, as a slow one's can.
@MainActor private final class LingeringRecognizer: DictationRecognizing {
    var finalWords: [(String, Bool)] = []
    private var onResult: (@MainActor (String, Bool) -> Void)?
    private var finishing: CheckedContinuation<Void, Never>?
    private var isEnded = false

    func start(onListening: @escaping @MainActor () -> Void,
               onResult: @escaping @MainActor (String, Bool) -> Void,
               onLevel: @escaping @MainActor @Sendable (Double) -> Void,
               onInterruption: @escaping @MainActor @Sendable () -> Void,
               onFailure: @escaping @MainActor (any Error) -> Void) async throws {
        self.onResult = onResult
        onListening()
    }

    func send(_ text: String, isFinal: Bool) { onResult?(text, isFinal) }

    func finish() async throws {
        if !isEnded { await withCheckedContinuation { finishing = $0 } }
        for (text, isFinal) in finalWords { onResult?(text, isFinal) }
    }

    func cancel() {}

    /// Ends the last pass, now or as soon as it starts, delivering `finalWords`.
    func end() {
        isEnded = true
        finishing?.resume()
        finishing = nil
    }
}

/// Holds each pause in a card's motion until the test ends it, and each beat's motion playing until the
/// test finishes it, and logs each beat's motion.
@MainActor @Observable final class CardBeats {
    private(set) var waiting: [Duration] = []
    private(set) var motions: [CardMotion] = []
    @ObservationIgnored private var held: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    @ObservationIgnored private var playing: [(motion: CardMotion, completion: @MainActor () -> Void)] = []
    /// Runs as each beat starts, after its change.
    @ObservationIgnored var played: @MainActor (CardMotion) -> Void = { _ in }

    func animate(_ motion: CardMotion, _ change: () -> Void, completion: @escaping @MainActor () -> Void) {
        change()
        motions.append(motion)
        playing.append((motion, completion))
        played(motion)
    }

    /// Finishes the earliest beat of `motion` still playing, as its animation ending would.
    func finish(_ motion: CardMotion) {
        guard let index = playing.firstIndex(where: { $0.motion == motion }) else {
            Issue.record("No \(motion) beat is playing")
            return
        }
        playing.remove(at: index).completion()
    }

    func pause(_ duration: Duration) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                held.append((id, continuation))
                waiting.append(duration)
            }
        } onCancel: {
            Task { @MainActor in self.end(id) }
        }
    }

    /// Waits until a pause of `duration` is waiting, then ends the earliest one.
    func end(_ duration: Duration) async throws {
        try await eventually { waiting.contains(duration) }
        end(held[waiting.firstIndex(of: duration)!].id)
    }

    private func end(_ id: UUID) {
        guard let index = held.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index)
        held.remove(at: index).continuation.resume()
    }
}
