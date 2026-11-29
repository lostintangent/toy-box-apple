import CoreGraphics
import SwiftUI
import Testing

/// Draws into the test's own bitmap before returning. `uiImage` returns an image-provider CGImage
/// that rasterizes through an IOSurface when first drawn, which once returned a correctly sized blank
/// image on CI (t465 and t510). `scale` is also the display scale, so layout snaps to its pixels.
@MainActor
func render(_ content: some View, scale: CGFloat = 1, width: CGFloat? = nil) throws -> CGImage {
    let renderer = ImageRenderer(content: content)
    renderer.proposedSize = ProposedViewSize(width: width, height: nil)
    renderer.scale = scale
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    var image: CGImage?
    renderer.render(rasterizationScale: scale) { size, draw in
        guard let context = CGContext(
            data: nil, width: Int((size.width * scale).rounded(.up)),
            height: Int((size.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: scale, y: scale)
        draw(context)
        image = context.makeImage()
    }
    return try #require(image)
}

/// An image's sRGB pixels as premultiplied RGBA bytes, row by row.
func rgba(_ image: CGImage) throws -> [UInt8] {
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    try pixels.withUnsafeMutableBytes { bytes in
        let context = try #require(CGContext(
            data: bytes.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: colorSpace, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
    }
    return pixels
}
