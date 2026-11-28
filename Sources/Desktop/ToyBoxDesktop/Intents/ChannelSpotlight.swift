import AppKit
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// What Spotlight knows about a channel.
struct ChannelEntry: Identifiable, Equatable, Sendable {
    let target: ChannelTarget
    let name: String
    let purpose: String?
    let avatar: ChannelAvatar?
    var id: String { target.identifier }

    init(_ target: ChannelTarget, name: String, purpose: String? = nil, avatar: ChannelAvatar? = nil) {
        self.target = target
        self.name = name
        self.purpose = purpose
        self.avatar = avatar
    }

    init(_ listed: ChannelIntents.Listed) {
        self.init(listed.target, name: listed.channel.name, purpose: listed.channel.purposePreview,
                  avatar: listed.channel.avatar)
    }
}

/// Spotlight's channels. Each appears by name, with its purpose and its avatar, and picking one
/// runs Open Channel. A deleted channel leaves, and so does every channel of a server you remove.
typealias ChannelSpotlight = Spotlight<ChannelEntry, ChannelEntity>

extension ChannelSpotlight {
    convenience init(index: Index = .spotlight,
                     icon: @escaping @MainActor (ChannelEntry) async -> Data? = ChannelSpotlight.renderIcon) {
        self.init(index: index, entries: { Self.entries(in: $0.catalogs) }) { entry in
            ChannelEntity(entry.target, name: entry.name, purpose: entry.purpose, thumbnail: await icon(entry))
        }
    }

    /// The channels Spotlight should hold, nil until a server's catalog has loaded and every other
    /// has loaded or failed.
    static func entries(in catalogs: [ChannelCatalogStore]) -> [ChannelEntry]? {
        ChannelIntents.Listed.spotlight(in: catalogs)?.map(ChannelEntry.init)
    }

    static func renderIcon(_ entry: ChannelEntry) async -> Data? {
        await renderIcon(entry.avatar, api: try? ChannelAPI(serverURL: entry.target.serverURL))
    }

    /// A channel's avatar at Spotlight's size, as PNG data. An image loads first, since a renderer
    /// draws only what's already there, and one that can't load draws the #.
    static func renderIcon(_ avatar: ChannelAvatar?, api: ChannelAPI?) async -> Data? {
        if case .image(let address)? = avatar, let api { await ChannelAvatarImages.shared.load(address, api: api) }
        return thumbnail(ChannelMark(avatar, api: api, size: 64))
    }
}
