import CoreGraphics
@testable import ToyBoxClient
import ToyBoxKit
import SwiftUI
import Testing
import ToyBoxTesting
import ToyBoxUI

/// Both apps draw an inbox message through this row, so it decides where each part sits on either.
@MainActor
struct InboxMessageRowTests {
    @Test func aRequestWithoutWordsCentersItsMarkWhereItsWordsWouldStart() throws {
        let catalog = ChannelCatalogStore(api: try MockTransport { _, _ in .init() }.api())
        let channel = testState().channel
        let inbox = InboxCards.Inbox(target: try #require(ChannelTarget(serverURL: "http://localhost", channelID: channel.id)),
                                     channel: channel, agents: [])
        let style = InboxMessageStyle(gutter: 22, mark: 16, dot: 7, symbol: .system(size: 13), body: .system(size: 14),
                                      caption: .system(size: 12), avatar: 16, label: .black, secondary: .gray,
                                      bubble: (spacing: 8, inset: 10, canvasIsBlack: false),
                                      choices: (spacing: 6, font: .system(size: 11)))
        func markRows(_ text: String) throws -> ClosedRange<Int> {
            let request = ChannelMessage(
                id: "m1", sequence: 1, timestamp: "2026-10-01T00:00:00Z", sender: .agent(channel.id), content: .text(text),
                request: true, attachments: [ChannelAttachment(url: "http://localhost/a.png", mimeType: "image/png")],
                replies: ["Yes", "Not yet"])
            let row = InboxMessageRow(message: request, inbox: inbox, catalog: catalog, style: style, now: .now,
                                      onRead: {}, onChoose: { _ in }) { _ in
                Text(text).font(.system(size: 14))
            } attachments: {
                Color.blue.frame(width: 48, height: 48)
            }
            return try #require(inkedRows(of: row.frame(width: 320).background(.white), leading: 22))
        }
        // Without the blank first line, the mark would center on the choices' labels, below the image.
        #expect(try markRows("") == markRows("Where should the library go?"))
    }

    /// The rows where anything but the white background shows in the leading `width` points.
    private func inkedRows(of content: some View, leading width: Int) -> ClosedRange<Int>? {
        let renderer = ImageRenderer(content: content)
        var rows: [Int] = []
        renderer.render { size, draw in
            let (columns, height) = (Int(size.width.rounded(.up)), Int(size.height.rounded(.up)))
            var pixels = [UInt8](repeating: 0, count: columns * height * 4)
            pixels.withUnsafeMutableBytes { bytes in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                    data: bytes.baseAddress, width: columns, height: height, bitsPerComponent: 8, bytesPerRow: columns * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                draw(context)
            }
            rows = (0..<height).filter { row in
                (0..<width).contains { column in
                    let pixel = (row * columns + column) * 4
                    return pixels[pixel..<pixel + 3].contains { $0 < 200 }
                }
            }
        }
        return rows.first.flatMap { first in rows.last.map { first...$0 } }
    }
}
