import Foundation

public struct ChannelCatalog: Codable, Equatable, Sendable {
    /// First, so a server without the required Lead profile fails on it.
    public var lead: ChannelLeadProfile
    public var channels: [Channel]
    public var members: [ChannelAgent]
    public var working: [String]

    public init(lead: ChannelLeadProfile, channels: [Channel] = [],
                members: [ChannelAgent] = [], working: [String] = []) {
        self.lead = lead
        self.channels = channels
        self.members = members
        self.working = working
    }
}

/// One change on the catalog stream. The stream opens with a snapshot and reopens with a fresh one,
/// so applying events in order keeps the same catalog the JSON route returns.
public enum ChannelCatalogEvent: Decodable, Equatable, Sendable {
    case snapshot(ChannelCatalog)
    /// The sorted IDs of every agent working now, sent only when the set changes.
    case working([String])
    /// A channel's row, without its inbox, which the channel keeps until `channelInbox`.
    case channelUpserted(Channel)
    /// A channel's whole inbox, sent only when it changes.
    case channelInbox(channelId: String, inbox: [ChannelMessage])
    case channelDeleted(channelId: String)
    case memberUpserted(ChannelAgent)
    case memberDeleted(channelId: String, agentId: String)
    /// A type this client doesn't know, which it ignores.
    case unknown(String)

    private enum CodingKeys: String, CodingKey { case type, catalog, working, channel, channelId, inbox, member, agentId }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let type = try values.decode(String.self, forKey: .type)
        switch type {
        case "snapshot": self = .snapshot(try values.decode(ChannelCatalog.self, forKey: .catalog))
        case "working": self = .working(try values.decode([String].self, forKey: .working))
        case "channel.upserted": self = .channelUpserted(try values.decode(Channel.self, forKey: .channel))
        case "channel.inbox":
            self = .channelInbox(channelId: try values.decode(String.self, forKey: .channelId),
                                 inbox: try values.decode([ChannelMessage].self, forKey: .inbox))
        case "channel.deleted": self = .channelDeleted(channelId: try values.decode(String.self, forKey: .channelId))
        case "channel.member.upserted": self = .memberUpserted(try values.decode(ChannelAgent.self, forKey: .member))
        case "channel.member.deleted":
            self = .memberDeleted(channelId: try values.decode(String.self, forKey: .channelId),
                                  agentId: try values.decode(String.self, forKey: .agentId))
        default: self = .unknown(type)
        }
    }
}

public extension ChannelCatalog {
    /// Applies a change the way the web channel list does. Channels stay newest first, then by ID,
    /// a row replaces one only from the same revision or later and keeps its inbox, a new member goes
    /// first, and a deleted channel takes its members with it.
    mutating func apply(_ event: ChannelCatalogEvent) {
        switch event {
        case .snapshot(let catalog):
            self = catalog
        case .working(let ids):
            working = ids
        case .channelUpserted(var channel):
            let current = channels.first { $0.id == channel.id }
            if let current, current.revision > channel.revision { return }
            channel.inbox = current?.inbox ?? []
            channels.removeAll { $0.id == channel.id }
            channels.append(channel)
            channels.sort { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id }
        case .channelInbox(let channelId, let inbox):
            if let index = channels.firstIndex(where: { $0.id == channelId }) { channels[index].inbox = inbox }
        case .channelDeleted(let channelId):
            channels.removeAll { $0.id == channelId }
            members.removeAll { $0.channelId == channelId }
        case .memberUpserted(let member):
            if let index = members.firstIndex(where: { $0.id == member.id }) { members[index] = member }
            else { members.insert(member, at: 0) }
        case .memberDeleted(_, let agentId):
            members.removeAll { $0.id == agentId }
        case .unknown:
            break
        }
    }
}
