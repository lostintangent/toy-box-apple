import ToyBoxClient
import ToyBoxKit
import SwiftUI

/// Pin Channel or Unpin Channel, then Archive Channel or Unarchive Channel, which every menu with
/// Edit Channel offers before it and disables with it. A channel is in one group at a time, so
/// pinning an archived one moves it straight to Pinned.
public struct ChannelGroupMenuItems: View {
    let channelId: String
    let catalog: ChannelCatalogStore?

    public init(_ channelId: String, in catalog: ChannelCatalogStore?) {
        self.channelId = channelId
        self.catalog = catalog
    }

    /// Read here, so the catalog's changes redraw only these items, not the menu's host.
    private var group: Channel.Group? { catalog?.channels.first { $0.id == channelId }?.group }

    public var body: some View {
        let group = group
        if group == .pinned {
            Button("Unpin Channel", systemImage: "pin.slash") { choose(nil) }
        } else {
            Button("Pin Channel", systemImage: "pin") { choose(.pinned) }
        }
        if group == .archived {
            Button("Unarchive Channel", systemImage: "tray.and.arrow.up") { choose(nil) }
        } else {
            Button("Archive Channel", systemImage: "archivebox") { choose(.archived) }
        }
    }

    private func choose(_ group: Channel.Group?) {
        guard let catalog else { return }
        let change: FieldChange<Channel.Group> = group.map { .set($0) } ?? .clear
        Task.immediate { await catalog.edit(.init(group: change), for: channelId) }
    }
}
