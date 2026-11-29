import Foundation

public struct ModelConfiguration: Codable, Equatable, Sendable {
    public var provider: String
    public var name: String
    public var options: [String: JSONValue]

    public init(provider: String, name: String, options: [String: JSONValue] = [:]) {
        self.provider = provider
        self.name = name
        self.options = options
    }

    public init(from decoder: any Decoder) throws {
        var object = try decoder.singleValueContainer().decode([String: JSONValue].self)
        guard let provider = object.removeValue(forKey: "provider")?.string,
              let name = object.removeValue(forKey: "name")?.string else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Model requires provider and name."))
        }
        self.init(provider: provider, name: name, options: object)
    }

    public func encode(to encoder: any Encoder) throws {
        var object = options
        object["provider"] = .string(provider)
        object["name"] = .string(name)
        var container = encoder.singleValueContainer()
        try container.encode(object)
    }
}

extension ModelConfiguration {
    /// The model and provider as Edit Agent's picker names them, such as "Claude Opus 5.5 · GitHub
    /// Copilot", or the raw IDs when `models` doesn't offer it.
    public func label(in models: [ProviderModel]) -> String {
        catalogModel(in: models)?.label ?? "\(name) · \(provider)"
    }

    /// The reasoning and context it sets, in Edit Agent's words, such as "High reasoning · 1M
    /// context", or nil when it sets neither.
    public func optionsLabel(in models: [ProviderModel]) -> String? {
        let tier = options["contextTier"]?.string.flatMap { name in
            name.isEmpty ? nil : catalogModel(in: models)?.supportedContextTiers?.first { $0.name == name }
                ?? ProviderModel.ContextTier(name: name)
        }
        let parts = [reasoningLabel.map { "\($0) reasoning" },
                     tier.map { $0.tokenWindow == nil ? $0.label : "\($0.label) context" }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func catalogModel(in models: [ProviderModel]) -> ProviderModel? {
        models.first { $0.provider == provider && $0.id == name }
    }

    /// The requested reasoning effort in Edit Agent's words, such as "Extra High", or nil when unset.
    public var reasoningLabel: String? {
        guard let effort = options["reasoningEffort"]?.string, !effort.isEmpty else { return nil }
        return Self.reasoningLabel(effort)
    }

    /// A reasoning effort or context tier name in Edit Agent's words.
    package static func reasoningLabel(_ value: String) -> String {
        let value = value.lowercased() == "xhigh" ? "Extra High" : value
        return value.split { $0.isWhitespace || $0 == "_" || $0 == "-" }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}
