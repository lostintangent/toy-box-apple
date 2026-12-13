import SwiftUI
import ToyBoxClient
import ToyBoxUI
import UIKit

/// The toolbar's Inbox, which pushes every channel's inbox in one page, its tray wearing the mark
/// its summary chooses.
struct SidebarInboxButton: View {
    let summary: Inbox.Summary
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Button(action: action) {
            Label { Text("Inbox") } icon: { Image(uiImage: tray) }
        }
        // A toolbar drops an accessibility value, so the label carries what the mark means.
        .accessibilityLabel(summary.label)
        .accessibilityIdentifier("inbox")
    }

    /// The size a toolbar draws its symbols at, which never grows with the text size.
    private static let pointSize: CGFloat = 17

    /// A toolbar draws a symbol in one color, so the tray and its colored mark become one original
    /// image, with room for the mark that its alignment leaves out so the tray stays centered.
    private var tray: UIImage {
        let configuration = UIImage.SymbolConfiguration(pointSize: Self.pointSize, weight: .regular, scale: .large)
        guard let symbol = UIImage(systemName: "tray", withConfiguration: configuration) else { return UIImage() }
        let overflow = InboxTray.overflow(width: symbol.size.width)
        let renderer = ImageRenderer(content: InboxTray(attention: summary.attention)
            .font(.system(size: Self.pointSize)).imageScale(.large)
            .padding(.top, overflow).padding(.trailing, overflow)
            .environment(\.colorScheme, colorScheme))
        renderer.scale = displayScale
        guard let image = renderer.uiImage else { return UIImage() }
        var insets = symbol.alignmentRectInsets
        insets.top += overflow
        insets.right += overflow
        return image.withRenderingMode(.alwaysOriginal).withAlignmentRectInsets(insets)
    }
}
