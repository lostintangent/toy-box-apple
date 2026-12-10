import Testing
@testable import ToyBoxKit

struct ChannelNotificationTests {
    private let agents = [ChannelAgent(id: "lead", name: "Lead"), ChannelAgent(id: "ada", name: "Ada Lovelace")]

    private func requestBody(_ text: String, attachments: [ChannelAttachment]? = nil) -> String {
        let message = ChannelMessage(id: "m12", sequence: 12, timestamp: "2026-10-22T08:00:00Z",
                                     sender: .init(type: "agent", agentId: "ada"), content: .text(text),
                                     request: true, attachments: attachments)
        return ChannelNotification.Content(request: ChannelRequestMessage(message: message, agents: agents)).body
    }

    private func channel(_ id: String, request: Int? = nil, seen: Int = 10) -> Channel {
        Channel(id: id, name: id, model: .init(provider: "test", name: "test"), latestSequence: 20,
                seenThrough: seen, requestSequence: request, updatedAt: "2026-10-22T08:00:00Z")
    }

    @Test func attachmentOnlyRequestsSayWhatWasSent() {
        let image = ChannelAttachment(name: "door.png", mimeType: "image/png")
        let file = ChannelAttachment(name: "notes.pdf", mimeType: "application/pdf")
        #expect(requestBody("@lead", attachments: [image]) == "Sent an image")
        #expect(requestBody("", attachments: [image, image, image]) == "Sent 3 images")
        #expect(requestBody("", attachments: [file]) == "Sent a file")
        #expect(requestBody("", attachments: [image, file]) == "Sent 2 files")
        #expect(requestBody("  ") == ChannelNotification.Content.waitingBody)
    }

    @Test func longRequestsCutAtAWordBoundary() {
        let text = String(repeating: "entrance ", count: 60)
        let limit = ChannelNotification.Content.bodyLimit
        let body = text.clipped(to: limit)
        #expect(body.count <= limit)
        #expect(body.hasSuffix("entrance\u{2026}"))
        #expect("Short and sweet.".clipped(to: limit) == "Short and sweet.")
        #expect(String(repeating: "a", count: 500).clipped(to: limit).count == limit)
    }

    @Test func repliesAreAddressedLikeTheInAppReply() {
        #expect(ChannelNotification.Reply("  Ship it  ", to: "ada-lovelace")?.content == "@ada-lovelace Ship it")
        #expect(ChannelNotification.Reply("@lead Ship it", to: "ada-lovelace")?.content == "@lead Ship it")
        #expect(ChannelNotification.Reply("Ship it", to: nil)?.content == "Ship it")
        #expect(ChannelNotification.Reply(" \n ", to: "ada-lovelace") == nil)
    }

    @Test func notificationsWithdrawOnceTheyStopBeingTrue() {
        func delivered(_ channel: String, _ kind: String, _ sequence: Int, server: String = "s") -> ChannelNotification.Delivered {
            .init(identifier: "\(server):\(channel):\(kind):\(sequence)", scope: server, channelID: channel,
                  kind: ChannelPushPayload.Kind(rawValue: kind), sequence: sequence)
        }
        let items = [delivered("answered", "request", 11), delivered("waiting", "request", 12),
                     delivered("seen", "completion", 9), delivered("unseen", "completion", 15),
                     delivered("active", "completion", 15), delivered("active", "replyFailed", 0),
                     delivered("waiting", "replyFailed", 0), delivered("deleted", "request", 4),
                     delivered("answered", "request", 11, server: "other")]
        let channels = [channel("answered"), channel("waiting", request: 12), channel("seen"),
                        channel("unseen"), channel("active")]
        #expect(Set(ChannelNotification.Delivered.stale(items, channels: channels, scope: "s", activeChannelID: "active"))
            == ["s:answered:request:11", "s:seen:completion:9", "s:active:completion:15",
                "s:active:replyFailed:0", "s:deleted:request:4"])
    }

    @Test func notificationBaselineAndMilestonesAreDeduplicated() {
        var policy = ChannelNotification.Policy()
        var channel = self.channel("test")
        channel.requestSequence = 10
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true).isEmpty)
        channel.requestSequence = 11
        channel.latestSequence = 11
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true)
            == [.init(channel: channel, sequence: 11, kind: .request)])
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true).isEmpty)
        channel.latestSequence = 12
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true).isEmpty)
    }

    @Test(arguments: ["active", "archived", "disabled", "requests-off"])
    func suppressedNotificationsDoNotBackfillWhenEnabled(_ reason: String) {
        var policy = ChannelNotification.Policy()
        var channel = self.channel("test")
        _ = policy.milestones(channels: [channel], activeChannelID: nil, enabled: true)
        channel.requestSequence = 10
        channel.group = reason == "archived" ? .archived : nil
        #expect(policy.milestones(channels: [channel],
                              activeChannelID: reason == "active" ? channel.id : nil,
                              enabled: reason != "disabled", requests: reason != "requests-off").isEmpty)
        channel.group = nil
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true).isEmpty)
        channel.requestSequence = 11
        channel.latestSequence = 11
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true).count == 1)
    }

    @Test func completionNotificationsRequireANewUnseenMilestone() {
        var policy = ChannelNotification.Policy()
        var channel = self.channel("test")
        _ = policy.milestones(channels: [channel], activeChannelID: nil, enabled: true, completions: true)
        channel.seenThrough = 10
        channel.completedSequence = 10
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true, completions: true).isEmpty)
        channel.completedSequence = 11
        channel.latestSequence = 11
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true, completions: true)
            == [.init(channel: channel, sequence: 11, kind: .completion)])
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true, completions: true).isEmpty)
        channel.completedSequence = 12
        channel.latestSequence = 12
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true, completions: false).isEmpty)
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true, completions: true).isEmpty)
        policy = ChannelNotification.Policy()
        #expect(policy.milestones(channels: [channel], activeChannelID: nil, enabled: true, completions: true).isEmpty)
    }
}
