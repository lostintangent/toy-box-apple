import Foundation
import Testing
import ToyBoxClient
import ToyBoxKit

struct TranscriptListRowTests {
    @Test func eachRowOwnsTheGapBelowItAndDividersAreRowsOfTheirOwn() {
        let lead = ChannelAgent(id: "lead", name: "Lead")
        let messages = [(1, ChannelMessageSender.user), (2, .agent("lead")), (3, .agent("lead"))].map { sequence, sender in
            ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-25T12:00:00Z",
                           sender: sender, content: .text("Message \(sequence)"))
        }
        let items = TranscriptItem.items(TranscriptRowBuilder().rows(messages, lead: lead, members: [], unreadAfter: 2,
                                                                     calendar: Calendar(identifier: .gregorian)))
        let sending = UUID()
        let rows = TranscriptListRow.rows(items, sending: [(sending, nil)], showsOlderHistory: true)

        #expect(rows.map(\.id) == ["list-paging", "divider-m1", "m1", "m2", "divider-m3", "m3", "attempt-\(sending)"])
        #expect(rows.map(\.gapBelow) == [0, TranscriptSpacing.divider, TranscriptSpacing.run, TranscriptSpacing.divider,
                                         TranscriptSpacing.divider, TranscriptSpacing.run, 0])
        #expect(rows.map(\.holdsPlace) == [false, false, true, true, false, true, true])
        #expect(rows[3].estimatedHeight == 120 + TranscriptSpacing.divider)

        #expect(TranscriptListRow.rows([], sending: [], showsOlderHistory: false).map(\.id) == [TranscriptListRow.emptyID])
        #expect(TranscriptListRow.rows([], sending: [], showsOlderHistory: true).map(\.id) == [TranscriptListRow.olderHistoryID],
                "A filtered view with older pages pages instead of showing empty")
    }
}
