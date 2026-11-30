import Foundation
import Testing
import Thrush
import ToyBoxClient
@testable import ToyBoxTerminal

@MainActor
struct TerminalShellsTests {
    @Test func eachServerKeepsOneShellOnThisDevice() throws {
        let suite = "tbm-terminal-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = TerminalShells.clientID(on: try ChannelAPI(serverURL: "studio.example:3100"), in: defaults)
        #expect(!studio.isEmpty)
        #expect(TerminalShells.clientID(on: try ChannelAPI(serverURL: "https://studio.example:3100"), in: defaults)
            == studio)
        #expect(TerminalShells.clientID(on: try ChannelAPI(serverURL: "mini.example"), in: defaults) != studio)
    }

    @Test func reopeningAfterAnExitStartsAFreshShell() async throws {
        let suite = "tbm-terminal-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = try ChannelAPI(baseURL: #require(URL(string: "http://127.0.0.1:9")))
        let shells = TerminalShells(defaults: defaults)
        let first = shells.shell(on: api)

        shells.leave(first)
        #expect(shells.shell(on: api) === first)

        // It never attached, so closing ends it here, as `exit` would.
        try? await first.close()
        #expect(first.state == .closed)
        shells.leave(first)
        let fresh = shells.shell(on: api)
        #expect(fresh !== first && fresh.state != .closed)
    }

    @Test func resetSwapsInAFreshShellUnderANewIDAndEndsTheOld() async throws {
        let suite = "tbm-terminal-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = try ChannelAPI(baseURL: #require(URL(string: "http://127.0.0.1:9")))
        let shells = TerminalShells(defaults: defaults)
        let first = shells.shell(on: api)
        let firstID = TerminalShells.clientID(on: api, in: defaults)

        await shells.reset(on: api)
        let fresh = shells.shell(on: api)
        #expect(fresh !== first && fresh.state != .closed && first.state == .closed)
        #expect(TerminalShells.clientID(on: api, in: defaults) != firstID)
    }
}
