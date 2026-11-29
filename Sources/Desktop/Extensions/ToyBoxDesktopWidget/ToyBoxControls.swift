import AppIntents
import ToyBoxKit
import SwiftUI
import ToyBoxControlIntents
import WidgetKit

struct QuickSendControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: NeedsYouSnapshot.quickSendControlKind) {
            ControlWidgetButton(action: OpenToyBoxControlIntent(target: .quickSend)) {
                Label("Quick Send", systemImage: "square.and.pencil")
                    .controlWidgetActionHint("Open Quick Send")
            }
        }
        .displayName("Quick Send")
        .description("Open Quick Send to write a message to your team.")
    }
}

struct NeedsYouControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: NeedsYouSnapshot.controlKind, provider: NeedsYouControlProvider()) { value in
            ControlWidgetButton(action: OpenToyBoxControlIntent(target: .needsYou)) {
                Label("Needs You", systemImage: "questionmark.bubble")
                    .controlWidgetStatus(Text(value.controlStatus))
                    .controlWidgetActionHint("Open inbox")
                    .accessibilityLabel("Needs You, \(value.controlStatus)")
            }
        }
        .displayName("Needs You")
        .description("See how many teams are waiting for you and open your inbox.")
    }
}

struct NeedsYouControlProvider: ControlValueProvider {
    var read: @Sendable () -> NeedsYouSnapshot? = { WidgetSnapshotReader.load() }
    var now: @Sendable () -> Date = { .now }

    var previewValue: NeedsYouSnapshot.Status { .waiting(2) }

    func currentValue() async throws -> NeedsYouSnapshot.Status {
        read()?.status(at: now()) ?? .notConnected
    }
}

extension NeedsYouSnapshot.Status {
    /// The control's words for it.
    var controlStatus: String {
        switch self {
        case .notConnected: "Open Toy Box to connect"
        case .empty: "Nothing needs you"
        case .waiting(let count): "\(count) waiting"
        case .stale(let count, _): count > 0 ? "\(count) waiting · May be out of date" : "May be out of date"
        }
    }
}
