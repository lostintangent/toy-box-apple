import ToyBoxKit
import SwiftUI

extension ChannelAgent.StatusLine {
    /// A failed run's red is the system's Increase Contrast red, since its standard red falls below 4.5:1 on a
    /// light surface.
    package func textColor(in scheme: ColorScheme) -> Color {
        switch cue {
        case .working: .primary.opacity(0.85)
        case .error: scheme == .dark
            ? Color(.sRGB, red: 255.0 / 255, green: 105.0 / 255, blue: 97.0 / 255, opacity: 1)
            : Color(.sRGB, red: 215.0 / 255, green: 0, blue: 21.0 / 255, opacity: 1)
        case .none, .waiting: ChannelInk.secondary
        }
    }

    package static func waitingCue(in scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(.sRGB, red: 244.0 / 255, green: 190.0 / 255, blue: 102.0 / 255, opacity: 1)
            : Color(.sRGB, red: 154.0 / 255, green: 103.0 / 255, blue: 0, opacity: 1)
    }
}
