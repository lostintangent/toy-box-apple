import Foundation
import ToyBoxKit

/// The channel list as both apps show it: live from a channel's store while it's open, else from the catalog.
@MainActor
public struct ChannelListing {
    private let catalog: ChannelCatalogStore?
    private let openChannelIDs: Set<String>
    private let widgets: ChannelWidgets?

    public init(catalog: ChannelCatalogStore?, openChannelIDs: Set<String>, widgets: ChannelWidgets? = nil) {
        self.catalog = catalog
        self.openChannelIDs = openChannelIDs
        self.widgets = widgets
    }

    /// An open channel's folder and preview come from its own stream, which can deliver them before the
    /// channel list does. The rest, its inbox included, is the list's row, so live state never reorders it.
    /// A request the outbox is answering leaves the inbox, so a row's mark, its card and what VoiceOver
    /// says all clear the moment you reply.
    public func channel(_ channel: Channel) -> Channel {
        var shown = channel
        if let catalog { shown.inbox = catalog.unanswered(channel) }
        guard openChannelIDs.contains(channel.id), let store = catalog?.existingChannel(id: channel.id),
              let details = store.details else { return shown }
        shown.directory = details.directory
        shown.preview = details.preview
        return shown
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

    /// A channel's inbox as the list shows it, with its team and its widget once that can be drawn.
    public func inbox(_ channel: Channel) -> Inbox? {
        guard let catalog, let target = catalog.target(channel.id) else { return nil }
        return Inbox(target: target, catalog: catalog, channel: self.channel(channel), agents: agents(channel),
                     widget: widgets?.drawable(for: target))
    }

    public func attention(_ channel: Channel) -> Channel.Attention? {
        self.channel(channel).sidebarAttention(isOpen: openChannelIDs.contains(channel.id))
    }

    /// What a collapsed server marks for the rows it hides, from the inboxes they show: waiting while
    /// any asks for a reply, otherwise unread while any closed one holds a message. A finished task
    /// with no message keeps to its row's check. Archived channels mark neither, as they leave the badges.
    public var collapsedAttention: Channel.Attention? {
        let shown = (catalog?.channels ?? []).filter { $0.group != .archived }.map(channel)
        if shown.contains(where: { !$0.requests.isEmpty }) { return .waiting }
        return shown.contains { !$0.inbox.isEmpty && !openChannelIDs.contains($0.id) } ? .unread : nil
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
