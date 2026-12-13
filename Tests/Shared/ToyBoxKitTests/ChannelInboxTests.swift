import Testing
@testable import ToyBoxKit

struct ChannelInboxTests {
    private func message(_ sequence: Int, _ text: String, request: Bool? = nil) -> ChannelMessage {
        ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-01T00:00:00Z",
                       sender: .init(type: "agent", agentId: "c"), content: .text(text), request: request)
    }

    private func channel(_ inbox: [ChannelMessage], seenThrough: Int = 0) -> Channel {
        Channel(id: "c", name: "C", model: .init(provider: "p", name: "m"), latestSequence: 20,
                seenThrough: seenThrough, inbox: inbox, updatedAt: "2026-10-01T00:00:00Z")
    }

    @Test func voiceOverSpeaksTheCountNoRowDraws() {
        let request = message(2, "Which one?", request: true)
        #expect(channel([request, message(3, "Shipped it")], seenThrough: 2).inboxSpoken == "Needs your reply, 1 unread")
        #expect(channel([request]).inboxSpoken == "Needs your reply, 1 unread")
        #expect(channel([request], seenThrough: 2).inboxSpoken == "Needs your reply")
        #expect(channel([message(3, "Shipped it"), message(4, "More")]).inboxSpoken == "2 unread")
        #expect(channel([]).inboxSpoken == nil)
    }
}
