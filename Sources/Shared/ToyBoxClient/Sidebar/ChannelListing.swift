import Foundation
import ToyBoxKit

/// The channel list as both apps show it: live from a channel's store while it's open, else from the catalog.
@MainActor
public struct ChannelListing {
    private let catalog: ChannelCatalogStore?
    private let openChannelIDs: Set<String>

    public init(catalog: ChannelCatalogStore?, openChannelIDs: Set<String>) {
        self.catalog = catalog
        self.openChannelIDs = openChannelIDs
    }

    /// An open channel's folder and preview come from its own stream, which can deliver them before the
    /// channel list does. The rest, its inbox included, is the list's row, so live state never reorders it.
    public func channel(_ channel: Channel) -> Channel {
        guard openChannelIDs.contains(channel.id), let store = catalog?.existingChannel(id: channel.id),
              let details = store.details else { return channel }
        var live = channel
        live.directory = details.directory
        live.preview = details.preview
        return live
    }

    /// A server's channels in a held order, top to bottom, with any it doesn't hold after them in
    /// their own order, so a row someone's working on never moves out from under them.
    package static func ordered(_ channels: [Channel], holding order: [ChannelTarget]?, on server: URL) -> [Channel] {
        guard let order else { return channels }
        let ranks = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let ranked = channels.enumerated().map { offset, channel in
            let target = ChannelTarget(serverURL: server.absoluteString, channelID: channel.id)
            return (rank: target.flatMap { ranks[$0] } ?? order.count + offset, offset: offset, channel: channel)
        }
        return ranked.sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }.map(\.channel)
    }

    public func attention(_ channel: Channel) -> Channel.Attention? {
        self.channel(channel).sidebarAttention(isOpen: openChannelIDs.contains(channel.id))
    }

    /// What a collapsed server marks for the rows it hides: waiting while any of its channels waits
    /// for the person, otherwise unread while any row is unread or finished, so an answer that also
    /// finished a task still shows. Archived channels mark neither, as they leave the badges.
    public var collapsedAttention: Channel.Attention? {
        guard let catalog else { return nil }
        if !catalog.waitingRequests(openChannelIDs: openChannelIDs).isEmpty { return .waiting }
        let hasUnread = catalog.channels.contains { channel in
            channel.group != .archived && attention(channel).map { $0 != .waiting } == true
        }
        return hasUnread ? .unread : nil
    }

    public func agents(_ channel: Channel) -> [ChannelAgent] {
        if openChannelIDs.contains(channel.id), let store = catalog?.existingChannel(id: channel.id), store.isLoaded {
            return store.roster
        }
        return catalogAgents(channelID: channel.id)
    }

    /// The catalog's `working`, for open and closed channels alike. An open channel that becomes
    /// unavailable clears it, as its transcript and Overview do.
    public func working(_ channel: Channel, agents: [ChannelAgent]) -> [ChannelAgent] {
        guard let catalog else { return [] }
        if openChannelIDs.contains(channel.id), catalog.existingChannel(id: channel.id)?.phase.isUnavailable == true {
            return []
        }
        return agents.filter { catalog.working.contains($0.id) }
    }

    public func catalogAgents(channelID: String) -> [ChannelAgent] {
        guard let catalog, let lead = catalog.state?.lead else { return [] }
        return [ChannelAgent.lead(id: channelID, profile: lead)] + catalog.members.filter { $0.channelId == channelID }
    }
}
