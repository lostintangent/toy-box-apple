import Foundation
import Observation
import Thrush
import ToyBoxClient
import ToyBoxKit

/// This device's shell on each server, kept while the app runs. Closing the terminal or picking
/// another server only leaves a shell, and its server keeps it for a while, so coming back
/// resumes it. Typing `exit` ends a shell and closes its viewer, and the next open starts another.
/// Viewers observe it, so the Mac's window, which keeps its view while closed, reopens on the new one.
@MainActor @Observable
public final class TerminalShells {
    @ObservationIgnored private let defaults: UserDefaults
    private var shells: [String: TerminalSession] = [:]

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The shell on this server, under the client ID this device saved for it.
    public func shell(on api: ChannelAPI) -> TerminalSession {
        let server = ChannelTarget.normalizedServer(api.baseURL)
        if let shell = shells[server] { return shell }
        // Every socket asks for the same client ID, which is what lets a reconnect resume the shell.
        let clientID = Self.clientID(on: api, in: defaults)
        let shell = TerminalSession { size in
            api.terminalSocket(clientID: clientID, columns: size.columns, rows: size.rows)
        }
        shells[server] = shell
        return shell
    }

    /// Ends this server's shell and saves a new client ID, so its viewer opens a fresh shell at once
    /// rather than waiting for the old one to end.
    public func reset(on api: ChannelAPI) async {
        let old = shells.removeValue(forKey: ChannelTarget.normalizedServer(api.baseURL))
        _ = Self.clientID(on: api, in: defaults, fresh: true)
        try? await old?.close()
    }

    /// Lets go of a shell as its viewer closes. One that has closed is forgotten, so opening the
    /// terminal again starts a new shell under the same client ID. An open one stays to come back to.
    public func leave(_ shell: TerminalSession) {
        guard shell.state == .closed else { return }
        shells = shells.filter { $0.value !== shell }
    }

    /// Lets go of a server's shell as the server leaves the list, so the server ends it in time.
    public func forget(_ server: String) {
        shells[ChannelTarget.normalizedServer(server) ?? server] = nil
    }

    /// The ID that names this device's shell on a server, made and saved the first time, so
    /// opening the terminal again resumes the same shell while the server keeps it.
    static func clientID(on api: ChannelAPI, in defaults: UserDefaults, fresh: Bool = false) -> String {
        let key = "terminalClientID \(api.baseURL.absoluteString)"
        if !fresh, let id = defaults.string(forKey: key) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }
}
