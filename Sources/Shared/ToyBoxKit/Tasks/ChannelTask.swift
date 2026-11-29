import Foundation

public struct DiffStats: Codable, Equatable, Sendable {
    public var added: Int
    public var removed: Int

    public init(added: Int, removed: Int) {
        self.added = added
        self.removed = removed
    }

    /// "1,522 additions, 114 deletions", with exact counts and proper plurals.
    public var spoken: String {
        "\(added.formatted()) \(added == 1 ? "addition" : "additions"), "
            + "\(removed.formatted()) \(removed == 1 ? "deletion" : "deletions")"
    }
}

public struct ChannelTask: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var status: String
    /// Who the task waits on, the user or an agent, in the same shape as a message's sender.
    public var owner: ChannelMessageSender?
    public var artifactId: String?
    public var diff: DiffStats?
    public var children: [ChannelTask]?
    public var startedAt: String?
    public var checkInAt: String?

    public init(id: String, title: String, status: String = "pending", owner: ChannelMessageSender? = nil,
                artifactId: String? = nil, diff: DiffStats? = nil, children: [ChannelTask]? = nil,
                startedAt: String? = nil, checkInAt: String? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.owner = owner
        self.artifactId = artifactId
        self.diff = diff
        self.children = children
        self.startedAt = startedAt
        self.checkInAt = checkInAt
    }
}
