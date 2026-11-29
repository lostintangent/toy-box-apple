import ToyBoxKit
import Foundation
import Testing
import ToyBoxWidgetViews
@testable import ToyBoxMobileWidget

struct NeedsYouWidgetTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func snapshot(count: Int, offline: Bool = false) -> NeedsYouSnapshot {
        .init(servers: [.init(serverURL: "http://127.0.0.1:3210", updatedAt: now, isOffline: offline,
                              isAvailable: true, waitingCount: count, requests: [])])
    }

    @Test func theTimelineBecomesStaleAtThirtyMinutesWithoutAHostRefresh() {
        let value = snapshot(count: 3)
        let timeline = NeedsYouEntry.timeline(snapshot: value, now: now)
        #expect(timeline.entries.map(\.date) == [
            now, now.addingTimeInterval(NeedsYouSnapshot.freshnessInterval),
        ])
        #expect(timeline.entries.map { $0.snapshot?.status(at: $0.date) } == [.waiting(3), .stale(waitingCount: 3, updatedAt: now)])
        #expect(timeline.policy == .after(now.addingTimeInterval(15 * 60)))
    }

    @Test func cachedEmptyContentDoesNotClaimAllClearAfterADisconnect() {
        let value = snapshot(count: 0, offline: true)
        let timeline = NeedsYouEntry.timeline(snapshot: value, now: now)
        #expect(timeline.entries.count == 1)
        #expect(timeline.entries[0].snapshot?.status(at: now) == .stale(waitingCount: 0, updatedAt: now))
    }
}
