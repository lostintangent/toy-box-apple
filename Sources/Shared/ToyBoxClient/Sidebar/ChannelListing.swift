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

    /// An open channel's folder, preview and open requests come from its own stream, which can deliver
    /// them before the channel list does. The rest is the list's row, so live state never reorders it.
    public func channel(_ channel: Channel) -> Channel {
        guard openChannelIDs.contains(channel.id), let store = catalog?.existingChannel(id: channel.id),
              let details = store.details else { return channel }
        var live = channel
        live.directory = details.directory
        live.preview = details.preview
        live.requestSequence = store.requestSequence
        // The stream's requests carry reactions, which an inbox leaves out.
        live.inbox = (store.requests.map { request in
            var request = request
            request.reactions = nil
            return request
        } + channel.inbox.filter { $0.request != true }).sorted { $0.sequence < $1.sequence }
        return live
    }

    public func attention(_ channel: Channel) -> Channel.Attention? {
        self.channel(channel).sidebarAttention(isOpen: openChannelIDs.contains(channel.id))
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
