import ToyBoxKit
import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import ToyBoxClient
import ToyBoxTesting

struct ChannelAttachmentTests {
    @Test func thumbnailsFitTheirBoundsWithoutCroppingOrUpscaling() {
        #expect(ChannelThumbnails.boxSize(fitting: CGSize(width: 1200, height: 600)) == CGSize(width: 240, height: 120))
        #expect(ChannelThumbnails.boxSize(fitting: CGSize(width: 600, height: 1200)) == CGSize(width: 80, height: 160))
        #expect(ChannelThumbnails.boxSize(fitting: CGSize(width: 1, height: 1)) == CGSize(width: 1, height: 1))
        #expect(ChannelThumbnails.boxSize(fitting: .zero) == CGSize(width: 44, height: 44))
    }

    @Test func inlineImageSizesComeFromTheHeaderWithoutDecodingThePayload() throws {
        // Noise keeps the PNG large, so the probe has to stop well short of the payload's end.
        let large = try encodedImage(width: 900, height: 600, type: .png)
        #expect(large.count > 500_000)
        #expect(ChannelImageDecoder.headerPixelSize(base64: large) == CGSize(width: 900, height: 600))
        // EXIF orientation 6 is a quarter turn, which the decoded thumbnail applies too.
        let rotated = try encodedImage(width: 400, height: 200, type: .jpeg, orientation: 6)
        #expect(ChannelImageDecoder.headerPixelSize(base64: rotated) == CGSize(width: 200, height: 400))
        #expect(ChannelImageDecoder.headerPixelSize(base64: "bm90IGFuIGltYWdl") == nil)
        #expect(ChannelImageDecoder.headerPixelSize(base64: "%%%") == nil)
    }

    @Test func aRemoteImageNeverLoadedTakesTheServersSize() throws {
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        let address = "/files/\(UUID().uuidString).jpg"
        let portrait = ChannelAttachment(url: address, mimeType: "image/jpeg", width: 3024, height: 4032)
        #expect(ChannelImageDecoder.pixelSize(for: portrait, api: api) == CGSize(width: 3024, height: 4032))
        #expect(ChannelImageDecoder.pixelSize(for: ChannelAttachment(url: address, mimeType: "image/jpeg"),
                                              api: api) == nil)
    }

    @Test func thumbnailsFromDataAreBoundedAndOriented() throws {
        let rotated = try #require(Data(base64Encoded: try encodedImage(width: 800, height: 400, type: .jpeg, orientation: 6)))
        let thumbnail = try #require(ChannelImageDecoder.thumbnail(data: rotated, maxPixelSize: 224))
        #expect(thumbnail.width == 112)
        #expect(thumbnail.height == 224)
        #expect(ChannelImageDecoder.thumbnail(data: Data("not an image".utf8), maxPixelSize: 224) == nil)
    }

    @Test func aSharperScaleDecodesAgainAndTheSharperThumbnailIsKept() async throws {
        let payload = try encodedImage(width: 1000, height: 500, type: .png)
        let attachment = ChannelAttachment(name: "wide.png", mimeType: "image/png", base64: payload)
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        let file = try await ChannelAttachmentCache.shared.file(for: attachment, api: api)

        let standard = try await ChannelThumbnails.image(at: file, for: attachment, api: api, scale: 1)
        #expect(standard.width == 240)
        let retina = try await ChannelThumbnails.image(at: file, for: attachment, api: api, scale: 2)
        #expect(retina.width == 480)
        #expect(try await ChannelThumbnails.image(at: file, for: attachment, api: api, scale: 1) === retina)
        #expect(ChannelThumbnails.remember(standard, for: attachment, api: api) === retina)

        let small = ChannelAttachment(name: "small.png", mimeType: "image/png",
                                      base64: try encodedImage(width: 100, height: 50, type: .png))
        let smallFile = try await ChannelAttachmentCache.shared.file(for: small, api: api)
        let whole = try await ChannelThumbnails.image(at: smallFile, for: small, api: api, scale: 1)
        #expect(try await ChannelThumbnails.image(at: smallFile, for: small, api: api, scale: 2) === whole)
    }

    @Test func aServedAttachmentDownloadsThroughItsAPIsSession() async throws {
        let png = try #require(Data(base64Encoded: try encodedImage(width: 2, height: 2, type: .png)))
        let mock = MockTransport { _, _ in MockResponse(contentType: "image/png", body: png) }
        let attachment = ChannelAttachment(name: "served.png", url: "/api/serve/\(UUID()).png", mimeType: "image/png")
        let file = try await ChannelAttachmentCache.shared.file(for: attachment, api: try mock.api())
        #expect(try Data(contentsOf: file) == png)
        #expect(mock.requests.map(\.url?.path) == [attachment.url])
    }

    @Test func aSharpRememberedThumbnailLoadsWithItsFileAndAMissingFileIsFetchedAgain() async throws {
        let attachment = ChannelAttachment(name: "remembered.png", mimeType: "image/png",
                                           base64: try encodedImage(width: 1000, height: 500, type: .png))
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        let first = try await ChannelThumbnails.load(for: attachment, api: api, scale: 2)
        #expect(first.image.width == 480)
        let again = try await ChannelThumbnails.load(for: attachment, api: api, scale: 2)
        #expect(again.image === first.image && again.file == first.file)

        try FileManager.default.removeItem(at: first.file)
        let refetched = try await ChannelThumbnails.load(for: attachment, api: api, scale: 2)
        #expect(refetched.image === first.image)
        #expect(FileManager.default.fileExists(atPath: refetched.file.path))
    }

    /// SwiftUI can end a transcript tile's task as a channel opens without starting it again, so
    /// the tile keeps whatever its load returns, and the load has to finish for a cancelled caller.
    @Test func aLoadRunsToItsEndForACancelledCaller() async throws {
        let attachment = ChannelAttachment(name: "cancelled.png", mimeType: "image/png",
                                           base64: try encodedImage(width: 1000, height: 500, type: .png))
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        let load = Task { try await ChannelThumbnails.load(for: attachment, api: api, scale: 2) }
        load.cancel()
        #expect(try await load.value.image.width == 480)
    }

    @Test func overlappingCommitsKeepTheSharperThumbnail() async throws {
        let payload = try encodedImage(width: 1000, height: 500, type: .png)
        let attachment = ChannelAttachment(name: "overlap.png", mimeType: "image/png", base64: payload)
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        let file = try await ChannelAttachmentCache.shared.file(for: attachment, api: api)
        let standard = try ChannelThumbnails.decode(file, scale: 1).image
        let retina = try ChannelThumbnails.decode(file, scale: 2).image

        for round in 0..<50 {
            let key = UUID().uuidString
            let images = round.isMultiple(of: 2) ? [retina, standard] : [standard, retina]
            let kept = await withTaskGroup(of: CGImage.self) { group in
                for index in 0..<8 {
                    let image = images[index % 2]
                    group.addTask { ChannelThumbnailCache.rememberSharper(image, for: key) }
                }
                return await group.reduce(into: [CGImage]()) { $0.append($1) }
            }
            #expect(ChannelThumbnailCache.image(for: key) === retina)
            #expect(kept.allSatisfy { $0 === retina || $0 === standard })
        }
    }

    /// An echo can arrive before the sending tile writes its file, and it still takes the tray's
    /// poster, so the tile keeps its size.
    @Test func aSentPosterCarriesToItsEchoBeforeTheFileIsWritten() throws {
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        let sent = ChannelAttachment(name: "clip.mov", mimeType: "video/quicktime",
                                     base64: Data(UUID().uuidString.utf8).base64EncodedString())
        let echoed = ChannelAttachment(name: "video.mov", url: "/api/serve/attachments/\(UUID())/video.mov",
                                       mimeType: "video/quicktime")
        let png = try #require(Data(base64Encoded: try encodedImage(width: 320, height: 320, type: .png)))
        let poster = try #require(ChannelImageDecoder.thumbnail(data: png, maxPixelSize: 224))
        ChannelThumbnails.remember(poster, for: sent, api: api)
        #expect(ChannelAttachmentCache.cachedFile(for: sent, api: api) == nil)

        ChannelAttachmentCache.handOff([sent], to: [echoed], api: api)
        #expect(ChannelThumbnails.remembered(for: echoed, api: api) === poster)
        #expect(ChannelAttachmentCache.cachedFile(for: echoed, api: api) == nil)
    }

    @Test func inlineAttachmentsBecomeLocalQuickLookFiles() async throws {
        let data = Data("Quick Look test \(UUID().uuidString)".utf8)
        let attachment = ChannelAttachment(name: "notes.txt", mimeType: "text/plain", base64: data.base64EncodedString())
        let api = try ChannelAPI(serverURL: "http://localhost:3210/prefix")
        let file = try await ChannelAttachmentCache.shared.file(for: attachment, api: api)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(file.isFileURL)
        #expect(file.pathExtension == "txt")
        #expect(try Data(contentsOf: file) == data)
        try Data("damaged cache".utf8).write(to: file, options: .atomic)
        let refreshed = try await ChannelAttachmentCache.shared.file(for: attachment, api: api, reload: true)
        #expect(refreshed == file)
        #expect(try Data(contentsOf: refreshed) == data)
    }

    @Test func unsupportedAddressesAndInvalidInlineDataFailExplicitly() async throws {
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        await #expect(throws: ChannelAttachmentError.invalidAddress) {
            try await ChannelAttachmentCache.shared.file(for: .init(url: "file:///not-a-remote-resource"), api: api)
        }
        await #expect(throws: ChannelAttachmentError.invalidData) {
            try await ChannelAttachmentCache.shared.file(for: .init(base64: "not valid base64!"), api: api)
        }
    }

    @Test func exportsLinkTheCachedFileUnderASafeFilenameAndKeepItUnlessReplacing() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("attachment-export-\(UUID().uuidString)")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(UUID().uuidString).png")
        try Data("pixels".utf8).write(to: file)
        let exported = try ChannelAttachmentCache.export(file, named: "Q3/plan: final")
        defer {
            try? manager.removeItem(at: exported.deletingLastPathComponent())
            try? manager.removeItem(at: directory)
        }
        #expect(exported.lastPathComponent == "Q3-plan- final.png")
        #expect(try Data(contentsOf: exported) == Data("pixels".utf8))
        #expect(try ChannelAttachmentCache.export(file, named: "photo.jpeg").lastPathComponent == "photo.jpeg")

        // A reload writes a new file, so only a replacing export links the new content.
        try manager.removeItem(at: file)
        try Data("reloaded".utf8).write(to: file)
        #expect(try Data(contentsOf: ChannelAttachmentCache.export(file, named: "Q3/plan: final")) == Data("pixels".utf8))
        #expect(try Data(contentsOf: ChannelAttachmentCache.export(file, named: "Q3/plan: final", replacing: true))
                == Data("reloaded".utf8))

        let unknown = directory.appendingPathComponent("\(UUID().uuidString).data")
        try Data("bytes".utf8).write(to: unknown)
        let untyped = try ChannelAttachmentCache.export(unknown, named: "notes")
        defer { try? manager.removeItem(at: untyped.deletingLastPathComponent()) }
        #expect(untyped.lastPathComponent == "notes")
    }
}

/// An image of random pixels, so no two tests share a cache entry.
struct ChannelAvatarImageTests {
    @Test func anImageLoadsOnceByURLAndOnlyTheServersAnswerIsRemembered() async throws {
        let png = try #require(Data(base64Encoded: try encodedImage(width: 512, height: 512, type: .png)))
        let laterTries = Mutex(0)
        let transport = MockTransport { request, _ in
            switch request.url?.path {
            case "/api/serve/gone.png":
                return MockResponse(status: 404)
            case "/api/serve/later.png" where laterTries.withLock { (tries: inout Int) -> Int in
                tries += 1
                return tries
            } == 1:
                throw URLError(.networkConnectionLost)
            default:
                return MockResponse(contentType: "image/png", body: png)
            }
        }
        let api = try transport.api()
        let images = ChannelAvatarImages()
        func shown(_ image: ChannelAvatarImages.Image?) -> String {
            switch image {
            case .loaded(let image)?: "\(image.width)x\(image.height)"
            case .failed?: "#"
            case nil: "nothing yet"
            }
        }

        #expect(shown(images.image("/api/serve/icon.png", api: api)) == "nothing yet")
        let loads = await withTaskGroup(of: String.self) { group in
            for _ in 0..<3 { group.addTask { shown(await images.load("/api/serve/icon.png", api: api)) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(loads == ["180x180", "180x180", "180x180"], "Decoded once, small enough for the largest frame")
        #expect(shown(await images.load("/api/serve/icon.png", api: api)) == "180x180")
        #expect(shown(images.image("/api/serve/icon.png", api: api)) == "180x180")
        #expect(transport.requests.count == 1)

        #expect(shown(await images.load("/api/serve/gone.png", api: api)) == "#")
        #expect(shown(await images.load("/api/serve/gone.png", api: api)) == "#")
        #expect(transport.requests.count == 2, "A refusal holds until the avatar's URL changes")

        #expect(shown(await images.load("/api/serve/later.png", api: api)) == "#")
        #expect(shown(images.image("/api/serve/later.png", api: api)) == "nothing yet")
        #expect(shown(await images.load("/api/serve/later.png", api: api)) == "180x180", "A lost connection is tried again")

        #expect(shown(await images.load("file:///etc/hosts", api: api)) == "#")
        #expect(transport.requests.count == 4)
    }
}

func encodedImage(width: Int, height: Int, type: UTType, orientation: Int = 1) throws -> String {
    var generator = SystemRandomNumberGenerator()
    let count = width * height * 4
    let words = (0..<((count + 7) / 8)).map { _ in generator.next() }
    let data = words.withUnsafeBytes { Data($0.prefix(count)) }
    let provider = try #require(CGDataProvider(data: data as CFData))
    let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                     bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false,
                                     intent: .defaultIntent))
    let encoded = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return (encoded as Data).base64EncodedString()
}
