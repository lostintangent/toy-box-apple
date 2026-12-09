import ToyBoxClient
import SwiftUI
import ToyBoxUI

/// The bottom of the sidebar: a status dot and how many servers there are, which opens Settings on
/// the Servers tab, and trailing Open Screen and Open Terminal. It has no background of its own, so
/// rows scroll beneath it under the system scroll edge effect. It never spins, since each server's
/// header shows its own load, and never shows an error message, since the dot marks a problem and
/// its help reads it. With no servers there's no footer.
struct SidebarConnectionFooter: View {
    let summary: ChannelCatalogStore.Connection.Summary
    let openSettings: () -> Void
    /// File > Open Screen…, or nil without a server.
    let openScreen: (() -> Void)?
    /// File > Open Terminal, or nil without a server.
    let openTerminal: (() -> Void)?
    @Environment(\.channelTextScale) private var scale

    /// The dot's leading edge, 4 points before the channel icons.
    private static let leading: CGFloat = 20
    /// The status line's capsule reaches this far past the dot on each side.
    private static let capsuleOutset: CGFloat = 6

    var body: some View {
        HStack {
            Button(action: openSettings) {
                HStack(spacing: 6) {
                    SidebarStatusDot(connection: summary.connection, spinning: false)
                    // Secondary from the button's style, and primary while it's lit.
                    Text(summary.title)
                        .font(.system(size: 11 * scale))
                        .lineLimit(1)
                }
                .padding(.horizontal, Self.capsuleOutset)
                .frame(height: 22 * scale)
                .contentShape(Capsule())
            }
            .buttonStyle(HoverFillButtonStyle(shape: Capsule()))
            .help(summary.help)
            .accessibilityLabel("Servers")
            .accessibilityValue(summary.accessibilityValue)
            .accessibilityHint(summary.accessibilityHint)
            Spacer(minLength: 0)
            // One glass capsule, like a toolbar group, since both look into the server's Mac. It's
            // drawn once around plain buttons that each light their own half, because a union of
            // glass buttons lit Terminal under a pointer over Screen.
            HStack(spacing: 0) {
                serverButton("Open Screen", systemImage: "display", help: "Open Screen (Command-O)",
                             action: openScreen)
                serverButton("Open Terminal", systemImage: "apple.terminal", help: "Open Terminal (Command-T)",
                             action: openTerminal)
            }
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.horizontal, Self.leading - Self.capsuleOutset)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func serverButton(_ title: String, systemImage: String, help: String,
                              action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .symbolRenderingMode(.monochrome)
                // A large glass button's size, which the pair kept before it shared one capsule.
                .frame(width: 46, height: 27)
        }
        .buttonStyle(HoverFillButtonStyle(shape: Capsule()))
        .help(help)
        .disabled(action == nil)
    }
}

extension ChannelCatalogStore.Connection.Summary {
    /// The least healthy server, its readable failure on its own line while it has one, then where
    /// to change servers.
    var help: String {
        [status, failure, "Change servers in Settings."].compactMap { $0 }.joined(separator: "\n")
    }

    /// Like "1 server, connected".
    var accessibilityValue: String { "\(title), \(connection.accessibilityValue)" }

    /// The help's status and failure, which name the server.
    var accessibilityHint: String { [status, failure].compactMap { $0 }.joined(separator: "\n") }
}

/// Shows the spinner only once an attempt has lasted the delay, and crossfades back to the dot when
/// it resolves. A delay that ends just as its attempt does resumes after the next attempt has
/// written, so a canceled one never writes.
struct SpinnerDelay: ViewModifier {
    let busy: Bool
    var delay: Duration = .milliseconds(300)
    @Binding var spinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.task(id: busy) {
            if busy { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { spinning = busy }
        }
    }
}

/// The 7-point status dot, or a spinner in its slot. The 10-point mini spinner centers on the dot
/// and overhangs it unclipped, so what follows never moves.
struct SidebarStatusDot: View {
    let connection: ChannelCatalogStore.Connection
    let spinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        mark
            .frame(width: 7, height: 7)
            .opacity(spinning ? 0 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: connection)
            .overlay {
                if spinning {
                    ProgressView().controlSize(.mini).fixedSize().transition(.opacity)
                }
            }
    }

    /// A problem never depends on color alone.
    @ViewBuilder private var mark: some View {
        if differentiateWithoutColor && connection.isFailing {
            Image(systemName: "exclamationmark.circle.fill").resizable().scaledToFit().foregroundStyle(connection.dot)
        } else {
            Circle().fill(connection.dot)
        }
    }
}

extension ChannelCatalogStore.Connection {
    /// A server's header help, which names its address, with the readable failure on its own line
    /// while there is one.
    func help(_ serverURL: String, failure: String?) -> String {
        ["\(verb) \(serverURL)", failure, "Change the server in Settings."].compactMap { $0 }.joined(separator: "\n")
    }
}
