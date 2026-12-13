import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// The row above the servers that opens every channel's inbox in one page, two lines like a
/// channel's row. Its second line says what's waiting, with the request bubble while any channel
/// needs you or the unread dot while any has messages, and it says nothing before a server answers.
struct SidebarInboxRow: View {
    let summary: Inbox.Summary?
    /// Only a collapsed split view draws the chevron, as on the channel rows.
    var isCollapsed = false
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let markSize: CGFloat = 28
    private static let faceSize: CGFloat = 20

    var body: some View {
        HStack(spacing: 12) {
            ChannelMark.shape(size: Self.markSize)
                .fill(.blue)
                .overlay {
                    Image(systemName: "tray.fill")
                        .font(.system(size: Self.markSize * 14 / 30, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: Self.markSize, height: Self.markSize)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Inbox")
                        .font(.headline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isCollapsed {
                        Image(systemName: "chevron.forward")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(uiColor: prominence == .increased ? .white : .tertiaryLabel))
                    }
                }
                if let summary {
                    HStack(spacing: 8) {
                        Text(summary.text)
                            .font(.subheadline)
                            .foregroundStyle(summary.channelCount > 0 ? textInk : ChannelInk.secondary(for: prominence))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        mark(summary).fixedSize()
                    }
                    .frame(minHeight: Self.faceSize)
                }
            }
        }
        .padding(.vertical, 12)
        .frame(minHeight: 72)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Inbox")
        .accessibilityValue(summary?.text ?? "")
        .accessibilityAddTraits(.isButton)
    }

    private var textInk: AnyShapeStyle {
        prominence == .increased ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)
    }

    @ViewBuilder private func mark(_ summary: Inbox.Summary) -> some View {
        if summary.needsYou {
            let waiting = Channel.Attention.waiting
            Image(systemName: waiting.symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(prominence == .increased ? .white : waiting.color(in: colorScheme))
        } else if summary.channelCount > 0 {
            Circle()
                .fill(prominence == .increased ? .white : Channel.Attention.unread.color(in: colorScheme))
                .frame(width: 7, height: 7)
        }
    }
}
