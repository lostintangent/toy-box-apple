import SwiftUI

/// A message's attachments in one row, 8 points apart, that scrolls sideways once they overflow.
/// One tile is about 240 points at most, which fits the narrowest lane, so it skips the scroll view.
/// Choosing by count means a resize or a loading image never swaps the tiles' views. Each app
/// supplies its own tiles. The row keeps the tile the image viewer presents in view, so
/// the viewer can close into it.
public struct TranscriptAttachmentStrip<Tile: View>: View {
    let count: Int
    let alignment: UnitPoint
    /// The position of the attachment the viewer presents from this message, if any.
    let presented: Int?
    let tile: (Int) -> Tile

    public init(count: Int, alignment: UnitPoint, presented: Int?, @ViewBuilder tile: @escaping (Int) -> Tile) {
        self.count = count
        self.alignment = alignment
        self.presented = presented
        self.tile = tile
    }

    public static var spacing: CGFloat { 8 }
    static var shadowRoom: CGFloat { 4 }

    public var body: some View {
        if count > 1 {
            scrollingTiles
        } else {
            tiles
                .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
        }
    }

    private var tiles: some View {
        HStack(alignment: .top, spacing: Self.spacing) {
            ForEach(0..<count, id: \.self) { index in tile(index).id(index) }
        }
    }

    private var scrollingTiles: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                tiles
                    // Room for the tiles' shadows inside the strip's clip, without moving its edges.
                    .padding(Self.shadowRoom)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(-Self.shadowRoom)
            // Never, not hidden: with a mouse or "Always" scroll bars, hidden still shows a legacy
            // scroller, which would make an overflowing strip 17 points taller than a fitting one.
            .scrollIndicators(.never)
            // A row that fits never bounces, so a sideways drag across it stays with the transcript.
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .defaultScrollAnchor(alignment, for: .alignment)
            .onChange(of: presented) { _, position in
                guard let position else { return }
                withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(position) }
            }
        }
    }
}

extension Shape where Self == RoundedRectangle {
    /// An attachment tile's corners.
    public static var transcriptAttachment: RoundedRectangle {
        #if os(iOS)
        RoundedRectangle(cornerRadius: 10)
        #else
        RoundedRectangle(cornerRadius: 8)
        #endif
    }
}

extension Font {
    /// A video or file tile's label.
    static var transcriptAttachment: Font {
        #if os(iOS)
        .subheadline
        #else
        .callout
        #endif
    }
}

extension View {
    /// The hairline that keeps an image attachment's edge visible when its own margin is white or
    /// black, drawn inside the tile's shape.
    public func transcriptAttachmentEdge<S: InsettableShape>(_ shape: S) -> some View {
        modifier(TranscriptAttachmentEdge(shape: shape))
    }
}

private struct TranscriptAttachmentEdge<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay(shape.strokeBorder(
            Color.primary.opacity(contrast == .increased ? 0.4 : colorScheme == .dark ? 0.14 : 0.1), lineWidth: 1))
    }
}
