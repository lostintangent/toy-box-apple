import SwiftUI
import ToyBoxClient
import ToyBoxKit
import ToyBoxWidgetViews

/// A channel's widget as its inbox's page, drawn from its last load and loaded again as it shows. An
/// inbox has the page only while that load can be drawn, so a broken or unloaded widget never reaches
/// it. Its buttons press as the host sends, and the host scrolls it.
package struct InboxWidgetPage: View {
    let file: ChannelWidgetFile
    let widgets: ChannelWidgets?
    let press: (ChannelWidget.Button) -> Void

    package init(_ file: ChannelWidgetFile, widgets: ChannelWidgets?, press: @escaping (ChannelWidget.Button) -> Void) {
        (self.file, self.widgets, self.press) = (file, widgets, press)
    }

    package var body: some View {
        let loaded = widgets?.loaded(file)
        if let loaded, case .success(let widget) = loaded.widget {
            ChannelWidgetPage(widget, staleSince: loaded.isStale ? loaded.fetchedAt : nil,
                              images: loaded.images) { button in
                Button(button.title) { press(button) }
            }
            .task(id: file) { await widgets?.load(file) }
        }
    }
}
