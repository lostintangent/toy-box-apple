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
        await Self.send(message, to: channel, on: server, outbox: .mobile(sendsOnce: true))
        return .result()
    }

    /// Makes one attempt through `outbox`, which delivers only for a server whose catalog it has, so this
    /// gives it one. It returns once the server answers, or after 10 seconds without it.
    @MainActor
    static func send(_ message: String, to channel: String, on server: URL, outbox: ChannelOutbox,
                     session: URLSession = .shared) async {
        guard let api = try? ChannelAPI(baseURL: server, session: session) else { return }
        let catalog = ChannelCatalogStore(api: api)
        catalog.outbox = outbox
        await outbox.send(message, to: channel, on: api.baseURL)
        // The outbox holds its catalog weakly, and an optimized build could free it before the send.
        withExtendedLifetime(catalog) {}
    }
}
