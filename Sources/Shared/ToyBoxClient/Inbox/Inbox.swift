import Foundation
import Observation
import ToyBoxKit

/// Every channel's inbox on every server, as the Inbox page lists them: each channel whose inbox
/// isn't empty, those with an open request first, then the most recently active. Archived channels
/// stay out. The page shows one channel's inbox at a time, and the one you're in never moves: it's
/// the first listed until you pick another, and it stays, saying you're caught up, after its inbox
/// empties. Whoever shows the page keeps one `Inbox` until the person leaves it, and the next visit
/// starts at the first channel again.
@MainActor @Observable
public final class Inbox {
    /// One channel's part of the page.
    public struct Group: Identifiable {
        public let target: ChannelTarget
        public let catalog: ChannelCatalogStore
        /// The channel as the sidebar shows it, live from its own store while it's open.
        public let channel: Channel
        let listing: ChannelListing
        public var id: ChannelTarget { target }
        /// Its inbox with the team that wrote it, which only the channel on show needs.
        @MainActor public var inbox: InboxCards.Inbox {
            .init(target: target, channel: channel, agents: listing.agents(channel))
        }
    }

    /// The channel you picked, nil until you pick one.
    public var selection: ChannelTarget?
    /// The page's channel until you pick one: the first it showed. Keeping it doesn't redraw the page,
    /// so it's safe to do from the page's body.
    @ObservationIgnored private var first: ChannelTarget?

    public init() {}

    /// The channels with something for you, and the one you're in even once it empties. Nil while
    /// none is listed and a server hasn't answered or given up, so the page never says you're caught
    /// up before it knows. `open` is the channels open in a window, whose own stores are newer than
    /// the list.
    public func groups(in catalogs: [ChannelCatalogStore], open: Set<ChannelTarget> = []) -> [Group]? {
        let kept = selection ?? first
        let groups = Self.listed(in: catalogs, open: open).filter { !$0.channel.inbox.isEmpty || $0.target == kept }
        guard !groups.isEmpty || catalogs.allSatisfy({ $0.isLoaded || $0.connection == .cannotConnect })
        else { return nil }
        return Self.ordered(groups)
    }

    /// The group the page shows: the one you picked, or else the first listed, which stays as it
    /// empties until you pick another. After either is archived or deleted, it's the first.
    public func selected(in groups: [Group]) -> Group? {
        let shown = groups.first { $0.target == selection ?? first } ?? groups.first
        if selection == nil { first = shown?.target }
        return shown
    }

    /// Where Next goes once yours empties: the first other channel with something for you.
    public func next(in groups: [Group]) -> Group? {
        let shown = selected(in: groups)?.target
        return groups.first { $0.target != shown && !$0.channel.inbox.isEmpty }
    }

    /// What the Inbox's mark shows right now: a request while any channel needs you, else the unread
    /// dot while any holds messages for you, and nothing once every one is caught up or before a
    /// server answers. Archived channels stay out, as they do from the page.
    public static func attention(in catalogs: [ChannelCatalogStore]) -> Channel.Attention? {
        let messages = catalogs.flatMap { catalog in
            catalog.channels.filter { $0.group != .archived }.flatMap(catalog.unanswered)
        }
        return messages.contains { $0.request == true } ? .waiting : messages.isEmpty ? nil : .unread
    }

    /// Every channel that isn't archived, on every server in Settings' order.
    private static func listed(in catalogs: [ChannelCatalogStore], open: Set<ChannelTarget>) -> [Group] {
        catalogs.flatMap { catalog in
            let server = ChannelTarget.normalizedServer(catalog.api.baseURL)
            let listing = ChannelListing(catalog: catalog,
                                         openChannelIDs: Set(open.filter { $0.serverURL == server }.map(\.channelID)))
            return catalog.channels.filter { $0.group != .archived }.compactMap { channel -> Group? in
                guard let target = catalog.target(channel.id) else { return nil }
                return Group(target: target, catalog: catalog, channel: listing.channel(channel), listing: listing)
            }
        }
    }

    /// Requests first, then the most recently active, as the catalog orders by `updatedAt`. The sort
    /// is stable, so a tie keeps Settings' order.
    private static func ordered(_ groups: [Group]) -> [Group] {
        groups.sorted { a, b in
            let (aWaits, bWaits) = (a.channel.attention == .waiting, b.channel.attention == .waiting)
            return aWaits != bWaits ? aWaits : a.channel.updatedAt > b.channel.updatedAt
        }
    }
}
