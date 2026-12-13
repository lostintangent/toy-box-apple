import Foundation

extension Channel {
    /// What a row says under the channel's name, as one line: the newest open request while one is
    /// open, since that's what waits on you, otherwise the newest message for you. A member's starts
    /// with their name, since the lead is the channel's usual voice. Nil with an empty inbox, where the
    /// row keeps its folder or purpose.
    public func inboxPreview(agents: [ChannelAgent]) -> String? {
        guard let message = requests.last ?? inbox.last else { return nil }
        let body = ChannelNotification.Content(request: .init(message: message, agents: agents)).body
        let line = body.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? body
        // The lead's ID is its channel's.
        guard let sender = message.sender.agentId, sender != id else { return line }
        return "\(ChannelAgent(id: sender, in: agents).name): \(line)"
    }

    /// Whether a choice on the request at `sequence` sends at once, asked as it's drawn and again as
    /// it's tapped: only while it's the one open request. A reply answers every open request, so with
    /// several, or once this one is gone, the choice joins the reply instead.
    public func choiceSends(answering sequence: Int) -> Bool {
        SuggestedReplies.choiceSends(openRequests: requests.count) && requests.contains { $0.sequence == sequence }
    }

    /// The inbox's unread messages. An open request you've read stays in the inbox without counting.
    public var unreadCount: Int {
        inbox.count { $0.sequence > seenThrough }
    }

    /// The unread count as a row shows it, or nil at zero.
    public var unreadCountLabel: String? {
        unreadCount == 0 ? nil : "\(unreadCount)"
    }

    /// The count as help and VoiceOver say it, or nil at zero.
    public var unreadCountSpoken: String? {
        switch unreadCount {
        case 0: nil
        case 1: "1 unread message"
        case let count: "\(count) unread messages"
        }
    }

    /// What VoiceOver says of the inbox, like "Needs your reply, 3 unread", so a waiting row still
    /// speaks the count it doesn't draw. Nil with nothing waiting or unread.
    public var inboxSpoken: String? {
        let parts = [requests.isEmpty ? nil : "Needs your reply", unreadCount == 0 ? nil : "\(unreadCount) unread"]
        let spoken = parts.compactMap(\.self).joined(separator: ", ")
        return spoken.isEmpty ? nil : spoken
    }
}
