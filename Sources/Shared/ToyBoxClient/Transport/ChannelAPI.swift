import ToyBoxKit
import Foundation

public enum ChannelAPIError: Error, Equatable, LocalizedError, Sendable {
    /// An address that can't be a Toy Box server, saying what to fix, in both apps' words.
    case invalidServerURL(String)
    case invalidResponse
    /// A failed response, with the server's own words when it gave them.
    case http(status: Int, message: String?)
    case invalidMessage(String)
    case disconnected
    case streamEnded
    case heartbeatTimeout
    case invalidEvent(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL(let message): message
        case .invalidResponse: "The server returned an invalid response."
        case .http(let status, let message):
            message ?? "\(HTTPURLResponse.localizedString(forStatusCode: status)) (HTTP \(status))"
        case .invalidMessage(let message): message
        case .disconnected: "The channel isn't connected."
        case .streamEnded: "The channel connection ended. Reconnecting."
        case .heartbeatTimeout: "The server stopped responding. Reconnecting."
        case .invalidEvent(let kind): "The server returned an invalid \(kind) event."
        }
    }
}

public struct ChannelHistoryPage: Codable, Sendable {
    public var revision: Int
    public var messages: [ChannelMessage]
}

public struct CreateChannelInput: Encodable, Sendable {
    public var name: String
    public var purpose: String?
    public var model: ModelConfiguration

    public init(name: String, purpose: String? = nil, model: ModelConfiguration) {
        self.name = name
        self.purpose = purpose
        self.model = model
    }
}

public enum FieldChange<Value: Encodable & Sendable>: Encodable, Sendable {
    case set(Value)
    case clear

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .set(let value): try container.encode(value)
        case .clear: try container.encodeNil()
        }
    }

    /// The field's value after the change.
    var value: Value? {
        switch self {
        case .set(let value): value
        case .clear: nil
        }
    }
}

public struct EditChannelInput: Encodable, Sendable {
    public var name: String?
    public var purpose: FieldChange<String>?
    public var model: ModelConfiguration?
    /// Files the channel within its server, or clears its group.
    public var group: FieldChange<Channel.Group>?

    public init(name: String? = nil, purpose: FieldChange<String>? = nil,
                model: ModelConfiguration? = nil, group: FieldChange<Channel.Group>? = nil) {
        self.name = name
        self.purpose = purpose
        self.model = model
        self.group = group
    }
}

extension Channel {
    /// The channel as `edit` leaves it.
    func applying(_ edit: EditChannelInput) -> Channel {
        var channel = self
        if let name = edit.name { channel.name = name }
        if let purpose = edit.purpose { channel.purpose = purpose.value }
        if let model = edit.model { channel.model = model }
        if let group = edit.group { channel.group = group.value }
        return channel
    }
}

public struct CreateMemberInput: Encodable, Sendable {
    public var name: String
    public var role: String?
    public var model: ModelConfiguration?

    public init(name: String, role: String? = nil, model: ModelConfiguration? = nil) {
        self.name = name
        self.role = role
        self.model = model
    }
}

/// Every member carries a model, so an edit can change it but never clear it.
public struct EditMemberInput: Encodable, Sendable {
    public var name: String?
    public var role: String?
    public var model: ModelConfiguration?

    public init(name: String? = nil, role: String? = nil, model: ModelConfiguration? = nil) {
        self.name = name
        self.role = role
        self.model = model
    }
}

public struct ChannelAPI: Sendable {
    public let baseURL: URL
    let session: URLSession

    /// Streams stay open, so they share a session of their own that allows many connections to a
    /// server. On `URLSession.shared`, which allows six, six open streams would hold every other
    /// request until one closed. A session the caller supplies, as tests do, carries both.
    package var streamSession: URLSession { session === URLSession.shared ? Self.streams : session }

    private static let streams: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 64
        return URLSession(configuration: configuration)
    }()

    public init(baseURL: URL, session: URLSession = .shared) throws {
        guard ["http", "https"].contains(baseURL.scheme?.lowercased() ?? "") else {
            throw ChannelAPIError.invalidServerURL("Use HTTP or HTTPS for your Toy Box server.")
        }
        guard baseURL.host?.isEmpty == false else {
            throw ChannelAPIError.invalidServerURL("Include your server's hostname or IP address.")
        }
        guard baseURL.user == nil, baseURL.password == nil else {
            throw ChannelAPIError.invalidServerURL("Remove usernames and passwords from the server URL.")
        }
        guard baseURL.query == nil, baseURL.fragment == nil else {
            throw ChannelAPIError.invalidServerURL("Use the server's base URL without a query or fragment.")
        }
        self.baseURL = baseURL
        self.session = session
    }

    /// A server at an address as someone typed it, where one without a scheme is HTTPS.
    public init(serverURL: String, session: URLSession = .shared) throws {
        guard let url = URLComponents(serverAddress: serverURL)?.url else {
            throw ChannelAPIError.invalidServerURL("Enter an HTTP or HTTPS server URL.")
        }
        try self.init(baseURL: url, session: session)
    }

    /// A host as this device's own names compare it: lowercased, without brackets or a trailing dot.
    /// Nil when nothing's left.
    public static func trimmedHost(_ host: String) -> String? {
        let trimmed = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether a host names this Mac or phone itself: localhost, ::1 or an IPv4 address in 127.0.0.0/8.
    public static func isLoopback(host: String) -> Bool {
        let host = trimmedHost(host) ?? ""
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets[0] == "127"
            && octets.allSatisfy { $0.utf8.allSatisfy { (48...57).contains($0) } && UInt8($0) != nil }
    }

    private static let unreserved = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    public func endpoint(_ components: [String], query: [URLQueryItem] = [], scheme: String? = nil) -> URL {
        var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        parts.scheme = scheme ?? parts.scheme
        let suffix = components.map { $0.addingPercentEncoding(withAllowedCharacters: Self.unreserved)! }
            .joined(separator: "/")
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        parts.percentEncodedPath += "/" + suffix
        parts.queryItems = query.isEmpty ? nil : query
        return parts.url!
    }

    public func channelURL(channelID: String, files: [WorkspaceFile] = []) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let data = try? JSONEncoder().encode([channelID]),
              let value = String(data: data, encoding: .utf8) else { return nil }
        components.queryItems = [URLQueryItem(name: "channels", value: value)]
        if !files.isEmpty {
            guard let data = try? JSONEncoder().encode(files),
                  let value = String(data: data, encoding: .utf8) else { return nil }
            components.queryItems?.append(URLQueryItem(name: "files", value: value))
        }
        return components.url
    }

    /// A server-relative address resolves under the server's base path, never the host root.
    public func resourceURL(_ address: String) -> URL? {
        if let url = URL(string: address), url.scheme != nil {
            return ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? url : nil
        }
        guard !address.hasPrefix("//"), !address.hasPrefix("/\\") else { return nil }
        let root = baseURL.absoluteString.hasSuffix("/") ? baseURL : baseURL.appendingPathComponent("")
        return URL(string: String(address.drop(while: { $0 == "/" })), relativeTo: root)?.absoluteURL
    }

    /// A file the server serves, like an artifact or an image beside it, at `url` from `resourceURL(_:)`.
    public func resource(at url: URL, timeout: TimeInterval? = nil) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if let timeout { request.timeoutInterval = timeout }
        return try await data(for: request)
    }

    public func catalog() async throws -> ChannelCatalog {
        try await get(["api", "v1", "channels"])
    }

    public func models() async throws -> ModelCatalog {
        try await get(["api", "v1", "models"])
    }

    /// Every provider Toy Box supports, in Settings order.
    public func providers() async throws -> [ModelProvider] {
        let list: ModelProviderList = try await get(["api", "v1", "providers"])
        return list.providers
    }

    /// The signed-in account's plan and limits, or `nil` for an account on an API key.
    public func providerSubscription(id: String) async throws -> ModelProviderSubscription? {
        try await get(["api", "v1", "providers", id, "subscription"])
    }

    /// Installs whatever is newer for one provider, sent once and never retried. The server says
    /// nothing until its CLI finishes, so this waits up to `updateTimeout`. A refusal or failure
    /// throws with the server's words.
    public func updateProvider(id: String) async throws -> ModelProviderUpdate {
        var request = URLRequest(url: endpoint(["api", "v1", "providers", id, "update"]),
                                 timeoutInterval: Self.updateTimeout)
        request.httpMethod = "POST"
        return try await JSONDecoder().decode(ModelProviderUpdate.self, from: data(for: request))
    }

    public func screens() async throws -> ScreenList {
        try await get(["api", "v1", "screens"])
    }

    /// A screen's JPEG thumbnail.
    public func screenThumbnail(id: String) async throws -> Data {
        try await data(for: URLRequest(url: endpoint(["api", "v1", "screens", id, "thumbnail"]),
                                       cachePolicy: .reloadIgnoringLocalCacheData))
    }

    /// A socket that streams a screen's frames, sized to fit its viewer's pixels.
    public func screenSocket(id: String, size: CGSize) -> URLSessionWebSocketTask {
        socket(["service": "screens", "screen": id, "width": String(Int(size.width.rounded())),
                "height": String(Int(size.height.rounded()))])
    }

    /// The server's terminal socket, which Thrush opens with the shell's ID and grid added to its query.
    package var terminalSocketURL: URL { endpoint(["socket"], query: [URLQueryItem(name: "service", value: "terminal")]) }

    /// A socket on the server's `/socket` route. One message, a large display's full frame, can pass
    /// URLSession's 1 MiB limit.
    private func socket(_ query: KeyValuePairs<String, String>) -> URLSessionWebSocketTask {
        let scheme = baseURL.scheme?.lowercased() == "https" ? "wss" : "ws"
        let items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let socket = streamSession.webSocketTask(with: endpoint(["socket"], query: items, scheme: scheme))
        socket.maximumMessageSize = 16 << 20
        return socket
    }

    @discardableResult
    public func register(registrationID: String, _ input: PushRegistration) async throws -> Bool {
        let (_, response) = try await response(for: commandRequest("PUT", ["api", "v1", "push", registrationID], body: input))
        guard response.statusCode == 201 || response.statusCode == 204 else { throw ChannelAPIError.invalidResponse }
        return response.statusCode == 201
    }

    public func unregister(registrationID: String) async throws {
        try await noContent("DELETE", ["api", "v1", "push", registrationID])
    }

    public func subscribe(topic: String, registrationID: String, _ input: PushSubscription) async throws {
        try await noContent("PUT", ["api", "v1", "push", registrationID, "topics", topic], body: input)
    }

    public func unsubscribe(topic: String, registrationID: String) async throws {
        try await noContent("DELETE", ["api", "v1", "push", registrationID, "topics", topic])
    }

    public func memberModels(channelId: String, agentId: String) async throws -> ModelCatalog {
        try await get(channelPath(channelId) + ["members", agentId, "models"])
    }

    public func history(channelId: String, before: Int) async throws -> ChannelHistoryPage {
        guard before > 0 else { throw ChannelAPIError.invalidMessage("History requires a positive sequence.") }
        return try await get(channelPath(channelId) + ["messages"],
                             query: [.init(name: "before", value: String(before))])
    }

    public func post(channelId: String, id: String = UUID().uuidString, content: String,
                     attachments: [ChannelAttachment] = []) async throws -> ChannelMessage {
        let request = try messageRequest(channelId: channelId, id: id, content: content, attachments: attachments)
        return try await JSONDecoder().decode(ChannelMessage.self, from: data(for: request))
    }

    /// The POST that sends a message, so the outbox can read its answer itself.
    func messageRequest(channelId: String, id: String, content: String,
                        attachments: [ChannelAttachment]) throws -> URLRequest {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else {
            throw ChannelAPIError.invalidMessage("A message or attachment is required.")
        }
        guard trimmed.utf16.count <= ChannelMessage.maxLength else {
            throw ChannelAPIError.invalidMessage("Messages are limited to 12,000 characters.")
        }
        let body = PostInput(id: id, content: trimmed, attachments: attachments.isEmpty ? nil : attachments)
        return try commandRequest("POST", channelPath(channelId) + ["messages"], body: body)
    }

    /// The message a successful send returned, or nil when its body isn't one.
    static func sentMessage(in data: Data) -> ChannelMessage? {
        try? JSONDecoder().decode(ChannelMessage.self, from: data)
    }

    /// The error a failed response means, with the server's own message when it gives one.
    static func failure(status: Int, data: Data) -> ChannelAPIError {
        let words = (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.error
        return .http(status: status, message: words?.contains { !$0.isWhitespace } == true ? words : nil)
    }

    public func markRead(channelId: String, sequence: Int) async throws -> Int {
        guard sequence >= 0 else { throw ChannelAPIError.invalidMessage("Read sequence cannot be negative.") }
        let result: ReadResponse = try await command("POST", channelPath(channelId) + ["read"],
                                                     body: ReadInput(sequence: sequence))
        return result.seenThrough
    }

    /// Bookmarks or unbookmarks a message. Both are idempotent, so either succeeds when the message is
    /// already that way, and only a missing or system message is rejected, with 422.
    public func bookmark(channelId: String, sequence: Int, bookmarked: Bool) async throws {
        guard sequence > 0 else { throw ChannelAPIError.invalidMessage("Bookmarks require a positive sequence.") }
        try await noContent(bookmarked ? "PUT" : "DELETE", channelPath(channelId) + ["bookmarks", String(sequence)])
    }

    public func createChannel(_ input: CreateChannelInput) async throws -> Channel {
        try await command("POST", ["api", "v1", "channels"], body: input)
    }

    public func editChannel(id: String, changes: EditChannelInput) async throws -> Channel {
        try await command("PATCH", channelPath(id), body: changes)
    }

    public func deleteChannel(id: String) async throws {
        try await noContent("DELETE", channelPath(id))
    }

    public func createMember(channelId: String, input: CreateMemberInput) async throws -> ChannelAgent {
        try await command("POST", channelPath(channelId) + ["members"], body: input)
    }

    public func editMember(channelId: String, agentId: String,
                           changes: EditMemberInput) async throws -> ChannelAgent {
        try await command("PATCH", channelPath(channelId) + ["members", agentId], body: changes)
    }

    public func removeMember(channelId: String, agentId: String) async throws {
        try await noContent("DELETE", channelPath(channelId) + ["members", agentId])
    }

    public func runRoutine(channelId: String, routineId: String) async throws {
        try await noContent("POST", channelPath(channelId) + ["routines", routineId, "run"])
    }

    public func deleteRoutine(channelId: String, routineId: String) async throws {
        try await noContent("DELETE", channelPath(channelId) + ["routines", routineId])
    }

    public func removeArtifact(channelId: String, artifactId: String) async throws {
        try await noContent("DELETE", channelPath(channelId) + ["artifacts", artifactId])
    }

    /// The server: its identity, name, accent, releases and peers.
    /// `timeout` shortens how long a server that accepts but never answers is waited for, from
    /// URLSession's minute.
    public func server(timeout: TimeInterval? = nil) async throws -> ServerInfo {
        try await get(Self.serverPath, timeout: timeout)
    }

    /// Renames the server for every device and lead, and answers the server. An empty name gives it
    /// back its computer's name. A 422 is a refusal, with the server's words.
    public func renameServer(_ name: String) async throws -> ServerInfo {
        try await command("PATCH", Self.serverPath, body: RenameInput(name: name))
    }

    /// Installs whatever release is newer, then answers the server's releases. The server says
    /// nothing until the install finishes, so this waits up to `updateTimeout`.
    public func updateServer() async throws -> ServerRelease {
        var request = URLRequest(url: endpoint(Self.serverPath + ["update"]), timeoutInterval: Self.updateTimeout)
        request.httpMethod = "POST"
        return try await JSONDecoder().decode(ServerRelease.self, from: data(for: request))
    }

    /// Restarts the server onto its installed release. It answers before it shuts down, and every
    /// stream drops until it's back.
    public func restartServer() async throws {
        try await noContent("POST", Self.serverPath + ["restart"])
    }

    static let updateTimeout: TimeInterval = 300

    private static let serverPath = ["api", "v1", "server"]

    public func streamRequest(channelId: String, after: Int?, timeout: TimeInterval = 35) -> URLRequest {
        let query = after.map { [URLQueryItem(name: "after", value: String($0))] } ?? []
        var request = URLRequest(url: endpoint(channelPath(channelId), query: query),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    func channelPath(_ id: String) -> [String] { ["api", "v1", "channels", id] }

    private func get<Result: Decodable>(_ path: [String], query: [URLQueryItem] = [],
                                        timeout: TimeInterval? = nil) async throws -> Result {
        var request = URLRequest(url: endpoint(path, query: query), cachePolicy: .reloadIgnoringLocalCacheData)
        if let timeout { request.timeoutInterval = timeout }
        return try await JSONDecoder().decode(Result.self, from: data(for: request))
    }

    private func command<Body: Encodable, Result: Decodable>(
        _ method: String, _ path: [String], body: Body
    ) async throws -> Result {
        try await JSONDecoder().decode(Result.self, from: data(for: commandRequest(method, path, body: body)))
    }

    private func commandRequest<Body: Encodable>(
        _ method: String, _ path: [String], body: Body
    ) throws -> URLRequest {
        var request = URLRequest(url: endpoint(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func noContent<Body: Encodable>(_ method: String, _ path: [String], body: Body) async throws {
        _ = try await data(for: commandRequest(method, path, body: body))
    }

    private func noContent(_ method: String, _ path: [String]) async throws {
        var request = URLRequest(url: endpoint(path))
        request.httpMethod = method
        _ = try await data(for: request)
    }

    private func data(for request: URLRequest) async throws -> Data {
        try await response(for: request).0
    }

    private func response(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChannelAPIError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else {
            throw Self.failure(status: response.statusCode, data: data)
        }
        return (data, response)
    }
}

private struct RenameInput: Encodable { var name: String }
private struct PostInput: Encodable { var id: String; var content: String; var attachments: [ChannelAttachment]? }
private struct ReadInput: Encodable { var sequence: Int }
private struct ErrorResponse: Decodable { var error: String }
private struct ReadResponse: Decodable { var seenThrough: Int }
