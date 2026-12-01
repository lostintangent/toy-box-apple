import AVFoundation
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import WebKit

extension ChannelAttachment {
    /// Whether the system's player decodes this video. WebKit plays the rest, like WebM, as the web does.
    public var playsInSystemPlayer: Bool {
        contentType.map { AVURLAsset.audiovisualTypes().contains(AVFileType($0.identifier)) } ?? false
    }
}

/// A video's tile: a poster, when the system's player can decode it, and an explicit Play that
/// presents each app's own player. A missing poster still plays.
///
/// `url` is the server's address, nil while the message sends with its video inline. The inline
/// video plays from a file it writes, and a player keeps the address it opened with, so the
/// server's echo never restarts it.
public struct TranscriptVideo<Player: View>: View {
    let attachment: ChannelAttachment
    let url: URL?
    let api: ChannelAPI
    let player: (URL) -> Player
    @ViewState private var poster: CGImage?
    @ViewState private var file: URL?
    @ViewState private var playback: Playback?

    public init(attachment: ChannelAttachment, url: URL?, api: ChannelAPI,
                @ViewBuilder player: @escaping (URL) -> Player) {
        self.attachment = attachment
        self.url = url
        self.api = api
        self.player = player
    }

    public var body: some View {
        Button {
            // WebKit's player can't read a local file, so its formats wait for the server's address.
            playback = (url ?? (attachment.playsInSystemPlayer ? file : nil)).map(Playback.init)
        } label: {
            VStack(spacing: 8) {
                if let poster = poster ?? ChannelThumbnails.remembered(for: attachment, api: api) {
                    Image(decorative: poster, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: 240, maxHeight: 120)
                        .clipShape(.transcriptAttachment)
                        .transcriptAttachmentEdge(.transcriptAttachment)
                } else if attachment.playsInSystemPlayer {
                    // Holds the poster's height while it loads, or if it never does, so the row
                    // never grows. Every poster up to 2:1 lands exactly this tall.
                    Rectangle().fill(.quaternary).aspectRatio(16 / 9, contentMode: .fit)
                        .frame(maxWidth: 240, maxHeight: 120)
                        .clipShape(.transcriptAttachment)
                }
                Label("Play \(attachment.displayName)", systemImage: "play.circle.fill")
                    .font(.transcriptAttachment)
                    .lineLimit(2)
            }
            .padding(12)
            .frame(maxWidth: 240, minHeight: 44)
            .background(.quaternary, in: .transcriptAttachment)
        }
        .buttonStyle(.plain)
        #if os(iOS)
        .fullScreenCover(item: $playback) { player($0.url) }
        #else
        .sheet(item: $playback) { player($0.url) }
        #endif
        .task(id: url) {
            if url == nil, file == nil {
                file = try? await ChannelAttachmentCache.shared.file(for: attachment, api: api)
            }
            guard let source = url ?? file else { return }
            poster = await Self.loadPoster(for: attachment, url: source, api: api)
        }
    }

    /// The address a player opened with.
    struct Playback: Identifiable {
        let url: URL
        var id: URL { url }
    }

    /// The video's first frame, remembered for every tile that shows it. Nil once one is remembered,
    /// or for a video the system's player can't decode.
    static func loadPoster(for attachment: ChannelAttachment, url: URL, api: ChannelAPI) async -> CGImage? {
        guard attachment.playsInSystemPlayer, ChannelThumbnails.remembered(for: attachment, api: api) == nil
        else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 320)
        guard let image = try? await generator.image(at: .zero).image else { return nil }
        return ChannelThumbnails.remember(image, for: attachment, api: api)
    }
}

/// WebKit's player, for a video the system's player can't decode. It streams from the server,
/// since a page can't read a local file.
public struct TranscriptWebVideo: View {
    let url: URL
    @ViewState private var page = WebPage()

    public init(url: URL) {
        self.url = url
    }

    public var body: some View {
        WebView(page)
            .task(id: url) { _ = page.load(html: Self.page(playing: url), baseURL: url) }
    }

    /// A page of its own, because WebKit's video page holds a 700-point minimum width on the Mac.
    static func page(playing url: URL) -> String {
        let source = url.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        return """
            <!doctype html><meta name="viewport" content="width=device-width">
            <style>html, body { margin: 0; height: 100%; background: #000 }
            video { display: block; width: 100%; height: 100% }</style>
            <video src="\(source)" controls autoplay playsinline></video>
            """
    }
}
