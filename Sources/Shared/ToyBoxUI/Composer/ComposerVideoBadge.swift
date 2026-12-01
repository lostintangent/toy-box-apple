import SwiftUI

/// Marks a tray tile as a video, over its first frame or the fill that stands in for one.
public struct ComposerVideoBadge: View {
    public init() {}

    public var body: some View {
        Image(systemName: "play.circle.fill")
            .font(.system(size: 20))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, Color.black.opacity(0.5))
            .accessibilityLabel("Video")
    }
}
