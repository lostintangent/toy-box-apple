import ToyBoxKit
import SwiftUI
import ToyBoxWidgetViews
import WidgetKit

struct MobileNeedsYouWidgetContent: View {
    let entry: NeedsYouEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryRectangular {
            lockScreen
        } else {
            homeScreen
        }
    }

    private var homeScreen: some View {
        ViewThatFits(in: .vertical) {
            ForEach(rowLimits, id: \.self) { limit in
                NeedsYouWidgetContent(entry: entry, replyTargetSize: 44, maximumRequests: limit)
            }
        }
    }

    private var rowLimits: [Int] {
        switch family {
        case .systemLarge: [5, 4, 3, 2, 1]
        case .systemMedium: [2, 1]
        default: [1]
        }
    }

    /// Only a count, since the Lock Screen shows without unlocking, so no question or update time.
    private var lockScreen: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch entry.snapshot?.status(at: entry.date) ?? .notConnected {
            case .waiting(let count):
                Text(count == 1 ? "1 channel needs you" : "\(count) channels need you")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            case .empty:
                NeedsYouEmptyState()
            case .stale(_, let updatedAt):
                Text("May be out of date").font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Last update \(updatedAt, format: .dateTime.hour().minute())")
                    .font(.caption2).foregroundStyle(.secondary)
            case .notConnected:
                Text("Open Toy Box to connect").font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(NeedsYouSnapshot.mainURL)
    }
}
