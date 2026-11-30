import SwiftUI
import ToyBoxClient

/// The terminal's title menu: Reset Terminal, then the servers, even when there's one.
public struct TerminalTitleMenu: View {
    /// Resets the shell, or nil while it can't.
    private let reset: (() -> Void)?
    private let servers: ChannelServers
    @Binding private var server: String

    public init(reset: (() -> Void)?, servers: ChannelServers, server: Binding<String>) {
        (self.reset, self.servers, _server) = (reset, servers, server)
    }

    public var body: some View {
        Button("Reset Terminal", systemImage: "arrow.clockwise") { reset?() }
            .disabled(reset == nil)
        Divider()
        ServerPicker(servers, selection: $server)
    }
}
