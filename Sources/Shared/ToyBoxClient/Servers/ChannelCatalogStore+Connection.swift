import Foundation

extension ChannelCatalogStore {
    /// How a server's connection reads to the person. A failure keeps the channels already loaded
    /// while it retries, so it's reconnecting, unless nothing has loaded yet or the server refused
    /// this app's sign-in, which never looks temporary.
    public enum Connection: Comparable, Sendable {
        // From healthiest to least healthy, so a summary names the worst.
        case connected, connecting, reconnecting, cannotConnect

        public init(phase: ChannelCatalogPhase, isLoaded: Bool) {
            switch phase {
            case .connecting: self = .connecting
            case .connected: self = .connected
            case .failed(let error) where isLoaded && !Self.isRefusal(error): self = .reconnecting
            case .failed: self = .cannotConnect
            }
        }

        private static func isRefusal(_ error: any Error) -> Bool {
            guard case .http(let status, _)? = error as? ChannelAPIError else { return false }
            return status == 401 || status == 403
        }

        /// Precedes the server in its help, like "Reconnecting to Mac mini".
        public var verb: String { words.verb }
        public var accessibilityValue: String { words.accessibilityValue }
        /// What a server's Status row in Settings shows after its dot.
        public var word: String { words.word }
        public var isFailing: Bool { self >= .reconnecting }

        private var words: (verb: String, accessibilityValue: String, word: String) {
            switch self {
            case .connected: ("Connected to", "connected", "Connected")
            case .connecting: ("Connecting to", "connecting", "Connecting…")
            case .reconnecting: ("Reconnecting to", "reconnecting", "Reconnecting…")
            case .cannotConnect: ("Can't connect to", "can't connect", "Can't connect")
            }
        }

        /// How the Mac footer's status line counts the servers and sums up their health.
        public struct Summary: Equatable, Sendable {
            public let count: Int
            /// The least healthy server's connection, which never spins, since each header shows its own load.
            public let connection: Connection
            /// The least healthy server's readable failure, while it has one.
            public let failure: String?
            /// The help's first line, which VoiceOver reads too: the least healthy server, or with every
            /// server connected, the only one's name or how many there are.
            public let status: String

            /// The servers in Settings' order, where the first of the least healthy wins.
            public init(servers: [(name: String, connection: Connection, failure: String?)]) {
                let worst = servers.max { $0.connection < $1.connection }
                count = servers.count
                connection = worst?.connection ?? .connecting
                // Every server connected names none.
                let server = worst?.connection == .connected ? nil : worst?.name
                failure = server == nil ? nil : worst?.failure
                if let server {
                    status = "\(connection.verb) \(server)"
                } else if count == 1, let only = servers.first {
                    status = "Connected to \(only.name)"
                } else {
                    status = "Connected to \(count) servers"
                }
            }

            @MainActor public init(catalogs: [ChannelCatalogStore]) {
                self.init(servers: catalogs.map { ($0.name, $0.connection, $0.phase.message) })
            }

            /// What the status line shows, which never names a host.
            public var title: String { count == 1 ? "1 server" : "\(count) servers" }
        }
    }

    public var connection: Connection { Connection(phase: phase, isLoaded: isLoaded) }
}
