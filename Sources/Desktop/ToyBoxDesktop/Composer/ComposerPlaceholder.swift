import SwiftUI
import ToyBoxClient

/// An empty composer's prompt, which offers an @mention on the Mac, and drops words in steps where it
/// doesn't fit rather than wrapping under the text view.
struct ComposerPlaceholder: View {
    let prompt: ComposerPrompt
    let isListening: Bool

    var body: some View {
        if isListening {
            Text("Listening\u{2026}")
        } else {
            ViewThatFits(in: .horizontal) {
                Text(prompt.text + ", or @mention an agent").fixedSize(horizontal: true, vertical: false)
                Text(prompt.text).fixedSize(horizontal: true, vertical: false)
                Text(prompt.short).fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}
