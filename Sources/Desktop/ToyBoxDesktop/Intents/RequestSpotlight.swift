import AppKit
import ToyBoxKit
import OSLog
import SwiftUI
import ToyBoxUI

/// Spotlight's waiting requests, each with its requester's avatar.
typealias RequestSpotlight = Spotlight<WaitingRequestEntry, WaitingRequestEntity>

extension RequestSpotlight {
    /// Each requester's avatar renders once, until it changes.
    convenience init(index: Index = .spotlight,
                     icon: @escaping @MainActor (ChannelAgent) -> Data? = RequestSpotlight.renderAvatar) {
        let logger = Logger(subsystem: "dev.toybox.desktop", category: "Spotlight")
        var avatars: [String: (agent: ChannelAgent, png: Data)] = [:]
        self.init(index: index, entries: Self.entries(in:)) { entry in
            if let cached = avatars[entry.agent.id], cached.agent == entry.agent {
                return WaitingRequestEntity(entry, thumbnail: cached.png)
            }
            let thumbnail = icon(entry.agent)
            if let thumbnail { avatars[entry.agent.id] = (entry.agent, thumbnail) }
            else { logger.error("Could not render a requester's Spotlight avatar.") }
            return WaitingRequestEntity(entry, thumbnail: thumbnail)
        }
    }

    /// Nil until a server's catalog has loaded and every other has loaded or failed. Unresolved
    /// questions join on a later observation.
    static func entries(in model: AppModel) -> [WaitingRequestEntry]? {
        ChannelIntents.Listed.spotlight(in: model.catalogs) == nil
            ? nil : model.menuBarStatus.waiting.compactMap(WaitingRequestEntry.init)
    }

    static func renderAvatar(_ agent: ChannelAgent) -> Data? {
        thumbnail(AgentAvatarView(agent: agent, size: 64))
    }
}
