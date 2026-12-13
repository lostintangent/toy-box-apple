import Foundation

public struct Channel: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var purpose: String?
    public var directory: String?
    /// Nil when the lead has never set one, since an avatar can be replaced but never removed.
    public var avatar: ChannelAvatar?
    public var model: ModelConfiguration
    public var tasks: [ChannelTask]
    public var preview: ChannelPreview?
    public var latestSequence: Int
    public var seenThrough: Int
    public var completedSequence: Int?
    /// The newest open request, or nil, for the badge and the Live Activity. Status reads the inbox.
    public var requestSequence: Int?
    /// The channel's open requests and newest unread messages for the user, oldest first and without
    /// reactions. Only the channel list carries it, so a channel's own snapshot leaves it empty, and its
    /// store takes the open requests from the list's row.
    public var inbox: [ChannelMessage]
    /// Nil for a channel in neither group. The server keeps it on the catalog's entry only, so a
    /// channel's own snapshot leaves it out.
    public var group: Group?
    public var updatedAt: String
    /// Orders the catalog's rows for this channel. A channel's own snapshot leaves it out, since its
    /// state carries the revision.
    public var revision = 0

    public init(id: String, name: String, purpose: String? = nil, directory: String? = nil,
                avatar: ChannelAvatar? = nil, model: ModelConfiguration, tasks: [ChannelTask] = [], preview: ChannelPreview? = nil,
                latestSequence: Int = 0, seenThrough: Int = 0, completedSequence: Int? = nil,
                requestSequence: Int? = nil, inbox: [ChannelMessage] = [], group: Group? = nil, updatedAt: String) {
        self.id = id
        self.name = name
        self.purpose = purpose
        self.directory = directory
        self.avatar = avatar
        self.model = model
        self.tasks = tasks
        self.preview = preview
        self.latestSequence = latestSequence
        self.seenThrough = seenThrough
        self.completedSequence = completedSequence
        self.requestSequence = requestSequence
        self.inbox = inbox
        self.group = group
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, purpose, directory, avatar, model, tasks, preview, latestSequence, seenThrough,
             completedSequence, requestSequence, inbox, group, updatedAt, revision
    }

    /// The channel list leaves out `tasks`, which only a channel's snapshot carries, so they decode as
    /// empty when missing. Only the catalog's snapshot carries `inbox`, and the sequences are always
    /// present, null when there's none.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(String.self, forKey: .id),
                  name: try values.decode(String.self, forKey: .name),
                  purpose: try values.decodeIfPresent(String.self, forKey: .purpose),
                  directory: try values.decodeIfPresent(String.self, forKey: .directory),
                  avatar: try values.decodeIfPresent(ChannelAvatar.self, forKey: .avatar),
                  model: try values.decode(ModelConfiguration.self, forKey: .model),
                  tasks: try values.decodeIfPresent([ChannelTask].self, forKey: .tasks) ?? [],
                  preview: try values.decodeIfPresent(ChannelPreview.self, forKey: .preview),
                  latestSequence: try values.decode(Int.self, forKey: .latestSequence),
                  seenThrough: try values.decode(Int.self, forKey: .seenThrough),
                  completedSequence: try values.decode(Int?.self, forKey: .completedSequence),
                  requestSequence: try values.decode(Int?.self, forKey: .requestSequence),
                  inbox: try values.decodeIfPresent([ChannelMessage].self, forKey: .inbox) ?? [],
                  group: try values.decodeIfPresent(Group.self, forKey: .group),
                  updatedAt: try values.decode(String.self, forKey: .updatedAt))
        revision = try values.decodeIfPresent(Int.self, forKey: .revision) ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encodeIfPresent(purpose, forKey: .purpose)
        try values.encodeIfPresent(directory, forKey: .directory)
        try values.encodeIfPresent(avatar, forKey: .avatar)
        try values.encode(model, forKey: .model)
        try values.encode(tasks, forKey: .tasks)
        try values.encodeIfPresent(preview, forKey: .preview)
        try values.encode(latestSequence, forKey: .latestSequence)
        try values.encode(seenThrough, forKey: .seenThrough)
        try values.encode(completedSequence, forKey: .completedSequence)
        try values.encode(requestSequence, forKey: .requestSequence)
        try values.encode(inbox, forKey: .inbox)
        try values.encodeIfPresent(group, forKey: .group)
        try values.encode(updatedAt, forKey: .updatedAt)
        try values.encode(revision, forKey: .revision)
    }

    /// The open requests in the inbox, oldest first.
    public var requests: [ChannelMessage] { inbox.filter { $0.request == true } }

    public static func nameError(_ name: String) -> String? {
        name.utf16.count > 100 ? "Channel names are limited to 100 characters." : nil
    }

    public static func purposeError(_ purpose: String) -> String? {
        purpose.utf16.count > 12_000 ? "Purpose is limited to 12,000 characters." : nil
    }

    public static func folderName(of directory: String) -> String {
        let name = (directory as NSString).lastPathComponent
        return name.isEmpty ? directory : name
    }
}

extension Channel {
    /// Where a channel is filed within its server. An archived channel keeps running and showing its
    /// request, but like the server's push, it stops notifying and counting toward Needs You, the
    /// badges and Next Channel Needing Attention.
    public enum Group: String, Codable, Sendable {
        case pinned, archived
    }

    public enum Attention: String, Codable, Sendable {
        case waiting, finished, unread

        /// What the sidebar row's help and VoiceOver say for it.
        public var accessibilityLabel: String {
            switch self {
            case .waiting: "Waiting for your response"
            case .finished: "All tasks completed"
            case .unread: "Unread messages"
            }
        }
    }

    /// The inbox decides, as the server does: a request in it waits on you, and any other message is
    /// unread. Agents talking among themselves leave it empty, so they don't make a channel unread.
    public var attention: Attention? {
        if !requests.isEmpty { return .waiting }
        if (completedSequence ?? 0) > seenThrough { return .finished }
        return inbox.isEmpty ? nil : .unread
    }

    public func sidebarAttention(isOpen: Bool) -> Attention? {
        let attention = attention
        return attention == .waiting || !isOpen ? attention : nil
    }

    /// What the badges and Next Channel Needing Attention count: the row's attention, except an
    /// archived channel's, since archiving takes it out of your way, like the server's push badge.
    /// Its row still shows it.
    public func countedAttention(isOpen: Bool = false) -> Attention? {
        group == .archived ? nil : sidebarAttention(isOpen: isOpen)
    }

    /// Whether its row shows something Mark as Read clears: an unread count, or its finished mark.
    /// Agents talking among themselves leave nothing to clear.
    public var canMarkRead: Bool { unreadCount > 0 || attention == .finished }

    /// Reads the channel through `sequence`. A read only ever moves forward.
    /// Reading a channel clears the messages it read from the inbox, but its requests stay until they're answered.
    public mutating func read(through sequence: Int) {
        seenThrough = max(seenThrough, sequence)
        inbox.removeAll { $0.request != true && $0.sequence <= seenThrough }
    }

    public var unreadAfter: Int? {
        latestSequence > seenThrough ? seenThrough : nil
    }

    public var purposePreview: String? {
        let line = purpose?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces)
        return line?.isEmpty == false ? line : nil
    }

    public func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedStandardContains(query)
            || purpose?.localizedStandardContains(query) == true
            || directory?.localizedStandardContains(query) == true
    }
}

extension Array where Element == Channel {
    /// The matching channels among the three most recent, in that order, then every other match A to Z.
    public func choices(matching query: String, recentIDs: [String]) -> (recent: [Channel], others: [Channel]) {
        let matching = filter { $0.matches(query) }
        let recent = recentIDs.prefix(3).compactMap { id in matching.first { $0.id == id } }
        let recentIDs = Set(recent.map(\.id))
        return (recent, matching.filter { !recentIDs.contains($0.id) }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        })
    }
}
