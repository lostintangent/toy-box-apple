import SwiftUI

package struct ChannelTaskStatusSymbol: View {
    package let status: String
    private let secondary: Color
    @Environment(\.colorScheme) private var scheme

    package init(status: String, secondary: Color = .secondary) {
        self.status = status
        self.secondary = secondary
    }

    package var body: some View {
        icon.accessibilityHidden(true)
    }

    @ViewBuilder
    private var icon: some View {
        switch status {
        case "done":
            // The check is knocked out of the green, since a white check on system green measures about 2:1.
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.monochrome)
                .fontWeight(.semibold)
                .foregroundStyle(ChannelTaskColors.changes(in: scheme).added)
        case "blocked":
            Image(systemName: "exclamationmark.circle.fill")
                .symbolRenderingMode(.palette)
                .fontWeight(.semibold)
                .foregroundStyle(.white, .red)
        case "in_progress":
            Image(systemName: "circle.lefthalf.filled").foregroundStyle(secondary)
        default:
            Image(systemName: "circle").foregroundStyle(secondary)
        }
    }
}
