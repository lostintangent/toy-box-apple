import SwiftUI
import Thrush
import ToyBoxClient
import ToyBoxUI

/// A server's shell over the whole app, in Thrush's terminal view. The title is a menu that resets
/// the shell and picks the server, even when there's one. Close and picking another server only
/// leave the shell. Typing `exit` ends it and closes the viewer, like the web.
struct TerminalViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The server whose shell the viewer shows.
    @ViewState private var server: String

    init(server: String) {
        _server = ViewState(initialValue: server)
    }

    private var catalog: ChannelCatalogStore? { model.catalogs.first(at: server) }
    private var serverSelection: Binding<String> {
        Binding { catalog?.api.baseURL.absoluteString ?? server } set: { server = $0 }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let catalog {
                    let shell = model.terminals.shell(on: catalog.api)
                    TerminalView(shell)
                        .onChange(of: model.terminals.hasEnded(shell)) { _, hasEnded in
                            if hasEnded { dismiss() }
                        }
                        .onDisappear { model.terminals.leave(shell) }
                }
            }
            // Names the viewer for VoiceOver, while the title menu draws it.
            .navigationTitle("Terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title)
            .toolbar {
                if let catalog {
                    ToolbarItem(placement: .topBarLeading) { titleMenu(catalog) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                        .accessibilityLabel("Close Terminal")
                }
            }
        }
    }

    private func titleMenu(_ catalog: ChannelCatalogStore) -> some View {
        let canReset = model.terminals.canReset(on: catalog.api)
        return Menu {
            TerminalTitleMenu(reset: canReset ? { Task { await model.terminals.reset(on: catalog.api) } } : nil,
                              servers: model.servers, server: serverSelection)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text("Terminal").font(.headline).foregroundStyle(.primary)
                Text(catalog.name).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("Terminal")
        .accessibilityValue(catalog.name)
        .accessibilityIdentifier("terminal-server-menu")
    }
}
