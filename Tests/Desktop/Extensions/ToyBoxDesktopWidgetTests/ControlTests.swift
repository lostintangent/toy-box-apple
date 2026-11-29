import ToyBoxKit
import Foundation
import OSLog
import Testing
import ToyBoxWidgetViews
@testable import ToyBoxControlIntents
@testable import ToyBoxDesktopWidget

@Suite(.serialized) struct ControlTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func snapshot(count: Int, offline: Bool = false, available: Bool = true) -> NeedsYouSnapshot {
        .init(servers: [.init(serverURL: "http://localhost/", updatedAt: now, isOffline: offline,
                              isAvailable: available, waitingCount: count, requests: [])])
    }

    @Test func theStatusNamesTheCountAndNeverClaimsAnEmptyInboxThatMayBeOutOfDate() {
        #expect(NeedsYouSnapshot.Status.waiting(9).controlStatus == "9 waiting")
        #expect(NeedsYouSnapshot.Status.empty.controlStatus == "Nothing needs you")
        #expect(NeedsYouSnapshot.Status.stale(waitingCount: 7, updatedAt: now).controlStatus
                == "7 waiting · May be out of date")
        #expect(NeedsYouSnapshot.Status.stale(waitingCount: 0, updatedAt: now).controlStatus == "May be out of date")
        #expect(NeedsYouSnapshot.Status.notConnected.controlStatus == "Open Toy Box to connect")
    }

    @Test func providerReadsOnlyItsInjectedSnapshotAndClockWhilePreviewIsIllustrative() async throws {
        let cached = snapshot(count: 8)
        let expired = now.addingTimeInterval(NeedsYouSnapshot.freshnessInterval)
        let provider = NeedsYouControlProvider(read: { cached }, now: { expired })
        #expect(provider.previewValue == .waiting(2))
        #expect(try await provider.currentValue() == .stale(waitingCount: 8, updatedAt: now))
        let missing = NeedsYouControlProvider(read: { nil }, now: { expired })
        #expect(try await missing.currentValue() == .notConnected)
    }

    @Test func theSavedSnapshotReadsAsNoneUntilTheAppSavesOneThisVersionReads() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "tbm-control-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: NeedsYouSnapshot.fileName)
        let logger = Logger(subsystem: "dev.toybox.desktop.widget.tests", category: "Snapshot")
        #expect(NeedsYouSnapshotReader.load(from: file, logger: logger) == nil)
        try JSONEncoder().encode(snapshot(count: 3)).write(to: file)
        #expect(NeedsYouSnapshotReader.load(from: file, logger: logger) == snapshot(count: 3))
        try Data(#"{"version":\#(NeedsYouSnapshot.currentVersion + 1)}"#.utf8).write(to: file)
        #expect(NeedsYouSnapshotReader.load(from: file, logger: logger) == nil)
    }

    @Test @MainActor func actionsUseOnlyTheAgreedRoutesWithoutSending() async throws {
        var opened: [URL] = []
        let context = ControlRouter { opened.append($0) }
        for target in [ToyBoxControlDestination.quickSend, .needsYou] {
            var intent = OpenToyBoxControlIntent(target: target)
            intent.context = context
            _ = try await intent.perform()
        }
        #expect(opened.map(\.absoluteString) == [
            "toybox-desktop://quick-send", "toybox-desktop://inbox",
        ])
    }

    @Test @MainActor func routeFailuresAreNotReportedAsSuccess() async {
        let context = ControlRouter { _ in throw CocoaError(.fileReadNoPermission) }
        var intent = OpenToyBoxControlIntent(target: .needsYou)
        intent.context = context
        await #expect(throws: CocoaError.self) {
            try await intent.perform()
        }
    }
}
