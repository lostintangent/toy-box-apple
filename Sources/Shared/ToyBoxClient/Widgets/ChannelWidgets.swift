import Foundation
import Observation
import ToyBoxKit

/// Every `.widget` file the app has seen in a channel, on every server, newest first, saved in `folder`
/// where the Home Screen's Toy Box widget lists them. A channel's artifacts come only with its own
/// stream, so this holds the files of the channels the app has opened, keeping them while those
/// channels are closed, and forgets a channel once its server no longer lists it. A channel's newest is
/// its widget, which the app loads to draw as its inbox card's second page, keeping a copy beside the
/// list, the same one the Home Screen's widget falls back on.
@MainActor @Observable
public final class ChannelWidgets {
    public private(set) var files: [ChannelWidgetFile]
    /// Each file's last load, by its ID.
    private var loads: [String: ChannelWidgetFile.Loaded] = [:]
    /// The list as last saved, which `update(catalogs:)` reads without depending on it.
    @ObservationIgnored private var saved: [ChannelWidgetFile]
    @ObservationIgnored private var loading: [String: Task<ChannelWidgetFile.Loaded?, Never>] = [:]
    /// The files this launch has started loading on its own, so the list fetches each once.
    @ObservationIgnored private var started: Set<ChannelWidgetFile> = []
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let copies: URL
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let taps: ChannelWidgetTaps?
    @ObservationIgnored private let reload: @MainActor () -> Void

    /// Where the Mac keeps its list, beside its drafts and outbox.
    public static var defaultFolder: URL { .savedWriting().appending(path: "Widgets", directoryHint: .isDirectory) }

    /// - Parameters:
    ///   - folder: Where the list is saved, with each widget's last copy in its `Widget copies`.
    ///   - taps: The widget buttons' last taps, which a message the app sends for one can complete.
    ///   - session: Fetches the widgets, which tests answer.
    ///   - reload: Reloads the Home Screen's widgets once the list or a button changes.
    public init(folder: URL = ChannelWidgets.defaultFolder, taps: ChannelWidgetTaps? = nil, session: URLSession = .shared,
                reload: @escaping @MainActor () -> Void = {}) {
        file = folder.appending(path: Self.fileName)
        copies = folder.appending(path: "Widget copies", directoryHint: .isDirectory)
        saved = Self.saved(in: folder)
        files = saved
        self.taps = taps
        self.session = session
        self.reload = reload
    }

    /// The channel's widget: its newest.
    public func file(for target: ChannelTarget) -> ChannelWidgetFile? {
        files.first { $0.target == target }
    }

    /// The channel's widget once its last load can be drawn, as its inbox shows it. One that's broken or
    /// hasn't loaded yet is no widget there, and only its Home Screen widget and its file say why.
    public func drawable(for target: ChannelTarget) -> ChannelWidgetFile? {
        guard let file = file(for: target), case .success = loads[file.id]?.widget else { return nil }
        return file
    }

    /// The widget as last loaded, to draw at once.
    public func loaded(_ file: ChannelWidgetFile) -> ChannelWidgetFile.Loaded? {
        loads[file.id]
    }

    /// Fetches the widget again, as a card does as it opens, with its pictures shrunk for a medium at 3x,
    /// joining a fetch already on its way. One the server can't give keeps its last load, or its copy,
    /// out of date.
    public func load(_ file: ChannelWidgetFile) async {
        if let inFlight = loading[file.id] {
            _ = await inFlight.value
            return
        }
        let (copies, session) = (copies, session)
        let fetch = Task { await file.load(maxPixelSize: Self.pixels, cache: copies, session: session) }
        loading[file.id] = fetch
        let loaded = await fetch.value
        loading[file.id] = nil
        if let loaded { loads[file.id] = loaded }
    }

    /// A medium's width at 3x, the widest any app draws a widget.
    private static let pixels = 364 * 3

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
    /// Each newest widget it hasn't loaded since launch, or that changed, starts loading, so rows and
    /// cards only read `loaded(_:)`.
    public func update(catalogs: [ChannelCatalogStore]) {
        var next: [ChannelWidgetFile] = []
        for catalog in catalogs {
            let server = catalog.api.baseURL
            let saved = self.saved.filter { $0.server == server }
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
        var newest: Set<ChannelTarget> = []
        for file in next where file.target.map({ newest.insert($0).inserted }) == true && !started.contains(file) {
            started.insert(file)
            Task { await load(file) }
        }
        guard next != saved else { return }
        saved = next
        files = next
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(next).write(to: file, options: .atomic)
        reload()
    }
}
