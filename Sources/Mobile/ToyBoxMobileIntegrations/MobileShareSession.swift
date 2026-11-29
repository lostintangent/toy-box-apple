import ToyBoxClient
import ToyBoxKit
import Foundation
import Intents
import Observation

/// The share extension's one message: where it goes and what it carries. Sending saves it to the
/// shared outbox and makes one attempt while the sheet shows Sending. Whatever that doesn't settle,
/// the app shows and sends at its next launch.
@MainActor @Observable
public final class MobileShareSession {
    public struct Target: Equatable, Sendable {
        /// The address of the server the channel is on.
        public let serverURL: String
        public let id: String
        public let name: String
        /// Nil until the channel list loads, for a channel suggested by the share sheet.
        public let avatar: ChannelAvatar?
    }

    public enum Phase: Equatable, Sendable {
        case composing, sending, sent
    }

    /// One per server the app saved, in Settings order, and none until the app has connected once.
    public let catalogs: [ChannelCatalogStore]
    public let recents: [ChannelTarget]
    public private(set) var content: MobileShareContent?
    public private(set) var contentError: String?
    public private(set) var phase = Phase.composing
    /// Nil until a channel is chosen, which the share sheet shows as the channel list.
    public private(set) var target: Target?
    public var note = ""

    @ObservationIgnored private let history: MobileShareHistory?
    @ObservationIgnored private let outbox: ChannelOutbox?

    /// `intent` is the suggestion the share sheet opened from. One for a server the app doesn't have,
    /// or a channel its server no longer lists, leaves no channel chosen. Tests pass their own `outbox`.
    public init(history: MobileShareHistory?, intent: INSendMessageIntent?, session: URLSession = .shared,
                outbox: ChannelOutbox? = nil) {
        self.history = history
        catalogs = (history?.servers ?? []).compactMap { saved in
            (try? ChannelAPI(serverURL: saved.url, session: session)).map { ChannelCatalogStore(api: $0, name: saved.name) }
        }
        self.outbox = catalogs.isEmpty ? nil : outbox ?? .mobile(sendsOnce: true)
        for catalog in catalogs { catalog.outbox = self.outbox }
        recents = history?.recents ?? []
        if let identifier = intent?.conversationIdentifier, let suggested = ChannelTarget(identifier: identifier),
           let catalog = catalogs.first(at: suggested.serverURL) {
            target = Target(serverURL: catalog.api.baseURL.absoluteString, id: suggested.channelID,
                            name: intent?.speakableGroupName?.spokenPhrase ?? suggested.channelID, avatar: nil)
        }
    }

    public var isLocked: Bool { phase != .composing }

    public var canSend: Bool {
        guard target != nil, let content, phase == .composing else { return false }
        return !content.attachments.isEmpty || !content.message(note: note).isEmpty
    }

    /// The lead first, then the channel's members, as the audience pill reads them.
    public var agents: [ChannelAgent] {
        guard let target else { return [] }
        return ChannelListing(catalog: catalogs.first(at: target.serverURL), openChannelIDs: [])
            .catalogAgents(channelID: target.id)
    }

    /// The sheet's channels, starting with the ones shared to most recently.
    public func choices(matching query: String)
        -> (recent: [ChannelCatalogStore.Choice], others: [[ChannelCatalogStore.Choice]]) {
        catalogs.choices(matching: query, recents: recents)
    }

    /// Reads what was shared while the channel list loads.
    public func start(_ providers: sending [NSItemProvider], title: String?) async {
        let channels = Task { await refreshChannels() }
        do { content = try await MobileShareContent.load(providers, title: title) }
        catch { contentError = error.localizedDescription }
        await channels.value
    }

    public func refreshChannels() async {
        await withTaskGroup(of: Void.self) { group in
            for catalog in catalogs { group.addTask { await catalog.refresh() } }
        }
        guard phase == .composing, let target, let catalog = catalogs.first(at: target.serverURL),
              catalog.isLoaded else { return }
        self.target = catalog.channels.first { $0.id == target.id }.map {
            Target(serverURL: target.serverURL, id: target.id, name: $0.name, avatar: $0.avatar)
        }
    }

    public func choose(_ choice: ChannelCatalogStore.Choice) {
        guard !isLocked else { return }
        target = Target(serverURL: choice.catalog.api.baseURL.absoluteString, id: choice.channel.id,
                        name: choice.channel.name, avatar: choice.channel.avatar)
    }

    /// Returns once the one attempt settles, even offline, and the app shows any failure in the channel.
    public func send() async {
        guard canSend, let target, let content, let outbox,
              let catalog = catalogs.first(at: target.serverURL) else { return }
        phase = .sending
        await outbox.send(content.message(note: note), attachments: content.attachments,
                          to: target.id, on: catalog.api.baseURL)
        phase = .sent
        await history?.recordSend(serverURL: target.serverURL, channelID: target.id, name: target.name,
                                  avatar: target.avatar).value
    }
}
