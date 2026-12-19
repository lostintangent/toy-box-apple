import Foundation
import Testing
@testable import ToyBoxClient
import ToyBoxKit

@MainActor
struct ChannelWidgetTapsTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "widget-taps-\(UUID().uuidString)")
    let tapped = Date(timeIntervalSince1970: 1_000)

    @Test func aButtonSaysSentForThreeSecondsNotSentWhileItsMessageWaitsAndIsReadyOtherwise() {
        let sent = ChannelWidget.Button.Tap(message: UUID(), sentAt: tapped)
        let until = tapped.addingTimeInterval(3)
        #expect(sent.state(at: tapped.addingTimeInterval(2.9), isWaiting: false) == .sent(until: until))
        #expect(sent.state(at: until, isWaiting: false) == .ready, "Then the lead's label is back, to ask again")
        let waiting = ChannelWidget.Button.Tap(message: UUID())
        #expect(waiting.state(at: tapped, isWaiting: true) == .notSent)
        #expect(waiting.state(at: tapped, isWaiting: false) == .ready,
                "A waiting message deleted in the app never leaves the button stuck on Not sent")
    }

    @Test func aTapLeftWaitingIsSentOnceTheAppSendsItAndEverySizeOfItsButtonAgrees() throws {
        let outbox = folder.appending(path: "Sending")
        let taps = ChannelWidgetTaps(folder: folder.appending(path: "Widget taps"), outbox: outbox)
        let server = try #require(URL(string: "https://Mac-Mini.example:3100"))
        let file = ChannelWidgetFile(server: server, channelID: "shipping", channelName: "Shipping",
                                     artifactID: "Shipping.widget", title: "Shipping",
                                     url: server.appending(path: "api/serve/a/Shipping.widget"))
        let button = ChannelWidget.Button(title: "What's next?", send: "What's next?")
        #expect(taps.state(of: button, in: file, at: tapped) == .ready, "A button nobody tapped sends")

        let message = ChannelOutbox.Message(id: UUID(), server: ChannelTarget.normalizedServer(server), channelID: "shipping",
                                            text: "What's next?", attachments: [], request: nil, sentAt: tapped, state: .sending)
        try FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
        try JSONEncoder().encode(message).write(to: outbox.appending(path: message.id.uuidString + ".json"))
        taps.record(.init(message: message.id), sending: " What's next? ", to: "shipping", on: server)
        #expect(taps.state(of: button, in: file, at: tapped) == .notSent,
                "Its message waits, trimmed and on its normalized server, as the outbox keeps it")

        let other = ChannelOutbox.Message(id: UUID(), server: message.server, channelID: "shipping", text: "What's next?",
                                          attachments: [], request: nil, sentAt: tapped, state: .sending)
        #expect(!taps.sent(other), "Another message with the same words isn't this tap's")
        try FileManager.default.removeItem(at: outbox.appending(path: message.id.uuidString + ".json"))
        #expect(taps.sent(message, at: tapped.addingTimeInterval(5)))
        #expect(taps.state(of: button, in: file, at: tapped.addingTimeInterval(6)) == .sent(until: tapped.addingTimeInterval(8)),
                "Sent counts from when the app sent it, not from the tap")
        #expect(!taps.sent(message), "Sent once is enough")
    }
}
