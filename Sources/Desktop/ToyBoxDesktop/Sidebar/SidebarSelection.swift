import ToyBoxKit

/// What a window's sidebar selects: the Inbox, with every channel's inbox, or one channel.
enum SidebarSelection: Hashable {
    case inbox
    case channel(ChannelTarget)

    var channel: ChannelTarget? {
        if case .channel(let target) = self { target } else { nil }
    }
}
