import Foundation
import Observation
import Thrush
import ToyBoxClient
import ToyBoxKit

/// This device's shell on each server, kept while the app runs. Closing the terminal or picking
/// another server only leaves a shell, and its server keeps it for a while, so coming back
/// resumes it. Typing `exit` ends a shell and closes its viewer, and the next open starts another.
/// Reset ends it too, but swaps in a fresh one under the same viewer.
/// Viewers observe it, so the Mac's window, which keeps its view while closed, reopens on the new one.
@MainActor @Observable
public final class TerminalShells {
    @ObservationIgnored private let defaults: UserDefaults
    private var shells: [String: TerminalSession] = [:]
    /// Servers whose shell is resetting, whose viewers stay open while it ends.
    private var resetting: Set<String> = []

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The shell on this server, under the client ID this device saved for it.
    public func shell(on api: ChannelAPI) -> TerminalSession {
        let server = ChannelTarget.normalizedServer(api.baseURL)
        if let shell = shells[server] { return shell }
        let shell = Self.session(on: api, clientID: Self.clientID(on: api, in: defaults))
        shells[server] = shell
        return shell
    }

    /// Whether a shell ended on its own, like typing `exit`, which closes its viewer.
    public func hasEnded(_ shell: TerminalSession) -> Bool {
        shell.hasEnded && !resetting.contains { shells[$0] === shell }
    }

    public func canReset(on api: ChannelAPI) -> Bool {
        !resetting.contains(ChannelTarget.normalizedServer(api.baseURL))
    }

    /// Ends this server's shell, then gives its viewer a fresh one under the same client ID, once
    /// the old one is closed, so the server starts it empty rather than resuming the old shell.
    public func reset(on api: ChannelAPI) async {
        let server = ChannelTarget.normalizedServer(api.baseURL)
        guard let shell = shells[server], resetting.insert(server).inserted else { return }
        defer { resetting.remove(server) }
        // A socket that's down ends only the session, so the fresh one resumes the server's shell.
        try? await shell.close()
        guard shells[server] === shell else { return }
        shells[server] = Self.session(on: api, clientID: Self.clientID(on: api, in: defaults))
    }

    /// Lets go of a shell as its viewer closes. One that has ended is forgotten, so opening the
    /// terminal again starts a new shell under the same client ID. A live one stays to come back to.
    public func leave(_ shell: TerminalSession) {
        guard shell.hasEnded else { return }
        shells = shells.filter { $0.value !== shell }
    }

    /// Lets go of a server's shell as the server leaves the list, so the server ends it in time.
    public func forget(_ server: String) {
        shells[ChannelTarget.normalizedServer(server) ?? server] = nil
    }

    /// Every socket asks for the same client ID, which is what lets a reconnect resume the shell.
    private static func session(on api: ChannelAPI, clientID: String) -> TerminalSession {
        TerminalSession { size in
            api.terminalSocket(clientID: clientID, columns: size.columns, rows: size.rows)
        }
    }

    /// The ID that names this device's shell on a server, made and saved the first time, so
    /// opening the terminal again resumes the same shell while the server keeps it.
    static func clientID(on api: ChannelAPI, in defaults: UserDefaults) -> String {
        let key = "terminalClientID \(api.baseURL.absoluteString)"
        if let id = defaults.string(forKey: key) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }
}
