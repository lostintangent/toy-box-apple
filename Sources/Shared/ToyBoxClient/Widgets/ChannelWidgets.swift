import Foundation
import ToyBoxKit

/// Every `.widget` file the app has seen in a channel, on every server, newest first, saved in `folder`
/// where the Home Screen's Toy Box widget lists them. A channel's artifacts come only with its own
/// stream, so this holds the files of the channels the app has opened, keeping them while those
/// channels are closed, and forgets a channel once its server no longer lists it.
@MainActor
public final class ChannelWidgets {
    public private(set) var files: [ChannelWidgetFile]
    private let file: URL
    private let taps: ChannelWidgetTaps?
    private let reload: @MainActor () -> Void

    /// - Parameters:
    ///   - folder: Where the list is saved.
    ///   - taps: The widget buttons' last taps, which a message the app sends for one can complete.
    ///   - reload: Reloads the widgets once the list or a button changes.
    public init(folder: URL, taps: ChannelWidgetTaps? = nil, reload: @escaping @MainActor () -> Void) {
        file = folder.appending(path: Self.fileName)
        files = Self.saved(in: folder)
        self.taps = taps
        self.reload = reload
    }

    /// The server took `message` from the app's outbox, which turns a widget button that left it
    /// waiting from Not sent to Sent.
    public func sent(_ message: ChannelOutbox.Message) {
        if taps?.sent(message) == true { reload() }
    }

    private nonisolated static let fileName = "Widgets.json"

    /// The list as the app last saved it, which the widget's configuration reads.
    public nonisolated static func saved(in folder: URL) -> [ChannelWidgetFile] {
        (try? Data(contentsOf: folder.appending(path: fileName)))
            .flatMap { try? JSONDecoder().decode([ChannelWidgetFile].self, from: $0) } ?? []
    }

    /// Takes each open channel's widgets from its store, and keeps a closed channel's with its name and
    /// avatar as its server lists them. Call it as the catalogs change and as a channel's artifacts do.
    public func update(catalogs: [ChannelCatalogStore]) {
        var next: [ChannelWidgetFile] = []
        for catalog in catalogs {
            let server = catalog.api.baseURL
            let saved = files.filter { $0.server == server }
            guard catalog.isLoaded else {
                next += saved
                continue
            }
            for channel in catalog.channels {
                if let store = catalog.existingChannel(id: channel.id), store.isLoaded {
                    next += ChannelWidgetFile.files(in: store, avatar: channel.avatar)
                } else {
                    next += saved.filter { $0.channelID == channel.id }.map { file in
                        var file = file
                        file.channelName = channel.name
                        file.avatar = channel.avatar
                        return file
                    }
                }
            }
        }
        next.sort { ($0.sharedAt ?? "") > ($1.sharedAt ?? "") }
        guard next != files else { return }
        files = next
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(next).write(to: file, options: .atomic)
        reload()
    }
}
