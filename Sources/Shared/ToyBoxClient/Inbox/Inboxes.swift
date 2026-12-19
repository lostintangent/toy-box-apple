import Foundation
import Observation
import ToyBoxKit

/// Every channel's inbox on every server, as the Inbox page and the menu bar list them: each channel
/// whose inbox isn't empty, those with an open request first, then the most recently active. Archived
/// channels stay out. The page shows one channel's inbox at a time, and the one you're in never moves:
/// it's the first listed until you pick another, and it stays, saying you're caught up, after its inbox
/// empties. Whoever shows the page keeps one `Inboxes` until the person leaves it, and the next visit
/// starts at the first channel again.
@MainActor @Observable
public final class Inboxes {
    /// The channel you picked, nil until you pick one.
    public var selection: ChannelTarget?
    /// The page's channel until you pick one: the first it showed. Keeping it doesn't redraw the page,
    /// so it's safe to do from the page's body.
    @ObservationIgnored private var first: ChannelTarget?

    public init() {}

    /// The channels with something for you, and the one you're in even once it empties, each as
    /// `listing` shows its server. Nil while none is listed and a server hasn't answered or given up,
    /// so the page never says you're caught up before it knows.
    public func listed(in catalogs: [ChannelCatalogStore], listing: (ChannelCatalogStore) -> ChannelListing) -> [Inbox]? {
        let kept = selection ?? first
        let inboxes = catalogs.flatMap { catalog in
            let listing = listing(catalog)
            return catalog.channels.filter { $0.group != .archived }.compactMap(listing.inbox)
        }.filter { !$0.messages.isEmpty || $0.target == kept }
        guard !inboxes.isEmpty || catalogs.allSatisfy({ $0.isLoaded || $0.connection == .cannotConnect })
        else { return nil }
        return Self.ordered(inboxes)
    }

    /// The inbox the page shows: the one you picked, or else the first listed, which stays as it
    /// empties until you pick another. After either is archived or deleted, it's the first.
    public func selected(in inboxes: [Inbox]) -> Inbox? {
        let shown = inboxes.first { $0.target == selection ?? first } ?? inboxes.first
        if selection == nil { first = shown?.target }
        return shown
    }

    /// Where Next goes once yours empties: the first other channel with something for you.
    public func next(in inboxes: [Inbox]) -> Inbox? {
        let shown = selected(in: inboxes)?.target
        return inboxes.first { $0.target != shown && !$0.messages.isEmpty }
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

    /// Requests first, then the most recently active, as the catalog orders by `updatedAt`. The sort
    /// is stable, so a tie keeps Settings' order.
    private static func ordered(_ inboxes: [Inbox]) -> [Inbox] {
        inboxes.sorted { a, b in
            let (aWaits, bWaits) = (a.channel.attention == .waiting, b.channel.attention == .waiting)
            return aWaits != bWaits ? aWaits : a.channel.updatedAt > b.channel.updatedAt
        }
    }
}
