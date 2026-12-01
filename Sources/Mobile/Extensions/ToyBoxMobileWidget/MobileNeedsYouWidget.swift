import ToyBoxKit
import OSLog
import SwiftUI
import ToyBoxMobileIntegrations
import ToyBoxWidgetViews
import WidgetKit

struct MobileNeedsYouWidget: Widget {
    let kind = NeedsYouSnapshot.kind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MobileNeedsYouProvider()) { entry in
            MobileNeedsYouWidgetContent(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Toy Box")
        .description("See which channels need your attention.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
    }
}

struct MobileNeedsYouProvider: TimelineProvider {
    func placeholder(in context: Context) -> NeedsYouEntry {
        .init(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (NeedsYouEntry) -> Void) {
        completion(.init(date: .now, snapshot: MobileWidgetSnapshotReader.load()))
    }

    // The phone app is usually suspended, so each timeline fetches the servers' requests itself.
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<NeedsYouEntry>) -> Void) {
        Task { @MainActor in
            let snapshot: NeedsYouSnapshot?
            do {
                let publisher = try MobileWidgetSnapshotPublisher(reload: {})
                snapshot = try await publisher.refresh()
            } catch {
                Logger(subsystem: "dev.toybox.mobile.widget", category: "Snapshot")
                    .error("Could not refresh the widget timeline: \(error.localizedDescription, privacy: .public)")
                snapshot = MobileWidgetSnapshotReader.load()
            }
            completion(NeedsYouEntry.timeline(snapshot: snapshot, now: .now))
        }
    }
}

enum MobileWidgetSnapshotReader {
    private static let logger = Logger(subsystem: "dev.toybox.mobile.widget", category: "Snapshot")

    static func load() -> NeedsYouSnapshot? {
        guard let directory = try? MobileSharedContainer.url() else {
            logger.error("The widget has no accessible app group.")
            return nil
        }
        return NeedsYouSnapshotReader.load(from: directory.appending(path: NeedsYouSnapshot.fileName), logger: logger)
    }
}
