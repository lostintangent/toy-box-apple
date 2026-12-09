import ToyBoxClient
import SwiftUI

extension ChannelCatalogStore.Connection {
    /// A server's status dot on both apps. A failure keeps the rows and shows orange, unless no rows
    /// have loaded or the server refused this app, which shows red.
    public var dot: Color {
        switch self {
        case .connected: .green
        case .connecting: .secondary
        case .reconnecting: .orange
        case .cannotConnect: .red
        }
    }
}
