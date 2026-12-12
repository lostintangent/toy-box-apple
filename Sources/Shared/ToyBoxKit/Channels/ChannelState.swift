import Foundation

public struct ChannelState: Codable, Equatable, Sendable {
    public var revision: Int
    public var channel: Channel
    public var lead: ChannelAgent
    public var members: [ChannelAgent]
    public var messages: [ChannelMessage]
    /// The lead's requests since the user's latest message, oldest first, including ones outside the
    /// message window. The user's next message answers them all.
    public var requests: [ChannelMessage]
    public var artifacts: [ChannelArtifact]
    public var routines: [ChannelRoutine]
    /// The sequences of the messages the user bookmarked, oldest first and private to them.
    public var bookmarks: [Int]

    public var agents: [ChannelAgent] { [lead] + members }

    public init(revision: Int, channel: Channel, lead: ChannelAgent,
                members: [ChannelAgent] = [], messages: [ChannelMessage] = [],
                requests: [ChannelMessage] = [], artifacts: [ChannelArtifact] = [],
                routines: [ChannelRoutine] = [], bookmarks: [Int] = []) {
        self.revision = revision
        self.channel = channel
        self.lead = lead
        self.members = members
        self.messages = messages
        self.requests = requests
        self.artifacts = artifacts
        self.routines = routines
        self.bookmarks = bookmarks
    }

    /// Bookmarks or unbookmarks a message as the server does, keeping the list in order without
    /// repeats.
    public mutating func setBookmarked(_ bookmarked: Bool, sequence: Int) {
        guard bookmarks.contains(sequence) != bookmarked else { return }
        bookmarks = bookmarked ? (bookmarks + [sequence]).sorted() : bookmarks.filter { $0 != sequence }
    }
}
