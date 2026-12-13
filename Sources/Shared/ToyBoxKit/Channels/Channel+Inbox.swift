import Foundation

extension Channel {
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

    /// What VoiceOver says of the inbox, like "Needs your reply, 3 unread", so a row still speaks
    /// the count it doesn't draw. Nil with nothing waiting or unread.
    public var inboxSpoken: String? {
        let parts = [requests.isEmpty ? nil : "Needs your reply", unreadCount == 0 ? nil : "\(unreadCount) unread"]
        let spoken = parts.compactMap(\.self).joined(separator: ", ")
        return spoken.isEmpty ? nil : spoken
    }
}
