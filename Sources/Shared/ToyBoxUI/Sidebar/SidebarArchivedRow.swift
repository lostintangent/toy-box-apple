import SwiftUI

/// The Archived row that ends a server's channels while Show Archived Channels is on. Its chevron
/// turns down while the archived channels show beneath it, and it never shows their attention.
/// Each app gives it its list's insets, and the Mac its rows' hover fill.
public struct SidebarArchivedRow: View {
    let count: Int
    let isOpen: Bool
    /// The Mac's channel text scale. The phone's row follows Dynamic Type.
    let scale: CGFloat
    let toggle: () -> Void

    public init(count: Int, isOpen: Bool, scale: CGFloat = 1, toggle: @escaping () -> Void) {
        self.count = count
        self.isOpen = isOpen
        self.scale = scale
        self.toggle = toggle
    }

    public var body: some View {
        Button(action: toggle) {
            HStack(spacing: Self.spacing) {
                // In the mark's slot.
                Image(systemName: "archivebox").font(markFont).frame(width: Self.markWidth)
                    .foregroundStyle(.secondary)
                // Each part takes its own level, since a tertiary inside a secondary dims twice.
                HStack(alignment: .firstTextBaseline, spacing: Self.countGap) {
                    Text("Archived").foregroundStyle(.secondary)
                    Text(count, format: .number).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(chevronFont)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: Self.chevronWidth)
            }
            .font(font)
            .padding(Self.insets)
            .frame(minHeight: minHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Archived")
        .accessibilityValue("\(count) \(count == 1 ? "channel" : "channels")")
        .accessibilityHint(isOpen ? "Hides the archived channels" : "Shows the archived channels")
    }

    #if os(macOS)
    // The Mac's rows, with the chevron centered on their attention marks, and the count as far from
    // its name as the inspector's section counts.
    private static let spacing: CGFloat = 10
    private static let markWidth: CGFloat = 30
    private static let countGap = ChannelOverviewHeaderLayout.nameCountGap
    private static let chevronWidth: CGFloat? = 16
    private static let insets = EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
    private var font: Font { .system(size: 13 * scale, weight: .medium) }
    private var markFont: Font { .system(size: 14 * scale) }
    private var chevronFont: Font { .system(size: 10 * scale, weight: .semibold) }
    private var minHeight: CGFloat { 36 * scale }
    #else
    // The phone's rows, with the count as far from its name as the server header's.
    private static let spacing: CGFloat = 12
    private static let markWidth: CGFloat = 28
    private static let countGap: CGFloat = 8
    private static let chevronWidth: CGFloat? = nil
    private static let insets = EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0)
    private var font: Font { .body }
    private var markFont: Font { .body }
    private var chevronFont: Font { .footnote.weight(.semibold) }
    private var minHeight: CGFloat { 44 }
    #endif
}
