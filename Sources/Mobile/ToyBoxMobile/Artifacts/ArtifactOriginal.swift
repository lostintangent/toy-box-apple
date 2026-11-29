import ToyBoxClient
import ToyBoxKit
import Foundation
import Observation
import QuickLook

/// An artifact's original file for Quick Look or the share sheet, used by the viewer and Overview's
/// artifact row. Each file downloads once, unless the viewer has already loaded it.
@MainActor @Observable
final class ArtifactOriginal {
    var preview: URL?
    var sharing: ArtifactShare?
    private(set) var isPreparing = false
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var files: [URL: URL] = [:]
    @ObservationIgnored private let download: ArtifactContent.Download

    init(download: @escaping ArtifactContent.Download = ArtifactDownload.file) { self.download = download }

    deinit { task?.cancel() }

    /// Shares or previews the file at `resource`, reusing `content` when it's this artifact's. A
    /// failure goes to `onError`, unless a newer request or `stop()` has replaced this one.
    func prepare(_ artifact: ChannelArtifact, from resource: URL, content: ArtifactContent?, sharing: Bool,
                 onError: @escaping @MainActor (String) -> Void) {
        guard !isPreparing else { return }
        let file = (content?.artifact.id == artifact.id ? content?.file : nil) ?? files[resource]
        let request = UUID()
        self.request = request
        isPreparing = true
        task = Task { [weak self, download] in
            defer {
                if let self, self.request == request {
                    isPreparing = false
                    task = nil
                }
            }
            do {
                let original: URL
                if let file { original = file }
                else { original = try await download(artifact, resource) }
                try Task.checkCancellation()
                guard let self, self.request == request else { return }
                files[resource] = original
                if sharing { self.sharing = ArtifactShare(file: original) }
                else if QLPreviewController.canPreview(original as NSURL) { preview = original }
                else { onError("Quick Look cannot preview this file. Use Share Original to open it in another app.") }
            } catch is CancellationError {
            } catch {
                guard let self, self.request == request else { return }
                onError(error.localizedDescription)
            }
        }
    }

    /// Ends a pending request, leaving a presented preview or share sheet open.
    func stop() {
        request = UUID()
        task?.cancel()
        task = nil
        isPreparing = false
    }

    /// Ends a pending request and closes what it presented.
    func cancel() {
        stop()
        preview = nil
        sharing = nil
    }

    /// Cancels, then forgets every downloaded file.
    func reset() {
        cancel()
        files = [:]
    }
}
