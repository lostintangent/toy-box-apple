import ToyBoxKit
import CoreGraphics
import Foundation

public struct ArtifactDecodedImage: Sendable {
    public let image: CGImage
    public let size: CGSize

    public init(image: CGImage, size: CGSize? = nil) {
        self.image = image
        self.size = size ?? CGSize(width: image.width, height: image.height)
    }
}

public struct ArtifactContent: Sendable {
    public typealias ImageDecoder = @Sendable (URL, ArtifactContentKind, Int?) async throws -> ArtifactDecodedImage
    public typealias Download = @Sendable (ChannelArtifact, URL) async throws -> URL

    /// What the file decoded to, one case per `ArtifactContentKind`.
    public enum Payload: Sendable {
        case markdown(String), html(String), image(ArtifactDecodedImage), svg(ArtifactDecodedImage), widget(String), file
    }

    public let artifact: ChannelArtifact
    public let payload: Payload
    public let resource: URL
    public let server: URL
    public let file: URL

    public var kind: ArtifactContentKind {
        switch payload {
        case .markdown: .markdown
        case .html: .html
        case .image: .image
        case .svg: .svg
        case .widget: .widget
        case .file: .file
        }
    }

    public var text: String? {
        switch payload {
        case .markdown(let text), .html(let text), .widget(let text): text
        case .image, .svg, .file: nil
        }
    }

    public var directory: URL { resource.deletingLastPathComponent().appendingPathComponent("") }

    public static func load(_ artifact: ChannelArtifact, api: ChannelAPI, preparedFile: URL? = nil,
                            decodeImage: ImageDecoder, download: Download = ArtifactDownload.file) async throws -> Self {
        guard let resource = artifact.url.flatMap(api.resourceURL) else {
            throw ChannelAPIError.invalidMessage("The server did not provide a usable resource URL for this artifact.")
        }
        let kind = ArtifactContentKind(artifact)
        let file: URL
        if let preparedFile { file = preparedFile }
        else { file = try await download(artifact, resource) }
        try Task.checkCancellation()
        let payload: Payload
        switch kind {
        case .markdown: payload = .markdown(try await text(of: file))
        case .html: payload = .html(try await text(of: file))
        case .image: payload = .image(try await decodeImage(file, kind, nil))
        case .svg: payload = .svg(try await decodeImage(file, kind, nil))
        case .widget: payload = .widget(try await text(of: file))
        case .file: payload = .file
        }
        try Task.checkCancellation()
        return Self(artifact: artifact, payload: payload, resource: resource, server: api.baseURL, file: file)
    }

    private static func text(of file: URL) async throws -> String {
        let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file) }.value
        guard let text = String(data: data, encoding: .utf8) else {
            throw ChannelAPIError.invalidMessage("This artifact is not valid UTF-8 text.")
        }
        return text
    }
}

/// Fetches the original server resource, never assuming its workspace path is local.
public enum ArtifactDownload {
    public static func file(for artifact: ChannelArtifact, from resource: URL) async throws -> URL {
        let request = URLRequest(url: resource, cachePolicy: .reloadIgnoringLocalCacheData)
        let (temporary, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse else { throw ChannelAPIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw ChannelAPIError.http(status: http.statusCode, message: nil)
        }
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ToyBox-Artifacts", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let basename = (artifact.file.path as NSString).lastPathComponent
        let destination = directory.appendingPathComponent(
            ["", ".", "..", "/"].contains(basename) ? "Artifact" : basename)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }
}
