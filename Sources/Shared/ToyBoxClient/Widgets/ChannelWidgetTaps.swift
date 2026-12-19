import CryptoKit
import Foundation
import ToyBoxKit

/// Each widget button's last tap, saved in `folder` beside the outbox's own `outbox` folder, where
/// the widget, its button and the app all reach them. A button is known by its server, channel and the
/// message it sends, so the same button agrees in every size and every widget that has it.
public struct ChannelWidgetTaps: Sendable {
    private let folder: URL
    private let outbox: URL

    public init(folder: URL, outbox: URL) {
        self.folder = folder
        self.outbox = outbox
    }

    /// How `button`'s last tap in `file`'s channel went, at `date`.
    public func state(of button: ChannelWidget.Button, in file: ChannelWidgetFile, at date: Date) -> ChannelWidget.Button.Tap.State {
        guard let tap = tap(at: Self.file(server: file.server.absoluteString, channelID: file.channelID, text: button.send, in: folder))
        else { return .ready }
        return tap.state(at: date, isWaiting: ChannelOutbox.holds(tap.message, in: outbox))
    }

    /// Keeps `tap` as the last one of the button that sends `text` to `channelID` on `server`.
    public func record(_ tap: ChannelWidget.Button.Tap, sending text: String, to channelID: String, on server: URL) {
        save(tap, to: Self.file(server: server.absoluteString, channelID: channelID, text: text, in: folder))
    }

    /// Marks the tap that made `message`, if it's still its button's last, as taken by the server at
    /// `date`. True when it was waiting, so the widget has something new to show.
    @discardableResult
    public func sent(_ message: ChannelOutbox.Message, at date: Date = .now) -> Bool {
        let file = Self.file(server: message.server, channelID: message.channelID, text: message.text, in: folder)
        guard var tap = tap(at: file), tap.message == message.id, tap.sentAt == nil else { return false }
        tap.sentAt = date
        save(tap, to: file)
        return true
    }

    /// The outbox sends a message trimmed and its server normalized, so the button's key is too.
    private static func file(server: String, channelID: String, text: String, in folder: URL) -> URL {
        let key = [ChannelTarget.normalizedServer(server) ?? server, channelID,
                   text.trimmingCharacters(in: .whitespacesAndNewlines)]
            .joined(separator: "\n")
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name + ".json")
    }

    private func tap(at file: URL) -> ChannelWidget.Button.Tap? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ChannelWidget.Button.Tap.self, from: $0) }
    }

    private func save(_ tap: ChannelWidget.Button.Tap, to file: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(tap).write(to: file, options: .atomic)
    }
}
