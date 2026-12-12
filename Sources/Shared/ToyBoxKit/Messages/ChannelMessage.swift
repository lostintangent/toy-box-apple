import Foundation

public struct ChannelMessage: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var sequence: Int
    public var timestamp: String
    public var sender: ChannelMessageSender
    public var content: ChannelMessageContent
    public var request: Bool?
    public var attachments: [ChannelAttachment]?
    public var reactions: [ChannelReaction]?
    /// The lead's suggested answers to a request. Read them through `suggestedReplies`.
    public var replies: [String]?

    /// The longest text the server accepts in one message, counted in UTF-16 units.
    public static let maxLength = 12_000

    public init(id: String, sequence: Int, timestamp: String, sender: ChannelMessageSender,
                content: ChannelMessageContent, request: Bool? = nil,
                attachments: [ChannelAttachment]? = nil, reactions: [ChannelReaction]? = nil,
                replies: [String]? = nil) {
        self.id = id
        self.sequence = sequence
        self.timestamp = timestamp
        self.sender = sender
        self.content = content
        self.request = request
        self.attachments = attachments
        self.reactions = reactions
        self.replies = replies
    }

    /// A request's answers the server accepts: 2 to 4 labels, each non-empty and at most 80 UTF-16
    /// units. Anything else reads as no replies, so a malformed list never hides the request itself.
    public var suggestedReplies: [String] {
        request == true ? SuggestedReplies(replies).labels : []
    }

    public var text: String {
        guard case .text(let text) = content else { return "" }
        return text
    }

    public var system: ChannelSystemContent? {
        guard case .system(let system) = content else { return nil }
        return system
    }

    public var isSystem: Bool { sender.type == "system" }

    public var isAgentMessage: Bool { !isSystem && sender.type == "agent" }

    /// Whether the message is for the user, as Toy Box decides what reaches their inbox: the lead's
    /// request, or the lead's message that doesn't open with a mention, which would hand work to an
    /// agent. Opening with the reserved `@user` addresses the user. Members answer to the lead, so
    /// theirs never are.
    public func isForUser(leadID: String) -> Bool {
        guard !isSystem, sender.type == "agent", sender.agentId == leadID else { return false }
        if request == true { return true }
        let handle = AgentMentions.openingHandle(of: text)
        return handle == nil || handle == "user"
    }
}

extension Array where Element == ChannelMessage {
    public func agentMessageCount(after sequence: Int? = nil) -> Int {
        count { message in
            message.isAgentMessage && (sequence.map { message.sequence > $0 } ?? true)
        }
    }
}
