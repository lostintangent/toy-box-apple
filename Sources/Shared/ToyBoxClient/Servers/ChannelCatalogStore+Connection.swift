import Foundation

extension ChannelCatalogStore {
    /// How a server's connection reads to the person. A failure keeps the channels already loaded
    /// while it retries, so it's reconnecting, unless nothing has loaded yet or the server refused
    /// this app's sign-in, which never looks temporary.
    public enum Connection: Equatable, Sendable {
        case connecting, connected, reconnecting, cannotConnect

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
    }

    public var connection: Connection { Connection(phase: phase, isLoaded: isLoaded) }
}
