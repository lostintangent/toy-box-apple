import Foundation
import ToyBoxKit

/// The channel each server's key window last showed. A window with nothing chosen opens on it, the
/// way Messages and Mail reopen where you were even when quitting closes their windows.
struct LaunchChannel {
    static let key = "lastChannelByServer"
    var defaults: UserDefaults = .standard

    func channelID(serverURL: String) -> String? { channels[serverURL] }

    /// Which of a server's channels a window opens on: `preferred` while the server lists it, else the
    /// one you were last in there while it lists that, else the top of its list, so it's never empty.
    func channelID(preferring preferred: String? = nil, serverURL: String, in listed: [Channel]) -> String? {
        let candidates = [preferred, channelID(serverURL: serverURL)].compactMap(\.self)
        return candidates.first { id in listed.contains { $0.id == id } } ?? listed.listOrder.first?.id
    }

    func remember(_ channelID: String, serverURL: String) {
        var channels = self.channels
        guard channels[serverURL] != channelID else { return }
        channels[serverURL] = channelID
        defaults.set(channels, forKey: Self.key)
    }

    private var channels: [String: String] {
        defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }
}
