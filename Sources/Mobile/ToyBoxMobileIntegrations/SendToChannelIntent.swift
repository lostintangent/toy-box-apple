import AppIntents
import Foundation
import ToyBoxClient
import ToyBoxKit

/// The App Intents the phone app and its widget share.
public struct ToyBoxMobileIntegrationsPackage: AppIntentsPackage {}

/// A widget button's tap, which sends its message to its channel as the person, at once. The button is
/// a toggle, which the system turns on, showing Sent, the moment it's tapped, before this runs, so only
/// turning it on sends, and a second tap that turns it off sends nothing. It goes through the app
/// group's outbox, so a message the server can't take now waits in its channel for the app to send, and
/// keeps how it went as the button's last tap, which the widget shows once it redraws.
public struct SendToChannelIntent: SetValueIntent {
    public static let title: LocalizedStringResource = "Send to Channel"
    public static let isDiscoverable = false

    @Parameter(title: "Sent")
    public var value: Bool

    @Parameter(title: "Server")
    public var server: String

    @Parameter(title: "Channel")
    public var channel: String

    @Parameter(title: "Message")
    public var message: String

    public init() {}

    public init(_ button: ChannelWidget.Button, in file: ChannelWidgetFile) {
        value = false
        server = file.server.absoluteString
        channel = file.channelID
        message = button.send
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        guard value, let server = URL(string: server),
              let tap = await Self.send(message, to: channel, on: server, outbox: .mobile(sendsOnce: true)) else {
            return .result()
        }
        try ChannelWidgetTaps.mobile.record(tap, sending: message, to: channel, on: server)
        return .result()
    }

    /// Makes one attempt through `outbox`, which delivers only for a server whose catalog it has, so this
    /// gives it one. It returns once the server answers, or after 10 seconds without it, with how it went.
    @MainActor
    static func send(_ message: String, to channel: String, on server: URL, outbox: ChannelOutbox,
                     session: URLSession = .shared, now: () -> Date = { .now }) async -> ChannelWidget.Button.Tap? {
        guard let api = try? ChannelAPI(baseURL: server, session: session) else { return nil }
        let catalog = ChannelCatalogStore(api: api)
        catalog.outbox = outbox
        let id = await outbox.send(message, to: channel, on: api.baseURL)
        // The outbox holds its catalog weakly, and an optimized build could free it before the send.
        withExtendedLifetime(catalog) {}
        let isWaiting = outbox.messages(in: channel, on: api.baseURL).contains { $0.id == id }
        return ChannelWidget.Button.Tap(message: id, sentAt: isWaiting ? nil : now())
    }
}
