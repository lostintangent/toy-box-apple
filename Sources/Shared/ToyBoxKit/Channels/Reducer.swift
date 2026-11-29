import Foundation

/// One event on a channel's stream, the same union as Toy Box's `ChannelSubscriptionEvent`.
public enum ChannelSubscriptionEvent: Decodable, Equatable, Sendable {
    case snapshot(ChannelState)
    /// The replay after a resumed revision has arrived.
    case resumed
    case change(ChannelEvent, revision: Int)
    case deleted(channelId: String)
    /// A type this client doesn't read, like `presence`, which it ignores.
    case unknown(String)

    package enum CodingKeys: String, CodingKey {
        case type, revision, state, channelId, message, sequence, agentId, reaction, tasks, model, updatedAt
        case seenThrough, member, status, bookmarks
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let type = try values.decode(String.self, forKey: .type)
        switch type {
        case "snapshot": self = .snapshot(try values.decode(ChannelState.self, forKey: .state))
        case "resumed": self = .resumed
        case "deleted": self = .deleted(channelId: try values.decode(String.self, forKey: .channelId))
        default:
            guard let event = try ChannelEvent(type, values) else { self = .unknown(type); return }
            self = .change(event, revision: try values.decode(Int.self, forKey: .revision))
        }
    }
}

/// A committed change to a channel, the same union as Toy Box's `ChannelEvent`.
public enum ChannelEvent: Equatable, Sendable {
    case message(ChannelMessage)
    /// An agent's reaction to a message, or `nil` when it takes one back.
    case reaction(sequence: Int, agentId: String, reaction: String?)
    case tasks([ChannelTask])
    case model(ModelConfiguration, updatedAt: String)
    case read(seenThrough: Int)
    case bookmarks([Int])
    case member(ChannelAgent)
    case status(agentId: String, ChannelAgent.Status?)

    /// The change a stream event of this type carries, or `nil` for a type that isn't one.
    init?(_ type: String, _ values: KeyedDecodingContainer<ChannelSubscriptionEvent.CodingKeys>) throws {
        switch type {
        case "message": self = .message(try values.decode(ChannelMessage.self, forKey: .message))
        case "reaction":
            self = .reaction(sequence: try values.decode(Int.self, forKey: .sequence),
                             agentId: try values.decode(String.self, forKey: .agentId),
                             reaction: try values.decodeIfPresent(String.self, forKey: .reaction))
        case "tasks": self = .tasks(try values.decode([ChannelTask].self, forKey: .tasks))
        case "model":
            self = .model(try values.decode(ModelConfiguration.self, forKey: .model),
                          updatedAt: try values.decode(String.self, forKey: .updatedAt))
        case "read": self = .read(seenThrough: try values.decode(Int.self, forKey: .seenThrough))
        case "bookmarks": self = .bookmarks(try values.decode([Int].self, forKey: .bookmarks))
        case "member": self = .member(try values.decode(ChannelAgent.self, forKey: .member))
        case "status":
            self = .status(agentId: try values.decode(String.self, forKey: .agentId),
                           try values.decodeIfPresent(ChannelAgent.Status.self, forKey: .status))
        default: return nil
        }
    }
}

extension ChannelState {
    /// The state after one server event, the same as Toy Box's `reduceChannelState`.
    public func applying(_ event: ChannelSubscriptionEvent) -> ChannelState {
        switch event {
        case .snapshot(let snapshot): snapshot
        case .change(let change, let revision) where revision > self.revision: applying(change, revision: revision)
        case .change, .resumed, .deleted, .unknown: self
        }
    }

    private func applying(_ event: ChannelEvent, revision: Int) -> ChannelState {
        let previous = self
        var next = previous
        next.revision = revision
        switch event {
        case .tasks(let tasks):
            next.channel.tasks = tasks
        case .model(let model, let updatedAt):
            next.channel.model = model
            next.channel.updatedAt = updatedAt
        case .read(let seenThrough):
            next.channel.seenThrough = seenThrough
        case .bookmarks(let bookmarks):
            next.bookmarks = bookmarks
        case .status(let agentId, let status):
            if agentId == next.lead.id { next.lead.status = status }
            else if let index = next.members.firstIndex(where: { $0.id == agentId }) {
                next.members[index].status = status
            }
        case .member(let member):
            upsertMember(&next, member)
        case .reaction(let sequence, let agentId, let reaction):
            next.messages = next.messages.map { reduceReaction($0, sequence: sequence, agentId: agentId, reaction: reaction) }
            if let request = next.request {
                next.request = reduceReaction(request, sequence: sequence, agentId: agentId, reaction: reaction)
            }
        case .message(let message):
            next.messages = upsertMessage(previous.messages, message)
            next.channel.latestSequence = max(previous.channel.latestSequence, message.sequence)
            next.channel.updatedAt = message.timestamp
            if !message.isSystem {
                if message.sender.type == "user" {
                    // A user message reads its channel through itself, however it was posted.
                    next.channel.seenThrough = max(previous.channel.seenThrough, message.sequence)
                    next.channel.requestSequence = nil
                } else if message.request == true { next.channel.requestSequence = message.sequence }
            } else if let content = message.system {
                switch content.type {
                case "channel_renamed":
                    if let name = content.name { next.channel.name = name }
                case "channel_avatar_changed":
                    if let avatar = content.avatar { next.channel.avatar = avatar }
                case "channel_purpose_changed":
                    next.channel.purpose = content.purpose
                case "channel_directory_changed":
                    next.channel.directory = content.directory
                case "preview_changed":
                    next.channel.preview = content.preview
                case "tasks_completed":
                    next.channel.completedSequence = message.sequence
                case "member_joined":
                    if let member = content.member { upsertMember(&next, member) }
                case "member_left":
                    if let member = content.member {
                        next.members.removeAll { $0.id == member.id }
                        next.channel.tasks = next.channel.tasks.unassigning(agentId: member.id)
                    }
                case "artifact_shared":
                    if var artifact = content.artifact {
                        artifact.id = artifact.file.id
                        if let index = next.artifacts.firstIndex(where: { $0.id == artifact.id }) {
                            artifact.sharedAt = next.artifacts[index].sharedAt
                            artifact.url = artifact.url ?? next.artifacts[index].url
                            next.artifacts[index] = artifact
                        } else {
                            artifact.sharedAt = message.timestamp
                            next.artifacts.append(artifact)
                        }
                    }
                case "artifact_removed":
                    if let file = content.artifact?.file {
                        next.artifacts.removeAll { $0.id == file.id }
                        next.channel.tasks = next.channel.tasks.unlinking(artifactId: file.id)
                    }
                case "routine_scheduled", "routine_edited":
                    if let routine = content.routine {
                        if let index = next.routines.firstIndex(where: { $0.id == routine.id }) {
                            next.routines[index] = routine
                        } else { next.routines.append(routine) }
                    }
                case "routine_deleted":
                    if let routine = content.routine { next.routines.removeAll { $0.id == routine.id } }
                default: break
                }
            }
        }
        if next.channel.requestSequence != previous.channel.requestSequence {
            next.request = nil
            if case .message(let message) = event, !message.isSystem, message.request == true { next.request = message }
        }
        return next
    }
}

extension Array where Element == ChannelMessage {
    /// These messages plus any incoming ones not already here, in sequence order.
    public func merging(_ incoming: [ChannelMessage]) -> [ChannelMessage] {
        var ids = Set(map(\.id))
        let additions = incoming.filter { ids.insert($0.id).inserted }
        return additions.isEmpty ? self : (self + additions).sorted { $0.sequence < $1.sequence }
    }
}

private func upsertMessage(_ messages: [ChannelMessage], _ message: ChannelMessage) -> [ChannelMessage] {
    var next = messages.filter { $0.id != message.id }
    let index = next.firstIndex { $0.sequence >= message.sequence } ?? next.endIndex
    next.insert(message, at: index)
    return next
}

private func upsertMember(_ state: inout ChannelState, _ member: ChannelAgent) {
    state.members.removeAll { $0.id == member.id }
    state.members.append(member)
    state.members.sort {
        let comparison = $0.name.localizedCompare($1.name)
        return comparison == .orderedSame ? $0.id.localizedCompare($1.id) == .orderedAscending
            : comparison == .orderedAscending
    }
}

private func reduceReaction(_ message: ChannelMessage, sequence: Int, agentId: String,
                            reaction: String?) -> ChannelMessage {
    guard message.sequence == sequence, !message.isSystem else { return message }
    var next = message
    var reactions = (message.reactions ?? []).filter { $0.agentId != agentId }
    if let reaction { reactions.append(.init(agentId: agentId, reaction: reaction)) }
    next.reactions = reactions.isEmpty ? nil : reactions
    return next
}
