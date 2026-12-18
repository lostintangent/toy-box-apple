import AppIntents
import Foundation
import ToyBoxClient
import ToyBoxKit

/// The App Intents the phone app and its widget share.
public struct ToyBoxMobileIntegrationsPackage: AppIntentsPackage {}

/// A widget button's tap, which sends its message to its channel as the person, at once. It goes
/// through the app group's outbox, so a message the server can't take now waits in its channel for the
/// app to send.
public struct SendToChannelIntent: AppIntent {
    public static let title: LocalizedStringResource = "Send to Channel"
    public static let isDiscoverable = false

    @Parameter(title: "Server")
    public var server: String

    @Parameter(title: "Channel")
    public var channel: String

    @Parameter(title: "Message")
    public var message: String

    public init() {}

    public init(_ button: ChannelWidget.Button, in file: ChannelWidgetFile) {
        server = file.server.absoluteString
        channel = file.channelID
        message = button.send
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        guard let server = URL(string: server) else { return .result() }
        await ChannelOutbox.mobile(sendsOnce: true).send(message, to: channel, on: server)
        return .result()
    }
}
