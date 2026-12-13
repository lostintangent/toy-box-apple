import ToyBoxKit
import SwiftUI
import Testing
import ToyBoxUI
import UIKit
@testable import ToyBoxMobile

@MainActor
struct SidebarAttentionTests {
    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func unreadAddsOnlyATrailingSevenPointDot(scheme: ColorScheme, selected: Bool) throws {
        let plain = try rendered(attention: nil, scheme: scheme, selected: selected)
        let unread = try rendered(attention: .unread, scheme: scheme, selected: selected)
        #expect(unread.width == plain.width && unread.height == plain.height)
        let before = plain.pixels
        let after = unread.pixels
        let changed = (0..<(unread.width * unread.height)).filter { pixel in
            let start = pixel * 4
            return before[start..<(start + 4)] != after[start..<(start + 4)]
        }
        let left = try #require(changed.map { $0 % unread.width }.min())
        let right = try #require(changed.map { $0 % unread.width }.max())
        let top = try #require(changed.map { $0 / unread.width }.min())
        let bottom = try #require(changed.map { $0 / unread.width }.max())
        #expect(right - left + 1 == 21, "Only the 7pt dot may be drawn, not an Unread label.")
        #expect(bottom - top + 1 == 21)
        let bubble = try markColumns(.waiting, scheme: scheme, selected: selected)
        #expect(abs(left + right - bubble.lowerBound - bubble.upperBound) <= 2, "The dot centers where the reply bubble does.")

        let expected = selected ? Color.white : Channel.Attention.unread.color(in: scheme)
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let color = UIColor(expected).resolvedColor(with: traits)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        #expect(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        let center = (((top + bottom) / 2) * unread.width + (left + right) / 2) * 4
        for (index, component) in [red, green, blue].enumerated() {
            #expect(abs(Int(after[center + index]) - Int((component * 255).rounded())) <= 1)
        }
    }

    @Test(arguments: [Channel.Attention.waiting, .finished], [ColorScheme.light, .dark])
    func otherAttentionStatesDrawOnlyTheirTrailingSymbol(attention: Channel.Attention, scheme: ColorScheme) throws {
        let symbol = try markColumns(attention, scheme: scheme, selected: false)
        #expect(symbol.count <= 60, "A status symbol must not include visible status words.")
        let bubble = try markColumns(.waiting, scheme: scheme, selected: false)
        #expect(abs(symbol.lowerBound + symbol.upperBound - bubble.lowerBound - bubble.upperBound) <= 2,
                "The symbol centers where the reply bubble does.")
        let width = try rendered(attention: nil, scheme: scheme, selected: false).width
        #expect(bubble.upperBound >= width - 6, "The bubble stays at the row's trailing edge.")
    }

    #if DEBUG
    @Test(arguments: [Channel.Attention.unread, .waiting, .finished], [ColorScheme.light, .dark])
    func attentionRemainsSpokenInTheSingleChannelAccessibilityElement(
        attention: Channel.Attention, scheme: ColorScheme
    ) throws {
        let host = UIHostingController(rootView: row(attention: attention)
            .environment(\.colorScheme, scheme)
            .dynamicTypeSize(.large))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 360, height: 100))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        let elements = MobileAutomationTree(windows: [window]).elements
        #expect(elements.count == 1)
        let channel = try #require(elements.first)
        #expect(channel.label == "Workshop")
        let spoken = switch attention {
        case .unread: "Unread messages"
        case .waiting: "Waiting for your response"
        case .finished: "All tasks completed"
        }
        #expect(channel.value.contains(spoken))
    }
    #endif

    private func row(attention: Channel.Attention?) -> some View {
        ChannelSidebarRow(
            channel: Channel(id: "workshop", name: "Workshop", directory: "/Projects/Workshop",
                             model: .init(provider: "test", name: "test"),
                             updatedAt: "2026-10-26T12:00:00Z"),
            agents: [], working: [], attention: attention,
            now: Date(timeIntervalSince1970: 1_793_016_000))
    }

    /// The columns a mark draws in, against the same row without one.
    private func markColumns(_ attention: Channel.Attention, scheme: ColorScheme, selected: Bool) throws
        -> ClosedRange<Int> {
        let plain = try rendered(attention: nil, scheme: scheme, selected: selected)
        let marked = try rendered(attention: attention, scheme: scheme, selected: selected)
        try #require(marked.width == plain.width && marked.height == plain.height)
        let columns = (0..<(plain.width * plain.height)).filter { pixel in
            let start = pixel * 4
            return plain.pixels[start..<(start + 4)] != marked.pixels[start..<(start + 4)]
        }.map { $0 % plain.width }
        return try #require(columns.min())...(try #require(columns.max()))
    }

    private func rendered(attention: Channel.Attention?, scheme: ColorScheme, selected: Bool) throws
        -> (width: Int, height: Int, pixels: [UInt8]) {
        let image = try render(row(attention: attention)
            .frame(width: 360)
            .background(selected ? Color.blue : (scheme == .dark ? Color.black : Color.white))
            .environment(\.colorScheme, scheme)
            .environment(\.backgroundProminence, selected ? .increased : .standard)
            .dynamicTypeSize(.large), scale: 3)
        let pixels = try rgba(image)
        let opaque = stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 255 }
        try #require(opaque, "Incomplete render: an opaque row background left transparent pixels.")
        return (image.width, image.height, pixels)
    }
}
