import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// The row above the servers that opens every channel's inbox in one page. It counts the channels
/// with something for you, leading with the request bubble while any needs you, and shows neither
/// while they're caught up or before a server answers.
struct SidebarInboxRow: View {
    let summary: Inbox.Summary?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.channelTextScale) private var scale
    @Environment(\.backgroundProminence) private var prominence

    /// The channel rows' avatar width, `ChannelMark`'s default size.
    private static let markWidth: CGFloat = 30

    /// The key window's accent selection, where every custom color yields to white.
    private var emphasized: Bool { prominence == .increased }

    var body: some View {
        HStack(spacing: 10) {
            // The glyph centers on the channels' avatars, and the title starts with their names.
            Image(systemName: "tray")
                .font(.system(size: 15 * scale))
                .foregroundStyle(emphasized ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                .frame(width: Self.markWidth)
            Text("Inbox")
                .font(.system(size: 13 * scale))
                .lineLimit(1)
            Spacer(minLength: 6)
            if let summary, summary.channelCount > 0 {
                HStack(spacing: 6) {
                    if summary.needsYou {
                        Image(systemName: Channel.Attention.waiting.symbol).font(.system(size: 13))
                            .foregroundStyle(emphasized ? .white : Channel.Attention.waiting.color(in: colorScheme))
                    }
                    Text(summary.channelCount, format: .number)
                        .font(.system(size: 13 * scale))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 32 * scale)
        .contentShape(Rectangle())
        .help(summary?.text ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Inbox")
        .accessibilityValue(summary?.text ?? "")
    }
}
