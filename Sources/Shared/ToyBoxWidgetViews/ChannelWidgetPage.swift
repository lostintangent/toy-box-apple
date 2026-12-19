import CoreGraphics
import SwiftUI
import ToyBoxKit

/// A channel's widget as a page of its inbox card: its medium's blocks, flush on the card and growing to
/// show every one. The card's heading and switch already name it, so it draws no header, and its controls
/// take the app's accent rather than the widget's tint. A stale page says how old it is at its top. The
/// caller makes each button, which sends like a reply.
package struct ChannelWidgetPage<Action: View>: View {
    let widget: ChannelWidget
    /// The last update, when the widget couldn't reach its server since.
    let staleSince: Date?
    let images: [String: CGImage]
    let action: (ChannelWidget.Button) -> Action

    package init(_ widget: ChannelWidget, staleSince: Date? = nil, images: [String: CGImage] = [:],
                 @ViewBuilder action: @escaping (ChannelWidget.Button) -> Action) {
        self.widget = widget
        self.staleSince = staleSince
        self.images = images
        self.action = action
    }

    package var body: some View {
        let now = Date.now
        TimelineView(.explicit([now] + widget.changes(after: now, through: now.addingTimeInterval(86_400),
                                                      calendar: .current))) { timeline in
            if let staleSince {
                stack(at: timeline.date) {
                    Label {
                        Text(staleSince, format: .relative(presentation: .named))
                    } icon: {
                        Image(systemName: "clock")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Updated \(staleSince, format: .relative(presentation: .named))"))
                }
            } else {
                stack(at: timeline.date) { EmptyView() }
            }
        }
        .environment(\.channelWidgetGrows, true)
        .tint(.accentColor)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func stack<Header: View>(at date: Date, @ViewBuilder header: @escaping () -> Header) -> some View {
        ChannelWidgetStack(blocks: widget.medium, date: date, prominent: false,
                           lead: widget.medium.flatMap(\.figures).first, images: images,
                           buttons: ChannelWidgetButtons(tint: .accentColor, tap: { _ in .ready }, action: action),
                           header: header)
    }
}

private struct ChannelWidgetGrowsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// A widget drawn in the app grows to show every block, where the Home Screen's fits its fixed size.
    package var channelWidgetGrows: Bool {
        get { self[ChannelWidgetGrowsKey.self] }
        set { self[ChannelWidgetGrowsKey.self] = newValue }
    }
}
