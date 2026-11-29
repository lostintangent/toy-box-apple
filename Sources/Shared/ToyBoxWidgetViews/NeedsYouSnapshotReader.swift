import ToyBoxKit
import Foundation
import OSLog

/// Reads the snapshot the app saved for its widgets and controls.
package enum NeedsYouSnapshotReader {
    /// Nil until the app saves one, or when another version saved it.
    package static func load(from file: URL, logger: Logger) -> NeedsYouSnapshot? {
        do {
            return try NeedsYouSnapshot(saved: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            logger.error("Could not read the widget snapshot: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
