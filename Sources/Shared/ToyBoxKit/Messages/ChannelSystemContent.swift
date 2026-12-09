import Foundation

public struct ChannelSystemContent: Codable, Equatable, Sendable {
    public var type: String
    public var actor: ChannelMessageSender?
    public var member: ChannelAgent?
    public var name: String?
    public var avatar: ChannelAvatar?
    public var purpose: String?
    public var directory: String?
    public var preview: ChannelPreview?
    public var artifact: ChannelArtifact?
    public var routine: ChannelRoutine?
    public private(set) var unknownFields: [String: JSONValue]?

    public init(type: String, actor: ChannelMessageSender? = nil, member: ChannelAgent? = nil,
                name: String? = nil, avatar: ChannelAvatar? = nil, purpose: String? = nil,
                directory: String? = nil, preview: ChannelPreview? = nil, artifact: ChannelArtifact? = nil,
                routine: ChannelRoutine? = nil) {
        self.type = type
        self.actor = actor
        self.member = member
        self.name = name
        self.avatar = avatar
        self.purpose = purpose
        self.directory = directory
        self.preview = preview
        self.artifact = artifact
        self.routine = routine
    }

    private enum CodingKeys: String, CodingKey {
        case type, actor, member, name, avatar, purpose, directory, preview, artifact, routine
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(type: try values.decode(String.self, forKey: .type))
        switch type {
        case "tasks_completed": break
        case "member_joined":
            member = try values.decode(ChannelAgent.self, forKey: .member)
        case "member_left":
            // A removal from before the server named its remover has none.
            actor = try values.decodeIfPresent(ChannelMessageSender.self, forKey: .actor)
            member = try values.decode(ChannelAgent.self, forKey: .member)
        case "channel_renamed":
            actor = try values.decode(ChannelMessageSender.self, forKey: .actor)
            name = try values.decode(String.self, forKey: .name)
        case "channel_avatar_changed":
            actor = try values.decode(ChannelMessageSender.self, forKey: .actor)
            avatar = try values.decode(ChannelAvatar.self, forKey: .avatar)
        case "channel_purpose_changed":
            actor = try values.decode(ChannelMessageSender.self, forKey: .actor)
            purpose = try values.decode(String?.self, forKey: .purpose)
        case "channel_directory_changed":
            actor = try values.decode(ChannelMessageSender.self, forKey: .actor)
            directory = try values.decode(String?.self, forKey: .directory)
        case "preview_changed":
            actor = try values.decode(ChannelMessageSender.self, forKey: .actor)
            preview = try values.decode(ChannelPreview?.self, forKey: .preview)
        case "artifact_shared", "artifact_removed":
            actor = try values.decode(ChannelMessageSender.self, forKey: .actor)
            artifact = try values.decode(ChannelArtifact.self, forKey: .artifact)
        case "routine_scheduled", "routine_edited", "routine_deleted":
            routine = try values.decode(ChannelRoutine.self, forKey: .routine)
        default:
            unknownFields = try decoder.singleValueContainer().decode([String: JSONValue].self)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        if let unknownFields {
            var values = encoder.singleValueContainer()
            try values.encode(unknownFields)
            return
        }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(type, forKey: .type)
        try values.encodeIfPresent(actor, forKey: .actor)
        try values.encodeIfPresent(member, forKey: .member)
        try values.encodeIfPresent(name, forKey: .name)
        try values.encodeIfPresent(avatar, forKey: .avatar)
        // A change that clears its value carries null, as the server sends it.
        switch type {
        case "channel_purpose_changed": try values.encode(purpose, forKey: .purpose)
        case "channel_directory_changed": try values.encode(directory, forKey: .directory)
        case "preview_changed": try values.encode(preview, forKey: .preview)
        default: break
        }
        try values.encodeIfPresent(artifact, forKey: .artifact)
        try values.encodeIfPresent(routine, forKey: .routine)
    }

    public static let unavailablePreview = "Preview link unavailable"
    public static let screenPreview = "Screen preview"

    public static func value(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= 120 ? line : "\(line.prefix(117))..."
    }

    public func actorName(agents: [ChannelAgent]) -> String {
        actor?.type == "user" ? "You"
            : ChannelAgent(id: actor?.agentId ?? "", in: agents).name
    }

    public static func phrase(for system: ChannelSystemContent?) -> String {
        switch system?.type {
        case "tasks_completed": "All tasks completed"
        case "member_joined", "member_left": "Channel membership changed"
        case "channel_renamed": "Channel renamed"
        case "channel_avatar_changed": "Avatar updated"
        case "channel_purpose_changed": system?.purpose == nil ? "Purpose cleared" : "Purpose updated"
        case "channel_directory_changed": system?.directory == nil ? "Working directory cleared" : "Working directory changed"
        case "preview_changed":
            system?.preview == nil ? "Preview cleared" : "Preview updated"
        case "artifact_shared": "Artifact shared"
        case "artifact_removed": "Artifact removed"
        case "routine_scheduled": "New routine scheduled"
        case "routine_edited": "Routine edited"
        case "routine_deleted": "Routine deleted"
        default: "Channel updated"
        }
    }

    /// The phrase before a changed value, ended by a colon as on the web: "Channel renamed: Launch site".
    public static func label(for system: ChannelSystemContent?) -> String {
        phrase(for: system) + ":"
    }

    /// A run of joins, or of one actor's removals, as one sentence whose names show in primary ink:
    /// "Ada and 1 other joined the channel", or "You removed Ada".
    public struct Membership: Equatable, Sendable {
        public let prefix: String
        public let names: String
        public let suffix: String

        public var sentence: String { prefix + names + suffix }
    }

    public static func membership(_ contents: [ChannelSystemContent], agents: [ChannelAgent]) -> Membership? {
        let names = contents.compactMap { $0.member?.name }
        guard let name = names.first, let first = contents.first else { return nil }
        let identities = names.count == 1 ? name
            : "\(name) and \(names.count - 1) \(names.count == 2 ? "other" : "others")"
        if first.type == "member_joined" { return Membership(prefix: "", names: identities, suffix: " joined the channel") }
        guard first.actor != nil else { return Membership(prefix: "", names: identities, suffix: " left the channel") }
        return Membership(prefix: "\(first.actorName(agents: agents)) removed ", names: identities, suffix: "")
    }

    public func rendered(agents: [ChannelAgent]) -> String {
        let phrase = Self.phrase(for: self)
        let label = Self.label(for: self)
        func event(_ detail: String?) -> String {
            detail.map { label + " " + Self.value($0) } ?? phrase
        }
        switch type {
        case "tasks_completed", "channel_avatar_changed": return phrase
        case "member_joined", "member_left":
            return Self.membership([self], agents: agents)?.sentence ?? phrase
        case "channel_renamed": return event(name)
        case "channel_purpose_changed": return event(purpose)
        case "channel_directory_changed":
            return directory.map { label + " " + $0 } ?? phrase
        case "preview_changed":
            if let preview {
                return preview.kind == "screen" ? label + " " + Self.screenPreview : event(preview.url)
            }
            return phrase
        case "artifact_shared":
            return "\(actorName(agents: agents)) shared \(artifact?.title ?? "")"
        case "artifact_removed":
            return "\(actorName(agents: agents)) removed \(artifact?.title ?? "")"
        case "routine_scheduled", "routine_edited", "routine_deleted":
            return event(routine?.title ?? "Routine")
        default:
            return unknownFields?["description"]?.string.map { phrase + "\n" + $0 } ?? phrase
        }
    }

    /// Every value the event carries, in full: the Mac's help and the phone's details sheet.
    public func details(agents: [ChannelAgent]) -> [(label: String, value: String)] {
        var details: [(label: String, value: String)] = []
        if actor != nil { details.append(("By", actorName(agents: agents))) }
        if let member = member?.name { details.append(("Member", member)) }
        if let name { details.append(("Name", name)) }
        if let purpose { details.append(("Purpose", purpose)) }
        if let directory { details.append(("Folder", directory)) }
        if let preview {
            details.append(("Preview", preview.kind == "screen" ? "Screen" : preview.url ?? preview.kind))
        }
        if let artifact { details.append(("Artifact", artifact.title)) }
        if let routine {
            details.append(("Routine", routine.title))
            details.append(("Schedule", routine.schedule))
            details.append(("Prompt", routine.prompt))
        }
        if let description = unknownFields?["description"]?.string { details.append(("Details", description)) }
        return details
    }
}
