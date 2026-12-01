import AppKit
import AVKit
import ToyBoxClient
import ToyBoxIntelligence
import ToyBoxKit
import QuickLook
import SwiftUI
import ToyBoxUI

struct TranscriptAttachments: View {
    let attachments: [ChannelAttachment]
    let api: ChannelAPI
    var alignment: UnitPoint = .leading
    /// The message the image viewer pages through when one of these images opens.
    var source: TranscriptImageSource?
    /// Set only on a message that didn't send, so one with only images can still be deleted.
    var delete: (() -> Void)?
    @Environment(ImageViewer.self) private var viewer: ImageViewer?
    @ViewState private var thumbnailFrames = ImageViewerThumbnailFrames()

    var body: some View {
        let positions = imagePositions
        let images = positions.map { attachments[$0] }
        TranscriptAttachmentStrip(count: attachments.count, alignment: alignment, presented: presentedAttachment) { index in
            let imageIndex = positions.firstIndex(of: index)
            TranscriptAttachment(attachment: attachments[index], api: api,
                                 imageName: imageIndex.map {
                                     attachments[index].imageName(index: $0, count: positions.count)
                                 },
                                 viewing: source.flatMap { source in
                                     imageIndex.map { imageIndex in
                                         TranscriptAttachmentViewing(source: source, images: images,
                                                                     imageIndex: imageIndex, frames: thumbnailFrames)
                                     }
                                 },
                                 delete: delete)
        }
    }

    private var imagePositions: [Int] { attachments.indices.filter { attachments[$0].isImage } }

    /// The attachment the viewer presents from this message, if any.
    private var presentedAttachment: Int? {
        guard let viewer, let source, let session = viewer.session,
              session.source.messageID == source.messageID else { return nil }
        return imagePositions.dropFirst(viewer.index).first
    }
}

/// A request's attachments where its question is previewed, as 48-point squares, in a popover that
/// closes once something covers it. So each closes the popover and opens from the window: an image
/// in the viewer on the request's images, and a video or a file through `presentedAttachments`.
struct TranscriptRequestAttachments: View {
    let message: ChannelMessage
    let agents: [ChannelAgent]
    let api: ChannelAPI
    /// Set where the preview sits outside its channel's conversation, so an image selects that
    /// channel in this window first and the viewer shows over it.
    var channel: ChannelSelection?
    @Environment(ImageViewer.self) private var viewer: ImageViewer?
    @Environment(ChannelInteraction.self) private var interaction: ChannelInteraction?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let attachments = message.attachments ?? []
        // A file opens once it downloads, which may outlast the popover.
        let interaction = interaction
        let dismiss = dismiss
        let positions = attachments.indices.filter { attachments[$0].isImage }
        if !attachments.isEmpty {
            TranscriptAttachmentStrip(count: attachments.count, alignment: .leading, presented: nil) { index in
                let attachment = attachments[index]
                TranscriptAttachmentSquare(
                    attachment: attachment, api: api,
                    openImage: positions.firstIndex(of: index).map { imageIndex in
                        { open(positions.map { attachments[$0] }, at: imageIndex) }
                    },
                    fallback: TranscriptThumbnails.svg,
                    present: { attachment, url in
                        interaction?.presentedAttachment = .init(attachment: attachment, url: url)
                        dismiss()
                    }
                ) {
                    EmptyView()
                }
            }
            // A new request in the same preview starts its tiles over, rather than keep the last one's.
            .id(message.id)
        }
    }

    private func open(_ images: [ChannelAttachment], at index: Int) {
        let source = TranscriptImageSource(message: message, agents: agents)
        channel?.select()
        viewer?.open(images: images, at: index, source: source, api: api, channel: channel?.target)
        dismiss()
    }

    struct ChannelSelection {
        let target: ChannelTarget
        let select: () -> Void
    }
}

extension View {
    /// Presents the window's `ChannelInteraction.presentedAttachment`, a video in its player sheet
    /// or a file in Quick Look, so it opens even from a window with no channel selected.
    func presentedAttachments(_ interaction: ChannelInteraction) -> some View {
        modifier(PresentedAttachments(interaction: interaction))
    }
}

private struct PresentedAttachments: ViewModifier {
    let interaction: ChannelInteraction

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { interaction.presentedAttachment.flatMap { $0.attachment.isVideo ? $0 : nil } },
                                 set: { interaction.presentedAttachment = $0 })) {
                TranscriptVideoSheet(attachment: $0.attachment, url: $0.url)
            }
            .quickLookPreview(Binding(get: { interaction.presentedAttachment.flatMap { $0.attachment.isVideo ? nil : $0.url } },
                                      set: { if $0 == nil { interaction.presentedAttachment = nil } }))
    }
}

/// How an image tile opens the viewer: its position among its message's images.
struct TranscriptAttachmentViewing {
    let source: TranscriptImageSource
    let images: [ChannelAttachment]
    let imageIndex: Int
    let frames: ImageViewerThumbnailFrames
}

private struct TranscriptAttachment: View {
    let attachment: ChannelAttachment
    let api: ChannelAPI
    /// An image's filename, or its position when it has none.
    var imageName: String?
    var viewing: TranscriptAttachmentViewing?
    var delete: (() -> Void)?
    @ViewState private var localURL: URL?
    @ViewState private var thumbnail: CGImage?
    @ViewState private var failed = false
    @ViewState private var previewURL: URL?
    @ViewState private var retry = 0
    @FocusState private var isFocused: Bool
    @AccessibilityFocusState private var isAccessibilityFocused: Bool
    @Environment(ImageViewer.self) private var viewer: ImageViewer?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.channelIntelligence) private var intelligence
    @Environment(\.displayScale) private var displayScale
    @AppStorage(IntelligenceSettings.describesImages) private var describesImages = true

    private var name: String { imageName ?? attachment.displayName }

    /// Asked for as the tile appears, while VoiceOver is running.
    private var descriptionRequest: AltTextRequest? {
        guard attachment.isImage, TranscriptImageDescriptionSession.isActive(voiceOver: voiceOver, isOn: describesImages,
                                                                  using: intelligence) else { return nil }
        return TranscriptImageDescriptionSession.request(for: attachment, api: api, file: localURL, priority: .visible)
    }

    /// The tile steps aside only while the viewer's image stands in for it, zooming out of it or
    /// back into it. A crossfade, and so every transition under Reduce Motion, leaves it in place.
    private var isStoodInFor: Bool {
        guard !reduceMotion, let viewer, let viewing, let session = viewer.session, viewer.standsInForTile
        else { return false }
        return session.source.messageID == viewing.source.messageID && viewer.index == viewing.imageIndex
    }

    private func view() {
        guard let viewer, let viewing else {
            previewURL = localURL
            return
        }
        viewer.open(images: viewing.images, at: viewing.imageIndex, source: viewing.source, api: api,
                    thumbnails: viewing.frames)
    }

    var body: some View {
        Group {
            if attachment.isImage {
                imageTile(thumbnail ?? ChannelThumbnails.remembered(for: attachment, api: api))
            } else if attachment.isVideo, let address = attachment.url, let url = api.resourceURL(address) {
                TranscriptVideo(attachment: attachment, url: url, api: api) {
                    TranscriptVideoSheet(attachment: attachment, url: url)
                }
            } else {
                TranscriptFileRow(attachment: attachment, api: api)
            }
        }
        .modifier(TranscriptSpikeTileExtras(previewURL: $previewURL))
        .contextMenu {
            Button("Quick Look") { Task { await quickLook() } }
            if let address = attachment.url, let url = api.resourceURL(address) {
                Link("Open in Browser", destination: url)
            }
            if let delete {
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive, action: delete)
            }
        }
    }

    /// An image's file is already here, and a video or file downloads first.
    private func quickLook() async {
        if let localURL {
            previewURL = localURL
        } else {
            previewURL = try? await ChannelAttachmentCache.shared.file(for: attachment, api: api, reload: false)
        }
    }

    /// A loading image holds its final size, from its inline header or from the cached file of an
    /// earlier load, so the row never grows when the preview lands. Only a remote image the app has
    /// never loaded resizes, once.
    private func imageTile(_ thumbnail: CGImage?) -> some View {
        let sizeStart = DispatchTime.now().uptimeNanoseconds
        let measured = ChannelImageDecoder.pixelSize(for: attachment, api: api)
        TranscriptListItemCost.notePixelSize(DispatchTime.now().uptimeNanoseconds - sizeStart, name: attachment.displayName)
        let pixels = measured
            ?? thumbnail.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 120, height: 90)
        let size = ChannelThumbnails.boxSize(fitting: pixels)
        let tile = RoundedRectangle.transcriptAttachment
        // An image that couldn't load keeps its tile, and choosing it tries again.
        let isBroken = thumbnail == nil && failed
        let action: () -> Void = isBroken ? { retry += 1 } : { view() }
        return Button(action: action) {
            ZStack {
                tile.fill(.quaternary.opacity(0.3))
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size.width, height: size.height)
                } else if isBroken {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                } else if !TranscriptListSpike.dropsProgress {
                    DelayedProgressView().controlSize(.small)
                }
            }
            .frame(width: max(44, size.width), height: max(44, size.height))
            .clipShape(tile)
            .transcriptAttachmentEdge(tile)
            .shadow(color: .black.opacity(thumbnail == nil || colorScheme == .dark ? 0 : 0.1), radius: 3, y: 1)
            .onGeometryChange(for: CGRect.self) { proxy in
                // The image's own frame inside the tile, which the viewer zooms out of and back into.
                let frame = proxy.frame(in: .global)
                return CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height)
            } action: { frame in
                if let viewing { viewing.frames.frames[viewing.imageIndex] = frame }
            }
        }
        .buttonStyle(.plain)
        .opacity(isStoodInFor ? 0 : 1)
        .focused($isFocused)
        .accessibilityFocused($isAccessibilityFocused)
        .onKeyPress(.return) {
            action()
            return .handled
        }
        .onChange(of: viewer?.focusReturn) { _, focus in
            guard let focus, let viewing, focus.messageID == viewing.source.messageID,
                  focus.index == viewing.imageIndex else { return }
            isFocused = true
            isAccessibilityFocused = true
        }
        .accessibilityLabel("View \(name)")
        .accessibilityValue(isBroken ? "Couldn't load" : thumbnail == nil ? "Loading"
            : TranscriptImageDescriptionSession.value(TranscriptImageDescriptionSession.shared.text(for: descriptionRequest)))
        .accessibilityHint(isBroken ? "Tries again" : "")
        .modifier(TranscriptSpikeTileHelp(text: isBroken ? "Couldn't load this image. Click to try again." : "View \(name)"))
        .task(id: retry) { await load() }
        .task(id: descriptionRequest) {
            guard let descriptionRequest else { return }
            await TranscriptImageDescriptionSession.shared.describe(descriptionRequest, using: intelligence)
        }
    }

    private func load() async {
        failed = false
        do {
            // The load runs to its end even when its task is cancelled, so the tile keeps what loaded.
            let loaded = try await TranscriptThumbnails.load(for: attachment, api: api, scale: displayScale,
                                                             reload: retry > 0)
            thumbnail = loaded.image
            localURL = loaded.file
        } catch is CancellationError {
            return
        } catch {
            // An image that downloaded but can't be decoded still opens in Quick Look.
            localURL = ChannelAttachmentCache.cachedFile(for: attachment, api: api)
            failed = true
        }
    }
}

/// The player in a sheet: the system's, or WebKit's for a format the system can't decode.
private struct TranscriptVideoSheet: View {
    let attachment: ChannelAttachment
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(attachment.displayName).font(.headline).lineLimit(1)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Group {
                if attachment.playsInSystemPlayer {
                    TranscriptPlayer(url: url)
                } else {
                    TranscriptWebVideo(url: url)
                }
            }
            .frame(minWidth: 560, minHeight: 340)
        }
    }
}

/// The system's player. SwiftUI's `VideoPlayer` crashes building its metadata on macOS 27.2.
private struct TranscriptPlayer: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = AVPlayer(url: url)
        view.player?.play()
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
    }
}

/// The shared thumbnails, with the SVG rasterizer ImageIO lacks.
@MainActor
enum TranscriptThumbnails {
    static func load(for attachment: ChannelAttachment, api: ChannelAPI, scale: CGFloat,
                     reload: Bool = false) async throws -> (image: CGImage, file: URL) {
        try await ChannelThumbnails.load(for: attachment, api: api, scale: scale, reload: reload, fallback: svg)
    }

    nonisolated static let svg: ChannelThumbnails.Fallback = { file, bound in
        try TranscriptSVGImage.decode(file, maximumPixelSize: bound)
    }
}

enum TranscriptSVGImage {
    static let maximumPixelSize = 8192

    static func decode(_ file: URL, maximumPixelSize: Int) throws -> ArtifactDecodedImage {
        let data = try Data(contentsOf: file)
        guard let image = NSImage(data: data) else { throw ChannelAttachmentError.invalidImage }
        let size = image.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw ChannelAttachmentError.invalidImage
        }
        try Task.checkCancellation()
        let edge = CGFloat(min(Self.maximumPixelSize, max(1, maximumPixelSize)))
        let longest = max(size.width, size.height)
        let width = max(1, Int(ceil(size.width / longest * edge)))
        let height = max(1, Int(ceil(size.height / longest * edge)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ChannelAttachmentError.invalidImage
        }
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height),
                   from: .zero, operation: .copy, fraction: 1)
        guard let bitmap = context.makeImage() else { throw ChannelAttachmentError.invalidImage }
        return ArtifactDecodedImage(image: bitmap, size: size)
    }
}

/// Measurement t1562: `-noextras` leaves out the tile's Quick Look presenter.
private struct TranscriptSpikeTileExtras: ViewModifier {
    @Binding var previewURL: URL?

    func body(content: Content) -> some View {
        if TranscriptListSpike.dropsTileExtras {
            content
        } else {
            content.quickLookPreview($previewURL)
        }
    }
}

private struct TranscriptSpikeTileHelp: ViewModifier {
    let text: String

    func body(content: Content) -> some View {
        if TranscriptListSpike.dropsTileExtras { content } else { content.help(text) }
    }
}
