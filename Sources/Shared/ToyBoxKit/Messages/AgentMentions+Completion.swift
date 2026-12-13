import Foundation

extension AgentMentions {
    public struct Query: Equatable, Sendable {
        public let text: String
        public let range: NSRange

        private static let expression = try! NSRegularExpression(pattern: "(?:^|[^a-zA-Z0-9-])@([a-zA-Z0-9-]*)\\z")

        public static func match(text: String, selection: NSRange) -> Query? {
            guard selection.length == 0, selection.location >= 0, selection.location <= text.utf16.count else { return nil }
            let prefix = (text as NSString).substring(to: selection.location)
            guard let match = expression.firstMatch(in: prefix, range: NSRange(location: 0, length: prefix.utf16.count))
            else { return nil }
            let queryRange = match.range(at: 1)
            return .init(text: (prefix as NSString).substring(with: queryRange).lowercased(),
                         range: NSRange(location: queryRange.location - 1, length: queryRange.length + 1))
        }
    }

    public struct Choice: Equatable, Identifiable, Sendable {
        private enum Kind: Equatable, Sendable {
            case everyone
            case lead(ChannelAgent)
            case member(ChannelAgent)
            case create
        }

        public let id: String
        public let name: String
        public let detail: String
        public let handle: String
        private let kind: Kind

        public var agent: ChannelAgent? {
            switch kind {
            case .lead(let agent), .member(let agent): agent
            case .everyone, .create: nil
            }
        }
        public var isCreate: Bool { kind == .create }
        public var isMember: Bool {
            if case .member = kind { true } else { false }
        }

        /// The lead and members in team order, then Everyone, which is rarely the one you want, then a new
        /// agent for a handle nobody has. The web lists Everyone first.
        public static func choices(matching query: String, among agents: [ChannelAgent], allowsCreation: Bool = true) -> [Self] {
            var items: [Self] = []
            for agent in agents.teamOrder where agent.deleted != true && agent.matches(mentionQuery: query) {
                items.append(.init(id: agent.id, name: agent.name, detail: agent.role ?? "Onboarding",
                                   handle: "@\(agent.handle)",
                                   kind: agent.id == agents.first?.id ? .lead(agent) : .member(agent)))
            }
            if query.isEmpty || "everyone".contains(query) {
                items.append(.init(id: "everyone", name: "Everyone", detail: "Notify everyone in the channel",
                                   handle: "@everyone", kind: .everyone))
            }
            let words = query.split(separator: "-")
            if allowsCreation, !words.isEmpty && !items.contains(where: { $0.handle == "@\(query)" }) {
                let name = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
                items.append(.init(id: "create-\(query)", name: name, detail: "Creates and starts a new agent",
                                   handle: "@\(query)", kind: .create))
            }
            return items
        }
    }
}
