import ToyBoxClient
import SwiftUI

/// How the sidebar footer shows a server's connection on both apps: its dot, its words, and which
/// server stands for the rest.
public struct SidebarFooter: Equatable {
    public let connection: ChannelCatalogStore.Connection
    public let dot: Color
    /// Precedes the server in the footer's help.
    public let verb: String
    public let accessibilityValue: String
    /// The word a server's Status row in Settings shows after the dot.
    public let word: String

    /// An orange or red dot.
    public var isFailing: Bool { connection == .reconnecting || connection == .cannotConnect }

    public init(_ connection: ChannelCatalogStore.Connection) {
        switch connection {
        case .connecting: self.init(connection, .secondary, "Connecting to", "connecting", "Connecting…")
        case .connected: self.init(connection, .green, "Connected to", "connected", "Connected")
        case .reconnecting: self.init(connection, .orange, "Reconnecting to", "reconnecting", "Reconnecting…")
        case .cannotConnect: self.init(connection, .red, "Can't connect to", "can't connect", "Can't connect")
        }
    }

    private init(_ connection: ChannelCatalogStore.Connection, _ dot: Color, _ verb: String,
                 _ accessibilityValue: String, _ word: String) {
        self.connection = connection
        self.dot = dot
        self.verb = verb
        self.accessibilityValue = accessibilityValue
        self.word = word
    }

    /// Can't connect, then reconnecting, then the first load, then connected.
    fileprivate var severity: Int {
        switch connection {
        case .cannotConnect: 3
        case .reconnecting: 2
        case .connecting: 1
        case .connected: 0
        }
    }
}

extension SidebarFooter {
    /// How the Mac footer's status line counts the servers and sums up their health.
    public struct Summary: Equatable {
        public let count: Int
        /// The least healthy server's status, which never spins, since each header shows its own load.
        public let footer: SidebarFooter
        /// The least healthy server's readable failure, while it has one.
        public let failure: String?
        /// The help's first line, which VoiceOver reads too: the least healthy server, or with every
        /// server connected, the only one's name or how many there are.
        public let status: String

        /// The servers in Settings' order, where the first of the least healthy wins.
        public init(servers: [(name: String, footer: SidebarFooter, failure: String?)]) {
            let worst = servers.max { $0.footer.severity < $1.footer.severity }
            count = servers.count
            footer = worst?.footer ?? SidebarFooter(.connecting)
            // Every server connected names none.
            let server = worst?.footer.connection == .connected ? nil : worst?.name
            failure = server == nil ? nil : worst?.failure
            if let server {
                status = "\(footer.verb) \(server)"
            } else if count == 1, let only = servers.first {
                status = "Connected to \(only.name)"
            } else {
                status = "Connected to \(count) servers"
            }
        }

        @MainActor public init(catalogs: [ChannelCatalogStore]) {
            self.init(servers: catalogs.map {
                ($0.name, SidebarFooter($0.connection), $0.phase.message)
            })
        }

        /// What the status line shows, which never names a host.
        public var title: String { count == 1 ? "1 server" : "\(count) servers" }
    }
}
