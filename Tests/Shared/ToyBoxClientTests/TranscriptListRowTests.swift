import Foundation
import Testing
import ToyBoxClient
import ToyBoxKit
import TranscriptKit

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

        #expect(rows.map(\.id) == ["list-paging", "divider-m1", "m1", "m2", "divider-m3", "m3", sending.uuidString])
        #expect(rows.map(\.gapBelow) == [0, TranscriptSpacing.divider, TranscriptSpacing.run, TranscriptSpacing.divider,
                                         TranscriptSpacing.divider, TranscriptSpacing.run, 0])
        #expect(rows.map(\.holdsPlace) == [false, false, true, true, false, true, true])
        #expect(rows[3].estimatedHeight == 120 + TranscriptSpacing.divider)

        #expect(TranscriptListRow.rows([], sending: [], showsOlderHistory: false).map(\.id) == [TranscriptListRow.emptyID])
        #expect(TranscriptListRow.rows([], sending: [], showsOlderHistory: true).map(\.id) == [TranscriptListRow.olderHistoryID],
                "A filtered view with older pages pages instead of showing empty")
    }

    @Test func aSentMessageKeepsItsRowAndHeightThroughItsEcho() {
        let lead = ChannelAgent(id: "lead", name: "Lead")
        let id = UUID()
        let history = (1...20).map { sequence in
            ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-25T12:00:00Z",
                           sender: sequence.isMultiple(of: 2) ? .user : .agent("lead"), content: .text("Message \(sequence)"))
        }
        let echo = ChannelMessage(id: id.uuidString, sequence: 21, timestamp: "2026-10-25T12:00:00Z",
                                  sender: .user, content: .text("Sent"))
        func rows(_ messages: [ChannelMessage], sending: [(id: UUID, divider: TranscriptDivider?)]) -> [TranscriptListRow] {
            let items = TranscriptItem.items(TranscriptRowBuilder().rows(messages, lead: lead, members: [],
                                                                         calendar: Calendar(identifier: .gregorian)))
            return TranscriptListRow.rows(items, sending: sending, showsOlderHistory: false)
        }
        var transcript = Transcript<String>()
        transcript.visibleSize = CGSize(width: 390, height: 800)
        for list in [rows(history, sending: []), rows(history, sending: [(id, nil)])] {
            transcript.apply(list.map(\.transcriptItem))
            for row in list { transcript.updateHeight(60 + row.gapBelow, forItem: row.id) }
            transcript.open(at: nil)
            _ = transcript.resolveIntent()
        }
        let offset = transcript.contentOffset.y

        // The echo can arrive while the outbox still lists the message, and once it's gone.
        for sending in [[(id: id, divider: TranscriptDivider?.none)], []] {
            let confirmed = rows(history + [echo], sending: sending)
            #expect(confirmed.filter { $0.id == id.uuidString }.count == 1)
            transcript.apply(confirmed.map(\.transcriptItem))
            #expect(transcript.items.last?.isMeasured == true, "The row keeps its measured height, not a new estimate")
            #expect(transcript.contentOffset.y == offset, "The reader doesn't move before the row measures")
        }
    }
}
