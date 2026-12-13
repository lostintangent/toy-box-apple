import Foundation
import Observation
import ToyBoxKit

/// Every channel's inbox on every server, as the Inbox page lists them: each channel whose inbox
/// isn't empty, those with an open request first, newest first within each. Archived channels stay
/// out, as they do from Needs You. While the page shows, its order holds still, so nothing moves
/// what you're reading: a channel keeps its place, one that empties stays until you leave, and one
/// that gains something joins below the rest. Whoever shows the page keeps one `Inbox` until the
/// person leaves it, and a new one starts the next visit in a fresh order.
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
        /// Its inbox emptied while the page showed, so it says it's caught up until you leave.
        public var isCaughtUp: Bool { channel.inbox.isEmpty }

        /// When its newest open request asked, or else when its newest message for you arrived.
        var newest: Date {
            let message = channel.requests.last ?? channel.inbox.last
            return message.flatMap { try? Date($0.timestamp, strategy: .iso8601) }
                ?? (try? Date(channel.updatedAt, strategy: .iso8601)) ?? .distantPast
        }
    }

    /// What the Inbox rows say about every channel's inbox right now, whatever order the page holds.
    public struct Summary: Equatable, Sendable {
        /// The channels waiting for a reply, then those whose inbox holds no request, each newest first.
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

    /// The order the page shows, held from the first time it lists its groups. Listing them doesn't
    /// redraw the page, so it's safe to do from the page's body.
    @ObservationIgnored private var shown: [ChannelTarget]?

    public init() {}

    /// The groups in the page's order, or nil while that order could still move: until every server
    /// has answered or given up, and so have the peers they list, so none lands late and pushes in.
    /// Once listed, the order holds, and a server that joins later is something new, so its channels
    /// join below. `open` is the channels open in a window, whose own stores are newer than the list.
    public func groups(in catalogs: [ChannelCatalogStore], readingPeers: Bool,
                       open: Set<ChannelTarget> = []) -> [Group]? {
        guard shown != nil || !readingPeers && catalogs.allSatisfy({ $0.isLoaded || $0.connection == .cannotConnect })
        else { return nil }
        let listed = Self.listed(in: catalogs, open: open)
        let order = Self.order(listed.filter { !$0.isCaughtUp }, holding: shown, among: Set(listed.map(\.target)))
        shown = order
        let groups = Dictionary(listed.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        return order.compactMap { groups[$0] }
    }

    /// Every channel's inbox right now, in the order a fresh page would show it, which the menu bar
    /// lists and the rows sum up. It's nil until a server has answered.
    public static func groups(in catalogs: [ChannelCatalogStore], open: Set<ChannelTarget> = []) -> [Group]? {
        guard catalogs.contains(where: \.isLoaded) else { return nil }
        let filled = listed(in: catalogs, open: open).filter { !$0.isCaughtUp }
        let groups = Dictionary(filled.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        return order(filled, holding: nil, among: []).compactMap { groups[$0] }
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

    /// Requests first, then newest first, with a tie in Settings order. Held, the shown order stays for
    /// every channel that's still listed, and newly filled inboxes join below it in that order.
    static func order(_ filled: [Group], holding shown: [ChannelTarget]?, among listed: Set<ChannelTarget>)
        -> [ChannelTarget] {
        let fresh = filled.indices.sorted { first, second in
            let a = filled[first], b = filled[second]
            if a.isWaiting != b.isWaiting { return a.isWaiting }
            return a.newest == b.newest ? first < second : a.newest > b.newest
        }.map { filled[$0].target }
        guard let shown else { return fresh }
        let kept = shown.filter(listed.contains)
        return kept + fresh.filter { !kept.contains($0) }
    }
}
