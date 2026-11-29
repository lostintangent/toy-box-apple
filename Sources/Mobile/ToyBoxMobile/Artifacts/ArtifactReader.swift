import ToyBoxClient
import ToyBoxKit
import Foundation
import Observation
import ToyBoxUI

@MainActor @Observable
final class ArtifactReader {
    let original = ArtifactOriginal()
    var imageRevision = 0
    @ObservationIgnored var markdownOffsets: [String: CGFloat] = [:]
    @ObservationIgnored var webReadingStates: [String: ArtifactWebRenderer.Reading] = [:]
    @ObservationIgnored weak var webRenderer: ArtifactWebRenderer?
    @ObservationIgnored weak var imageView: ArtifactImageScrollView?

    func reset() {
        original.reset()
        markdownOffsets = [:]
        webRenderer?.stop()
        webRenderer = nil
        for state in webReadingStates.values { state.position.cancel() }
        webReadingStates = [:]
        imageView?.stop()
        imageView = nil
    }

    func reload(_ session: ChannelArtifactSession) {
        if let id = session.artifact?.id, let state = webRenderer?.readingState { webReadingStates[id] = state }
        session.reload()
    }
}
