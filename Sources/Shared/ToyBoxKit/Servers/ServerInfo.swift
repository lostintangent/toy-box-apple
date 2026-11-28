import Foundation

/// The release a server runs, and the one it has installed.
public struct ServerRelease: Codable, Equatable, Sendable {
    /// The release the server runs.
    public var version: String
    /// The installed release, which a restart starts. Nil when the server runs from source, so it
    /// has nothing to update or restart into.
    public var installedVersion: String?

    public init(version: String, installedVersion: String?) {
        self.version = version
        self.installedVersion = installedVersion
    }

    /// The server can check for a newer release and restart, because it runs an installed one.
    public var isUpdatable: Bool { installedVersion != nil }

    /// A restart would start a different release. It reads the installed release, so it holds on
    /// every device, whichever one ran the update.
    public var isRestartPending: Bool {
        guard let installedVersion else { return false }
        return installedVersion != version
    }
}

/// What `GET /api/v1/server` answers: the server's identity, name, accent, releases and peers.
public struct ServerInfo: Codable, Equatable, Sendable {
    /// An identity the server makes once and keeps, whatever address reaches it.
    public var id: String
    /// The name every device and lead sees.
    public var name: String
    /// The server's accent, `#` and six hex digits.
    public var accentColor: String
    public var release: ServerRelease
    /// The origins of the owner's other online Macs on their tailnet, sorted. Each may not run Toy Box.
    public var peers: [String]

    public init(id: String, name: String, accentColor: String, release: ServerRelease, peers: [String]) {
        self.id = id
        self.name = name
        self.accentColor = accentColor
        self.release = release
        self.peers = peers
    }

    private enum CodingKeys: String, CodingKey { case id, name, accentColor, peers }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        accentColor = try container.decode(String.self, forKey: .accentColor)
        release = try ServerRelease(from: decoder)
        peers = try container.decode([String].self, forKey: .peers)
    }

    public func encode(to encoder: any Encoder) throws {
        try release.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(accentColor, forKey: .accentColor)
        try container.encode(peers, forKey: .peers)
    }
}
