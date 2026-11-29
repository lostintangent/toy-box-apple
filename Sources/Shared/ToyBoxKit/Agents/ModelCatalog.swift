import Foundation

public struct ProviderModel: Codable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var provider: String
    public var providerName: String?
    public var supportedReasoningEfforts: [String]?
    public var defaultReasoningEffort: String?
    public var supportedContextTiers: [ContextTier]?

    public struct ContextTier: Codable, Sendable {
        public var name: String
        public var tokenWindow: Int?

        /// Edit Agent's word for it: its window, such as "200K" or "1M", or its name when the window
        /// is unknown.
        public var label: String {
            tokenWindow.map {
                $0.formatted(.number.notation(.compactName).precision(.fractionLength(0...2))
                    .locale(Locale(identifier: "en_US")))
            } ?? ModelConfiguration.reasoningLabel(name)
        }
    }

    public var configuration: ModelConfiguration { .init(provider: provider, name: id) }

    /// How a model picker names it, such as "Claude Opus 5.5 · GitHub Copilot".
    public var label: String { "\(name) · \(providerName ?? provider)" }

    public func resolvedReasoningEffort(requested: String?) -> String? {
        let supported = supportedReasoningEfforts ?? []
        if let requested, !requested.isEmpty, supported.contains(requested) { return requested }
        return defaultReasoningEffort ?? supported.first
    }

    public func resolvedContextTier(requested: String?) -> String? {
        let supported = supportedContextTiers ?? []
        return supported.first { $0.name == requested }?.name ?? supported.first?.name
    }
}

public struct ModelCatalog: Codable, Sendable {
    public var models: [ProviderModel]
    public var defaultModel: ModelConfiguration?
    public var provider: String?
}

/// A model picker's rules, the same for a lead and an agent.
public struct ChannelModelSelection: Sendable {
    public let model: ModelConfiguration?
    private let catalog: ModelCatalog?
    private let provider: String?

    public init(model: ModelConfiguration?, catalog: ModelCatalog? = nil, provider: String? = nil) {
        self.model = model
        self.catalog = catalog
        self.provider = provider
    }

    public var choices: [ProviderModel] {
        let constraint = catalog?.provider ?? provider
        return (catalog?.models ?? []).filter { constraint == nil || $0.provider == constraint }
    }

    public var isEnabled: Bool { !choices.isEmpty }
    public var key: String { model.map { "\($0.provider)/\($0.name)" } ?? "" }

    public var selected: ProviderModel? {
        choices.first { $0.provider == model?.provider && $0.id == model?.name }
    }

    public var retainedModel: ModelConfiguration? {
        guard let model, !choices.contains(where: { $0.provider == model.provider && $0.id == model.name })
        else { return nil }
        return model
    }

    /// The model a picked key names. A key it doesn't offer keeps the model, so nothing clears it.
    public func selecting(_ key: String) -> ModelConfiguration? {
        if let retainedModel, key == "\(retainedModel.provider)/\(retainedModel.name)" { return retainedModel }
        if let choice = choices.first(where: { "\($0.provider)/\($0.id)" == key }) {
            return model?.provider == choice.provider && model?.name == choice.id ? model : choice.configuration
        }
        return model
    }

    public var defaultModel: ModelConfiguration? {
        guard model == nil, let catalog, let candidate = catalog.defaultModel,
              catalog.models.contains(where: { $0.id == candidate.name && $0.provider == candidate.provider }),
              provider == nil || candidate.provider == provider else { return nil }
        return candidate
    }
}
