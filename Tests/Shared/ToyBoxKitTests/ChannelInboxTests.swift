import Testing
@testable import ToyBoxKit

struct ChannelInboxTests {
    let ada = ChannelAgent(id: "ada", name: "Ada")

    private func message(_ sequence: Int, _ text: String, from agent: String = "c", request: Bool? = nil) -> ChannelMessage {
        ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-01T00:00:00Z",
                       sender: .init(type: "agent", agentId: agent), content: .text(text), request: request)
    }

    private func channel(_ inbox: [ChannelMessage], seenThrough: Int = 0) -> Channel {
        Channel(id: "c", name: "C", model: .init(provider: "p", name: "m"), latestSequence: 20,
                seenThrough: seenThrough, inbox: inbox, updatedAt: "2026-10-01T00:00:00Z")
    }

    @Test func anOpenRequestWinsThePreviewOverNewerMessages() {
        let agents = [ChannelAgent(id: "c", name: "Lead"), ada]
        let inbox = [message(3, "Should the grid snap to **8** or 16?\nMore detail", request: true), message(5, "Shipped it")]
        #expect(channel(inbox).inboxPreview(agents: agents) == "Should the grid snap to 8 or 16?")
        #expect(channel([message(5, "\n  Shipped it  \nDetails")]).inboxPreview(agents: agents) == "Shipped it")
        #expect(channel([]).inboxPreview(agents: agents) == nil)
    }

    @Test func aMembersPreviewStartsWithTheirName() {
        let inbox = [message(4, "Can you check the chip contrast?", from: "ada")]
        #expect(channel(inbox).inboxPreview(agents: [ada]) == "Ada: Can you check the chip contrast?")
    }

    @Test func theCountIsUnreadOnly() {
        let request = message(2, "Which one?", request: true)
        #expect(channel([request], seenThrough: 2).unreadCountLabel == nil)
        #expect(channel([request, message(3, "Shipped it")], seenThrough: 2).unreadCountLabel == "1")
    }

    @Test func voiceOverSpeaksTheCountAWaitingRowDoesntDraw() {
        let request = message(2, "Which one?", request: true)
        #expect(channel([request, message(3, "Shipped it")], seenThrough: 2).inboxSpoken == "Needs your reply, 1 unread")
        #expect(channel([request]).inboxSpoken == "Needs your reply, 1 unread")
        #expect(channel([request], seenThrough: 2).inboxSpoken == "Needs your reply")
        #expect(channel([message(3, "Shipped it"), message(4, "More")]).inboxSpoken == "2 unread")
        #expect(channel([]).inboxSpoken == nil)
    }
}
