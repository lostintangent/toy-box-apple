import CoreGraphics
import Foundation
import ImageIO
import ToyBoxKit
import UniformTypeIdentifiers

/// A `.widget` file in a channel, as the Home Screen's Toy Box widget lists and loads it.
public struct ChannelWidgetFile: Codable, Hashable, Identifiable, Sendable {
    public var server: URL
    public var channelID: String
    public var channelName: String
    public var avatar: ChannelAvatar?
    /// The artifact's ID, unique in its channel.
    public var artifactID: String
    public var title: String
    /// Where its server serves it.
    public var url: URL
    public var sharedAt: String?

    public init(server: URL, channelID: String, channelName: String, avatar: ChannelAvatar? = nil,
                artifactID: String, title: String, url: URL, sharedAt: String? = nil) {
        self.server = server
        self.channelID = channelID
        self.channelName = channelName
        self.avatar = avatar
        self.artifactID = artifactID
        self.title = title
        self.url = url
        self.sharedAt = sharedAt
    }

    public var id: String { [server.absoluteString, channelID, artifactID].joined(separator: "\n") }

    public var target: ChannelTarget? { ChannelTarget(serverURL: server.absoluteString, channelID: channelID) }

    /// The channel's widget files, as its store has its artifacts.
    @MainActor
    static func files(in store: ChannelStore, avatar: ChannelAvatar?) -> [ChannelWidgetFile] {
        guard let name = store.details?.name else { return [] }
        return store.artifacts.compactMap { artifact in
            guard (artifact.file.path as NSString).pathExtension.lowercased() == ChannelWidget.fileExtension,
                  let url = artifact.url.flatMap(store.api.resourceURL) else { return nil }
            return ChannelWidgetFile(server: store.api.baseURL, channelID: store.id, channelName: name, avatar: avatar,
                                     artifactID: artifact.id, title: artifact.title, url: url, sharedAt: artifact.sharedAt)
        }
    }
}

extension ChannelWidgetFile {
    /// The widget as its server last gave it, with its images and the channel's avatar shrunk to fit.
    public struct Loaded: Sendable {
        public var widget: Result<ChannelWidget, ChannelWidget.Problem>
        /// Each image block's picture, by its path. One the server couldn't give is missing.
        public var images: [String: CGImage]
        public var avatar: CGImage?
        /// When the server last gave it.
        public var fetchedAt: Date
        /// The server couldn't be reached, so this is the copy from `fetchedAt`.
        public var isStale: Bool
    }

    /// Fetches the file, its images no larger than `maxPixelSize` on their long edge and the channel's
    /// avatar, keeping a copy in `cache` to show as out of date when the server can't be reached. Nil
    /// when it can't be reached and there's no copy yet.
    public func load(maxPixelSize: Int, cache: URL, session: URLSession = .shared, now: Date = .now) async -> Loaded? {
        let copy = cache.appending(path: Self.copyName(id))
        do {
            let api = try ChannelAPI(baseURL: server, session: session)
            let data = try await api.resource(at: url, timeout: 10)
            let widget = Result { () throws(ChannelWidget.Problem) in try ChannelWidget(validating: data) }
            var images: [String: Data] = [:]
            for image in (try? widget.get())?.images ?? [] {
                guard let address = image.url(relativeTo: url),
                      let fetched = try? await api.resource(at: address, timeout: 10),
                      let shrunk = ChannelImageDecoder.thumbnail(data: fetched, maxPixelSize: maxPixelSize) else { continue }
                images[image.path] = Self.png(shrunk)
            }
            var avatarImage: Data?
            if case .image(let path) = avatar, let address = api.resourceURL(path),
               let fetched = try? await api.resource(at: address, timeout: 10) {
                avatarImage = ChannelImageDecoder.thumbnail(data: fetched, maxPixelSize: Self.avatarPixels).flatMap(Self.png)
            }
            let saved = Copy(widget: data, images: images, avatar: avatarImage, fetchedAt: now)
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try? PropertyListEncoder().encode(saved).write(to: copy, options: .atomic)
            return saved.loaded(isStale: false)
        } catch {
            guard let data = try? Data(contentsOf: copy),
                  let saved = try? PropertyListDecoder().decode(Copy.self, from: data) else { return nil }
            return saved.loaded(isStale: true)
        }
    }

    /// The avatar's pixels, enough for its 16 points at 3x with room to spare.
    private static let avatarPixels = 96

    private static func copyName(_ id: String) -> String {
        Data(id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_") + ".plist"
    }

    private static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// What the cache keeps of a load: the file as the server gave it, and its pictures already shrunk.
    private struct Copy: Codable {
        var widget: Data
        var images: [String: Data]
        var avatar: Data?
        var fetchedAt: Date

        func loaded(isStale: Bool) -> Loaded {
            let image = { (data: Data) in
                CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            }
            let widget = self.widget
            return Loaded(widget: Result { () throws(ChannelWidget.Problem) in try ChannelWidget(validating: widget) },
                          images: images.compactMapValues(image), avatar: avatar.flatMap(image),
                          fetchedAt: fetchedAt, isStale: isStale)
        }
    }
}
