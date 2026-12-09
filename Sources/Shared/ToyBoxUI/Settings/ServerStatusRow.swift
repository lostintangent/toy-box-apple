import ToyBoxClient
import SwiftUI

/// A server's Status: its dot and the word for it, as its row and the sidebar footer show them. It
/// never says why, which the server's header in the sidebar does.
public struct ServerStatusRow: View {
    let catalog: ChannelCatalogStore

    public init(_ catalog: ChannelCatalogStore) { self.catalog = catalog }

    public var body: some View {
        let connection = catalog.connection
        LabeledContent("Status") {
            HStack(spacing: 6) {
                Circle().fill(connection.dot).frame(width: Self.dot, height: Self.dot)
                Text(connection.word)
            }
        }
    }

    /// Each app's server list dot.
    #if os(macOS)
    private static let dot: CGFloat = 7
    #else
    private static let dot: CGFloat = 8
    #endif
}
