import ToyBoxKit
import Foundation
import OSLog
import ToyBoxWidgetViews

/// The app keeps this snapshot current while it runs, so the Mac's widget only reads it and never reaches a server.
enum WidgetSnapshotReader {
    private static let logger = Logger(subsystem: "dev.toybox.desktop.widget", category: "Snapshot")

    static func load() -> NeedsYouSnapshot? {
        guard Bundle.main.object(forInfoDictionaryKey: NeedsYouSnapshot.groupInfoKey) as? String == NeedsYouSnapshot.appGroup,
              let directory = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: NeedsYouSnapshot.appGroup
              ) else {
            logger.error("The widget has no accessible app group.")
            return nil
        }
        return NeedsYouSnapshotReader.load(from: directory.appending(path: NeedsYouSnapshot.fileName), logger: logger)
    }
}
