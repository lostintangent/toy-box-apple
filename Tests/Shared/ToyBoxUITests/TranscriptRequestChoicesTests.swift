import AVFoundation
@testable import ToyBoxClient
import ToyBoxKit
import Testing
import SwiftUI
import ToyBoxUI
import ToyBoxTesting

/// Both apps show a request's suggested replies through this, so it decides for the Mac and the phone.
struct TranscriptRequestChoicesTests {
    private let replies = ["Ship it", "Hold for now", String(repeating: "x", count: 80)]

    @Test(arguments: [true, false])
    func aPendingRequestOffersItsRepliesInTheLeadsOrderOnItsOwnEntry(isConnected: Bool) throws {
        let choices = try #require(TranscriptRequestChoices(request: request(replies: replies), isConnected: isConnected))
        #expect(choices.labels(for: 15) == replies)
        #expect(choices.labels(for: 14).isEmpty)
        // Choices wait for the connection to send.
        #expect(choices.canSend == isConnected)
    }

    @Test func noRequestOrNoValidRepliesOffersNothing() {
        #expect(TranscriptRequestChoices(request: nil, isConnected: true) == nil)
        #expect(TranscriptRequestChoices(request: request(replies: nil), isConnected: true) == nil)
        #expect(TranscriptRequestChoices(request: request(replies: ["Only one"]), isConnected: true) == nil)
    }

    @Test @MainActor func withSeveralRequestsOpenEachOffersItsChoicesAndATapAddsToTheReply() throws {
        let store = ChannelStore(id: "test", api: try MockTransport { _, _ in .init() }.api())
        let older = request(replies: ["Left", "Right"], sequence: 14)
        _ = try store.apply(.snapshot(ChannelState(revision: 1, channel: testState().channel, lead: .lead(id: "channel"),
                                                   messages: [older, request(replies: replies)],
                                                   requests: [older, request(replies: replies)])))
        let choices = try #require(TranscriptRequestChoices(store: store, isConnected: true))
        #expect(choices.labels(for: 14) == ["Left", "Right"])
        #expect(choices.labels(for: 15) == replies)
        #expect(!choices.sends)

        let interaction = ChannelInteraction()
        interaction.choose("Left", store: store)
        #expect(interaction.replyAddition?.words == "Left")

        _ = try store.apply(.snapshot(ChannelState(revision: 2, channel: testState().channel, lead: .lead(id: "channel"),
                                                   messages: [request(replies: replies)],
                                                   requests: [request(replies: replies)])))
        #expect(try #require(TranscriptRequestChoices(store: store, isConnected: true)).sends)
        let token = interaction.replyAddition?.token
        interaction.choose("Ship it", store: store)
        #expect(interaction.replyAddition?.token == token, "With one request open, a choice sends instead")
    }

    private func request(replies: [String]?, sequence: Int = 15) -> ChannelMessage {
        ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-22T12:00:00Z", sender: .agent("channel"),
                       content: .text("Where should the library go?"), request: true, replies: replies)
    }
}

@MainActor
struct ChoiceFlowLayoutTests {
    @Test func buttonsKeepTheirNaturalWidthsOnOneLineWhenTheyFit() throws {
        // 60 + 6 + 30 + 6 + 50 is 152, so three fit a 152-point line.
        #expect(try height(of: [60, 30, 50], width: 152) == 20)
        let ideal = ImageRenderer(content: ChoiceFlowLayout(spacing: 6) { buttons([60, 30, 50]) })
        ideal.scale = 1
        #expect(try #require(ideal.cgImage).width == 152)
    }

    @Test func aButtonThatDoesNotFitStartsTheNextLine() throws {
        #expect(try height(of: [60, 30, 50], width: 151) == 46)
        #expect(try height(of: [300, 30, 50], width: 320) == 46)
        #expect(try height(of: [300, 300, 30], width: 320) == 72)
    }

    @Test func aLabelWiderThanTheLineWrapsAtFullWidth() throws {
        let long = String(repeating: "Ship the build now ", count: 4)
        let renderer = ImageRenderer(content: ChoiceFlowLayout(spacing: 6) {
            Text(long)
            Text("Reply")
        }.font(.system(size: 13)).frame(width: 200, alignment: .leading))
        renderer.scale = 1
        let lineHeight = try #require(ImageRenderer(content: Text("Yes").font(.system(size: 13))).cgImage).height
        let image = try #require(renderer.cgImage)
        #expect(image.width == 200)
        #expect(image.height > lineHeight * 3)
    }

    @Test func aLongChoiceWrapsInsideItsOwnSmallBorderedButton() throws {
        func height(_ replies: [String]?) throws -> Int {
            let request = ChannelMessage(id: "m1", sequence: 1, timestamp: "2026-10-22T12:00:00Z",
                                         sender: .agent("channel"), content: .text("?"), request: true,
                                         replies: replies)
            let choices = TranscriptRequestChoices(request: request, isConnected: true)
            let renderer = ImageRenderer(content: TranscriptRequestActions(
                spacing: 6, sequence: 1, choices: choices, replyHelp: "", onChoose: { _ in }, onReply: {})
                .controlSize(.small).font(.system(size: 11)).frame(width: 300, alignment: .leading))
            renderer.scale = 1
            return try #require(renderer.cgImage).height
        }
        let line = try height(nil)
        #expect(try height(["Yes", "Not yet"]) == line)
        // The long choice alone on two lines, above a line with Not yet and Reply.
        let long = "Ship the Mac build to GitHub Releases now and post the notes in the team channel"
        #expect(try height([long, "Not yet"]) > line * 2 + 6)
    }

    @Test func aWrappedChoiceFillsTheRowAndAShortOneKeepsItsLabelWidth() throws {
        func width(_ replies: [String]) throws -> Int {
            let request = ChannelMessage(id: "m1", sequence: 1, timestamp: "2026-10-22T12:00:00Z",
                                         sender: .agent("channel"), content: .text("?"), request: true,
                                         replies: replies)
            let choices = TranscriptRequestChoices(request: request, isConnected: true)
            let renderer = ImageRenderer(content: TranscriptRequestActions(
                spacing: 6, sequence: 1, choices: choices, replyHelp: "", onChoose: { _ in }, onReply: {})
                .controlSize(.small).font(.system(size: 11)))
            renderer.proposedSize = ProposedViewSize(width: 300, height: nil)
            renderer.scale = 1
            return try #require(renderer.cgImage).width
        }
        let long = "Ship the Mac build to GitHub Releases now and post the notes in the team channel"
        #expect(try width([long, "Not yet"]) == 300)
        #expect(try width(["Yes", "Not yet"]) < 200)
    }

    private func buttons(_ widths: [CGFloat]) -> some View {
        ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
            Color.clear.frame(width: width, height: 20)
        }
    }

    private func height(of widths: [CGFloat], width: CGFloat) throws -> Int {
        let renderer = ImageRenderer(content: ChoiceFlowLayout(spacing: 6) { buttons(widths) }
            .frame(width: width, alignment: .leading))
        renderer.scale = 1
        return try #require(renderer.cgImage).height
    }
}

/// Read Aloud waits while dictation listens, since the phone would lose its microphone and the Mac would
/// transcribe the reader's voice. Serialized, since every microphone shares the one reader.
@Suite(.serialized) @MainActor struct TranscriptReadAloudTests {
    private final class Source: DictationAudioSource, @unchecked Sendable {
        var fails = false
        func start(format: AVAudioFormat, handler: @escaping @Sendable (DictationAudioEvent) -> Void) throws {
            if fails { throw CancellationError() }
        }
        func stop() {}
    }

    /// Holds a stop in flight, like a microphone whose audio is still winding down on its queue.
    @MainActor private final class StoppingSource: DictationAudioSource {
        private var stopping: CheckedContinuation<Void, Never>?
        var isStopping: Bool { stopping != nil }

        func start(format: AVAudioFormat, handler: @escaping @Sendable (DictationAudioEvent) -> Void) {}
        func stop() async { await withCheckedContinuation { stopping = $0 } }

        func finishStopping() {
            stopping?.resume()
            stopping = nil
        }
    }

    @Test func theMicrophoneHoldsReadAloudOffOnlyWhileItListens() async throws {
        let reader = TranscriptReadAloud.shared
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let source = Source()
        let microphone = TranscriptReadAloud.Microphone(source)
        try await microphone.start(format: format) { _ in }
        #expect(reader.isMicrophoneOpen)
        await microphone.stop()
        #expect(!reader.isMicrophoneOpen)
        source.fails = true
        await #expect(throws: CancellationError.self) { try await microphone.start(format: format) { _ in } }
        #expect(!reader.isMicrophoneOpen)
    }

    @Test func readAloudWaitsUntilEveryMicrophoneHasStopped() async throws {
        let reader = TranscriptReadAloud.shared
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let ending = StoppingSource()
        let first = TranscriptReadAloud.Microphone(ending)
        try await first.start(format: format) { _ in }
        let stopping = Task.immediate { await first.stop() }
        #expect(ending.isStopping)
        #expect(reader.isMicrophoneOpen, "A stop in flight still holds Read Aloud off")
        let second = TranscriptReadAloud.Microphone(Source())
        try await second.start(format: format) { _ in }
        ending.finishStopping()
        await stopping.value
        #expect(reader.isMicrophoneOpen, "One microphone closing doesn't release one that's opening")
        await second.stop()
        #expect(!reader.isMicrophoneOpen)
    }
}
