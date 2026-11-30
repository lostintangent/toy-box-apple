import Foundation
import Observation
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
        #expect(first.hasEnded)
        shells.leave(first)
        let fresh = shells.shell(on: api)
        #expect(fresh !== first && !fresh.hasEnded)
    }

    @Test func resetSwapsInAFreshShellWithoutClosingTheViewer() async throws {
        let suite = "tbm-terminal-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = try ChannelAPI(baseURL: #require(URL(string: "http://127.0.0.1:9")))
        let shells = TerminalShells(defaults: defaults)
        let first = shells.shell(on: api)
        // What a viewer reads after each change: whether its shell ended, which closes it.
        let viewer = Reads { shells.hasEnded(shells.shell(on: api)) }

        await shells.reset(on: api)
        await Task.yield()
        let fresh = shells.shell(on: api)
        #expect(first.hasEnded)
        #expect(fresh !== first && !fresh.hasEnded)
        #expect(shells.canReset(on: api))
        #expect(viewer.values.count > 1 && !viewer.values.contains(true))

        // Typing `exit` still closes it.
        try? await fresh.close()
        #expect(shells.hasEnded(fresh))
    }
}

/// Every value a view would read, after each change it depends on.
@MainActor private final class Reads {
    private(set) var values: [Bool] = []
    private let read: @MainActor () -> Bool

    init(_ read: @escaping @MainActor () -> Bool) {
        self.read = read
        track()
    }

    private func track() {
        withObservationTracking { values.append(read()) } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
    }
}
