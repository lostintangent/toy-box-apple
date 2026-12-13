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
        /// Its team, for naming who wrote each message.
        public let agents: [ChannelAgent]
        public var id: ChannelTarget { target }
        /// Whether it waits for a reply, which sorts it with the requests.
        public var isWaiting: Bool { !channel.requests.isEmpty }
        /// Its inbox emptied while you were in it, so it says you're caught up.
        public var isCaughtUp: Bool { channel.inbox.isEmpty }
    }

    /// What the Inbox rows say about every channel's inbox right now.
    public struct Summary: Equatable, Sendable {
        /// The channels waiting for a reply, then those whose inbox holds no request, in the page's order.
        public let waiting: [String]
        public let messages: [String]

        public init(_ groups: [Group]) {
            waiting = groups.filter(\.isWaiting).map(\.channel.name)
            messages = groups.filter { !$0.isWaiting }.map(\.channel.name)
        }

        init(waiting: [String], messages: [String]) {
            self.waiting = waiting
            self.messages = messages
        }

        /// How many channels have something in their inbox.
        public var channelCount: Int { waiting.count + messages.count }
        public var needsYou: Bool { !waiting.isEmpty }

        /// One or two channels by name, then a count, like "Pixels needs you, and 3 channels have messages".
        public var text: String {
            guard !waiting.isEmpty else {
                return messages.isEmpty ? "You’re caught up" : Self.naming(messages, "has messages", "have messages")
            }
            let asked = Self.naming(waiting, "needs you", "need you")
            switch messages.count {
            case 0: return asked
            case 1: return "\(asked), and 1 channel has messages"
            default: return "\(asked), and \(messages.count) channels have messages"
            }
        }

        private static func naming(_ names: [String], _ one: String, _ many: String) -> String {
            switch names.count {
            case 1: "\(names[0]) \(one)"
            case 2: "\(names[0]) and \(names[1]) \(many)"
            default: "\(names[0]), \(names[1]) and \(names.count - 2) more \(many)"
            }
        }
    }

    /// The channel you picked.
    private var picked: ChannelTarget?
    /// The first channel listed, which is yours until you pick another. Listing doesn't redraw the
    /// page, so it's safe to do from the page's body.
    @ObservationIgnored private var first: ChannelTarget?

    public init() {}

    /// The channel you picked, or else the first one listed.
    public var selection: ChannelTarget? {
        get { picked ?? first }
        set { picked = newValue }
    }

    /// The channels with something for you, and the one you're in even once it empties. Nil while
    /// none is listed and a server hasn't answered or given up, so the page never says you're caught
    /// up before it knows. `open` is the channels open in a window, whose own stores are newer than
    /// the list.
    public func groups(in catalogs: [ChannelCatalogStore], open: Set<ChannelTarget> = []) -> [Group]? {
        let listed = Self.listed(in: catalogs, open: open)
        let kept = selection.flatMap { selected in listed.contains { $0.target == selected } ? selected : nil }
        let groups = listed.filter { !$0.isCaughtUp || $0.target == kept }
        guard !groups.isEmpty || catalogs.allSatisfy({ $0.isLoaded || $0.connection == .cannotConnect })
        else { return nil }
        let ordered = Self.ordered(groups)
        // Until something lists, or after yours is archived or deleted, the first one is yours.
        if kept == nil { first = ordered.first?.target }
        return ordered
    }

    /// The group the page shows: yours, or the first after yours is archived or deleted.
    public func selected(in groups: [Group]) -> Group? {
        groups.first { $0.target == selection } ?? groups.first
    }

    /// Where Next goes once yours empties: the first other channel with something for you.
    public func next(in groups: [Group]) -> Group? {
        let shown = selected(in: groups)?.target
        return groups.first { $0.target != shown && !$0.isCaughtUp }
    }

    /// Every channel's inbox right now, in the page's order, which the rows sum up. It's nil until a
    /// server has answered.
    public static func groups(in catalogs: [ChannelCatalogStore], open: Set<ChannelTarget> = []) -> [Group]? {
        guard catalogs.contains(where: \.isLoaded) else { return nil }
        return ordered(listed(in: catalogs, open: open).filter { !$0.isCaughtUp })
    }

    /// The Inbox rows' summary, or nil until a server has answered.
    public static func summary(in catalogs: [ChannelCatalogStore], open: Set<ChannelTarget> = []) -> Summary? {
        groups(in: catalogs, open: open).map(Summary.init)
    }

    /// Every channel that isn't archived, on every server in Settings' order.
    private static func listed(in catalogs: [ChannelCatalogStore], open: Set<ChannelTarget>) -> [Group] {
        catalogs.flatMap { catalog in
            let server = ChannelTarget.normalizedServer(catalog.api.baseURL)
            let listing = ChannelListing(catalog: catalog,
                                         openChannelIDs: Set(open.filter { $0.serverURL == server }.map(\.channelID)))
            return catalog.channels.filter { $0.group != .archived }.compactMap { channel -> Group? in
                guard let target = catalog.target(channel.id) else { return nil }
                let channel = listing.channel(channel)
                return Group(target: target, catalog: catalog, channel: channel, agents: listing.agents(channel))
            }
        }
    }

    /// Requests first, then the most recently active, as the catalog orders by `updatedAt`, with a tie
    /// in Settings order.
    private static func ordered(_ groups: [Group]) -> [Group] {
        groups.enumerated().sorted { a, b in
            if a.element.isWaiting != b.element.isWaiting { return a.element.isWaiting }
            let (first, second) = (a.element.channel.updatedAt, b.element.channel.updatedAt)
            return first == second ? a.offset < b.offset : first > second
        }.map(\.element)
    }
}
