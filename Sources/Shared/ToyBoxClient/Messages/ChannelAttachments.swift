import ToyBoxKit
import AVFoundation
import CryptoKit
import Foundation
import Synchronization
import ImageIO
import UniformTypeIdentifiers

public enum ChannelAttachmentError: LocalizedError, Equatable {
    case invalidAddress, invalidData, invalidImage, response(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress: "This attachment has no supported resource address."
        case .invalidData: "This attachment contains invalid data."
        case .invalidImage: "The image could not be decoded."
        case .response(let status): "The server returned HTTP \(status)."
        }
    }
}

/// Attachment content on disk, downloaded or written once per identity, so rows that scroll back
/// into view or reopen in a viewer never fetch it again.
public actor ChannelAttachmentCache {
    public static let shared = ChannelAttachmentCache()
    private var inFlight: [String: Task<URL, any Error>] = [:]

    /// The remote address or inline payload that identifies an attachment's content.
    public static func identity(for attachment: ChannelAttachment, api: ChannelAPI) -> String? {
        let identity = attachment.url.flatMap(api.resourceURL)?.absoluteString ?? attachment.base64 ?? ""
        return identity.isEmpty ? nil : identity
    }

    private static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ToyBox-Attachments", isDirectory: true)

    /// Where an attachment's content is cached, named by the digest of its identity.
    public static func destination(for attachment: ChannelAttachment, api: ChannelAPI) -> URL? {
        guard let identity = identity(for: attachment, api: api) else { return nil }
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        let type = attachment.mimeType.flatMap { UTType(mimeType: $0) }
        let suffix = (attachment.name as NSString?)?.pathExtension.nilIfEmpty
            ?? attachment.url.flatMap(api.resourceURL)?.pathExtension.nilIfEmpty
            ?? type?.preferredFilenameExtension ?? "data"
        return directory.appendingPathComponent(key).appendingPathExtension(suffix)
    }

    /// An attachment's cached file when an earlier load already wrote it.
    public static func cachedFile(for attachment: ChannelAttachment, api: ChannelAPI) -> URL? {
        destination(for: attachment, api: api).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Files what a sent message's rows already loaded under the links the server gave it, so its
    /// rows draw at once instead of downloading again. The remembered thumbnail carries over even
    /// before the sent file is written. The server keeps attachments in the order they were sent,
    /// and filing them twice changes nothing.
    static func handOff(_ sent: [ChannelAttachment], to echoed: [ChannelAttachment], api: ChannelAPI) {
        for (sent, echoed) in zip(sent, echoed) {
            if let image = ChannelThumbnails.remembered(for: sent, api: api) {
                ChannelThumbnails.remember(image, for: echoed, api: api)
            }
            guard let file = cachedFile(for: sent, api: api),
                  let destination = destination(for: echoed, api: api) else { continue }
            try? FileManager.default.linkItem(at: file, to: destination)
        }
    }

    public func file(for attachment: ChannelAttachment, api: ChannelAPI, reload: Bool = false) async throws -> URL {
        let remote = attachment.url.flatMap(api.resourceURL)
        guard let destination = Self.destination(for: attachment, api: api) else {
            throw ChannelAttachmentError.invalidAddress
        }
        let key = destination.deletingPathExtension().lastPathComponent
        if let task = inFlight[key] { return try await task.value }
        let task = Task<URL, any Error> {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            if !reload && FileManager.default.fileExists(atPath: destination.path) { return destination }
            if let remote {
                let (temporary, response) = try await api.session.download(from: remote)
                guard let response = response as? HTTPURLResponse else { throw ChannelAttachmentError.invalidData }
                guard (200..<300).contains(response.statusCode) else {
                    throw ChannelAttachmentError.response(response.statusCode)
                }
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
                } else {
                    try FileManager.default.moveItem(at: temporary, to: destination)
                }
            } else if let base64 = attachment.base64, let data = Data(base64Encoded: base64) {
                try data.write(to: destination, options: .atomic)
            } else {
                throw ChannelAttachmentError.invalidData
            }
            return destination
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }

    /// Links a cached file under the attachment's own name, so Share, Quick Look, Preview and
    /// drag-out show that name rather than the cache's digest. An existing link stays unless
    /// `replacing`, because a reload swaps the cached file while another page may share the link.
    public static func export(_ file: URL, named name: String, replacing: Bool = false) throws -> URL {
        var filename = name.replacing("/", with: "-").replacing(":", with: "-")
        if (filename as NSString).pathExtension.isEmpty, !file.pathExtension.isEmpty, file.pathExtension != "data" {
            filename += ".\(file.pathExtension)"
        }
        let manager = FileManager.default
        let folder = manager.temporaryDirectory
            .appending(path: "ToyBox-Exports", directoryHint: .isDirectory)
            .appending(path: file.deletingPathExtension().lastPathComponent, directoryHint: .isDirectory)
        let destination = folder.appending(path: filename)
        if replacing { try? manager.removeItem(at: destination) }
        if manager.fileExists(atPath: destination.path) { return destination }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try manager.linkItem(at: file, to: destination) }
        catch { try manager.copyItem(at: file, to: destination) }
        return destination
    }
}

/// One ImageIO path for sizes and bounded thumbnails. Thumbnails apply the image's orientation and
/// never decode the full-size bitmap.
public enum ChannelImageDecoder {
    private final class Size: NSObject { let value: CGSize; init(_ value: CGSize) { self.value = value } }

    nonisolated(unsafe) private static let pixelSizes: NSCache<NSString, Size> = {
        let cache = NSCache<NSString, Size>()
        cache.countLimit = 512
        return cache
    }()

    /// An image's oriented pixel size without decoding it: the server's, or else from the start of
    /// an inline payload or the header of a remote image an earlier load cached. A row then lays out
    /// at its final size instead of growing when its decode lands.
    ///
    /// Sizes are keyed by the address or inline payload itself rather than its digest, because
    /// hashing a multi-megabyte payload in `body` costs milliseconds, while an `NSString` lookup
    /// samples the string and compares the payload's storage.
    public static func pixelSize(for attachment: ChannelAttachment, api: ChannelAPI) -> CGSize? {
        if let width = attachment.width, let height = attachment.height, width > 0, height > 0 {
            return CGSize(width: width, height: height)
        }
        if let remote = attachment.url.flatMap(api.resourceURL) {
            let key = remote.absoluteString as NSString
            if let size = pixelSizes.object(forKey: key)?.value { return size }
            guard let file = ChannelAttachmentCache.cachedFile(for: attachment, api: api),
                  let size = pixelSize(file: file) else { return nil }
            pixelSizes.setObject(Size(size), forKey: key)
            return size
        }
        guard let payload = attachment.base64, !payload.isEmpty else { return nil }
        let key = payload as NSString
        let size = pixelSizes.object(forKey: key)?.value ?? {
            let size = headerPixelSize(base64: payload) ?? .zero
            pixelSizes.setObject(Size(size), forKey: key)
            return size
        }()
        return size == .zero ? nil : size
    }

    /// Records a size learned from a decode, so the next build of the row reserves it.
    public static func rememberPixelSize(_ size: CGSize, for attachment: ChannelAttachment, api: ChannelAPI) {
        guard let identity = ChannelAttachmentCache.identity(for: attachment, api: api) else { return }
        pixelSizes.setObject(Size(size), forKey: identity as NSString)
    }

    public static func headerPixelSize(base64 payload: String) -> CGSize? {
        // 64K characters are 48 KB of image, past the size fields of PNG, GIF and EXIF-laden JPEGs.
        let prefix = Data(payload.utf8.prefix(65_536))
        guard let data = Data(base64Encoded: prefix) else { return nil }
        let source = CGImageSourceCreateIncremental(nil)
        CGImageSourceUpdateData(source, data as CFData, prefix.count == payload.utf8.count)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        return orientedPixelSize(properties)
    }

    public static func pixelSize(file: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        return orientedPixelSize(properties)
    }

    public static func orientedPixelSize(_ properties: [CFString: Any]) -> CGSize? {
        guard let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        // Orientations 5 through 8 rotate a quarter turn, as the decoded thumbnail does.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// A thumbnail no longer than `maxPixelSize` on its long edge, and the oriented size of the
    /// original. Nil when ImageIO can't decode the file, as for SVG.
    public static func thumbnail(file: URL, maxPixelSize: Int) -> ArtifactDecodedImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return thumbnail(source, maxPixelSize: maxPixelSize)
    }

    public static func thumbnail(data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source, maxPixelSize: maxPixelSize)?.image
    }

    private static func thumbnail(_ source: CGImageSource, maxPixelSize: Int) -> ArtifactDecodedImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return ArtifactDecodedImage(image: image, size: properties.flatMap(orientedPixelSize))
    }
}

/// Every decoded thumbnail, kept within one memory budget so a row or tray item that comes back
/// draws at once. Each app draws the `CGImage` itself.
///
/// Attachments are keyed by their address or inline payload itself rather than its digest. `body`
/// looks them up, and hashing a multi-megabyte payload there costs milliseconds, while an
/// `NSString` lookup samples the string and compares the payload's storage, so no key is ever copied.
enum ChannelThumbnailCache {
    nonisolated(unsafe) private static let storage: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 64 << 20
        cache.countLimit = 512
        return cache
    }()

    static func image(for identity: String) -> CGImage? {
        storage.object(forKey: identity as NSString)
    }

    /// Remembers `image` unless a larger one is already kept, and returns whichever is kept. The
    /// comparison and store are one step, so overlapping decodes can't replace a sharper result.
    static func rememberSharper(_ image: CGImage, for identity: String) -> CGImage {
        sharperWrites.withLock { _ in
            let key = identity as NSString
            if let kept = storage.object(forKey: key),
               max(kept.width, kept.height) > max(image.width, image.height) {
                return kept
            }
            // The cache keeps its key alive, which for an inline image is the whole payload.
            storage.setObject(image, forKey: key, cost: image.bytesPerRow * image.height + key.length * 2)
            return image
        }
    }

    private static let sharperWrites = Mutex(())
}

/// Transcript thumbnails: decoded to fill the transcript's box at the display's scale, off the
/// caller's actor, and remembered in the shared `ChannelThumbnailCache`.
public enum ChannelThumbnails {
    /// Rasterizes a format ImageIO can't decode, such as SVG, within a pixel bound.
    public typealias Fallback = @Sendable (_ file: URL, _ maxPixelSize: Int) throws -> ArtifactDecodedImage

    /// The longest side a thumbnail needs to fill the transcript's 240-point box at `scale`.
    public static func maxPixelSize(scale: CGFloat) -> Int {
        Int((240 * max(scale, 1)).rounded(.up))
    }

    /// An inline transcript image's box: at most 240 by 160 points, never upscaled. Empty or
    /// non-finite sizes get a 44-point square.
    public static func boxSize(fitting original: CGSize) -> CGSize {
        guard original.width > 0, original.height > 0,
              original.width.isFinite, original.height.isFinite else { return CGSize(width: 44, height: 44) }
        let scale = min(1, 240 / original.width, 160 / original.height)
        return CGSize(width: original.width * scale, height: original.height * scale)
    }

    /// A video's first frame, upright and as large as the transcript's poster.
    public static func firstFrame(of video: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 320)
        return try? await generator.image(at: .zero).image
    }

    /// Any remembered thumbnail, to draw at once while a sharper one may still be decoding.
    public static func remembered(for attachment: ChannelAttachment, api: ChannelAPI) -> CGImage? {
        ChannelAttachmentCache.identity(for: attachment, api: api).flatMap {
            ChannelThumbnailCache.image(for: $0)
        }
    }

    /// The remembered thumbnail only when it's sharp enough at `scale`: it reaches the bound, or
    /// it's already the whole original.
    public static func remembered(for attachment: ChannelAttachment, api: ChannelAPI, scale: CGFloat) -> CGImage? {
        guard let image = remembered(for: attachment, api: api) else { return nil }
        let side = max(image.width, image.height)
        if side >= maxPixelSize(scale: scale) { return image }
        guard let original = ChannelImageDecoder.pixelSize(for: attachment, api: api) else { return nil }
        return CGFloat(side) >= max(original.width, original.height) ? image : nil
    }

    /// Keeps the sharper of the new and remembered thumbnails, since both show the same bytes.
    @discardableResult
    public static func remember(_ image: CGImage, for attachment: ChannelAttachment, api: ChannelAPI) -> CGImage {
        guard let identity = ChannelAttachmentCache.identity(for: attachment, api: api) else { return image }
        return ChannelThumbnailCache.rememberSharper(image, for: identity)
    }

    public static func decode(_ file: URL, scale: CGFloat,
                              fallback: Fallback? = nil) throws -> ArtifactDecodedImage {
        let bound = maxPixelSize(scale: scale)
        if let decoded = ChannelImageDecoder.thumbnail(file: file, maxPixelSize: bound) { return decoded }
        guard let fallback else { throw ChannelAttachmentError.invalidImage }
        return try fallback(file, bound)
    }

    /// Decoding a large image takes tens of milliseconds, so it runs off the caller's actor. The
    /// decode records the image's pixel size, so the next build of its row reserves it.
    public static func image(at file: URL, for attachment: ChannelAttachment, api: ChannelAPI, scale: CGFloat,
                             reload: Bool = false, fallback: Fallback? = nil) async throws -> CGImage {
        if !reload, let image = remembered(for: attachment, api: api, scale: scale) { return image }
        let decoded = try await Task.detached(priority: .userInitiated) {
            try decode(file, scale: scale, fallback: fallback)
        }.value
        ChannelImageDecoder.rememberPixelSize(decoded.size, for: attachment, api: api)
        return remember(decoded.image, for: attachment, api: api)
    }

    /// A transcript image's thumbnail and file. A sharp remembered thumbnail whose file is still on
    /// disk is ready at once, so a row scrolling back into view never reads or decodes it again.
    public static func load(for attachment: ChannelAttachment, api: ChannelAPI, scale: CGFloat, reload: Bool = false,
                            fallback: Fallback? = nil) async throws -> (image: CGImage, file: URL) {
        if !reload, let image = remembered(for: attachment, api: api, scale: scale),
           let file = ChannelAttachmentCache.cachedFile(for: attachment, api: api) {
            return (image, file)
        }
        let file = try await ChannelAttachmentCache.shared.file(for: attachment, api: api, reload: reload)
        return (try await image(at: file, for: attachment, api: api, scale: scale, reload: reload, fallback: fallback),
                file)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
