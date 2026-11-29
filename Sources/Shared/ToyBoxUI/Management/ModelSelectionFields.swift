import ToyBoxClient
import ToyBoxKit
import SwiftUI

/// The model section of a management sheet: the model, its Reasoning and Context options when the
/// chosen model offers them, any rows the sheet adds, and a footer that explains the catalog. A lead
/// and an agent choose the same way, since every agent carries its own model.
public struct ModelSelectionFields<ExtraRows: View>: View {
    @Binding var model: ModelConfiguration?
    let api: ChannelAPI
    let provider: String?
    let title: String
    let memberScope: (channelId: String, agentId: String)?
    let help: [String]
    let extraRows: ExtraRows
    @ViewState private var catalog: ModelCatalog?
    @ViewState private var isLoading = true
    @ViewState private var error: (any Error)?
    @ViewState private var hasRequestedCatalog = false
    /// The model being edited, or nil for a new channel or agent.
    @ViewState private var initialModel: ModelConfiguration?

    /// `memberScope` names the agent being edited, whose picker is limited to its provider.
    public init(model: Binding<ModelConfiguration?>, openingModel: ModelConfiguration?,
         api: ChannelAPI, provider: String?,
         title: String = "Model", memberScope: (channelId: String, agentId: String)? = nil,
         help: [String] = [], @ViewBuilder extraRows: () -> ExtraRows) {
        _model = model
        _initialModel = ViewState(initialValue: openingModel)
        self.api = api
        self.provider = provider
        self.title = title
        self.memberScope = memberScope
        self.help = help
        self.extraRows = extraRows()
    }

    private var selectionPolicy: ChannelModelSelection {
        ChannelModelSelection(model: model, catalog: catalog, provider: provider)
    }
    var selection: Binding<String> {
        Binding {
            selectionPolicy.key
        } set: { key in
            let selected = selectionPolicy.selecting(key)
            if model != selected { model = selected }
        }
    }
    private var footerHelp: [String] {
        var lines: [String] = []
        if let error {
            lines.append(Self.catalogErrorPresentation(error, memberScoped: memberScope != nil).message)
        } else if catalog != nil, selectionPolicy.choices.isEmpty {
            lines.append("No models are available for this provider.")
        }
        return lines + help
    }

    public var body: some View {
        Section {
            if isLoading {
                LabeledContent(title) {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading models")
                }
            } else if let error {
                let failure = Self.catalogErrorPresentation(error, memberScoped: memberScope != nil)
                LabeledContent(title) {
                    HStack(spacing: 8) {
                        // The current model stays shown without a catalog.
                        if selectionPolicy.retainedModel != nil {
                            picker.labelsHidden().fixedSize()
                        }
                        if selectionPolicy.retainedModel == nil || !failure.canRetry {
                            Text(failure.title)
                                #if os(iOS)
                                .foregroundStyle(ChannelInk.secondary)
                                #else
                                .foregroundStyle(.secondary)
                                #endif
                        }
                        if failure.canRetry {
                            Button {
                                Task { await load() }
                            } label: {
                                Text("Retry")
                                    #if os(iOS)
                                    .foregroundStyle(Color.primary)
                                    #endif
                            }
                            .controlSize(.small)
                        }
                    }
                }
            } else {
                picker.disabled(!selectionPolicy.isEnabled)
                if let selected = selectionPolicy.selected {
                    optionPicker("Reasoning", key: "reasoningEffort",
                                 choices: ModelOptionChoice.reasoning(
                                    selected.supportedReasoningEfforts ?? [],
                                    current: model?.options["reasoningEffort"]?.string),
                                 resolvedValue: selected.resolvedReasoningEffort(
                                    requested: model?.options["reasoningEffort"]?.string))
                    optionPicker("Context", key: "contextTier",
                                 choices: ModelOptionChoice.context(
                                    selected.supportedContextTiers ?? [],
                                    current: model?.options["contextTier"]?.string),
                                 resolvedValue: selected.resolvedContextTier(
                                    requested: model?.options["contextTier"]?.string))
                }
            }
            extraRows
        } footer: {
            if !footerHelp.isEmpty {
                ManagementFooter(help: footerHelp)
            }
        }
        .task {
            // A Section may hand its modifiers to each row, so only the first appearance loads.
            guard !hasRequestedCatalog else { return }
            hasRequestedCatalog = true
            await load()
        }
    }

    private var picker: some View {
        Picker(title, selection: selection) {
            if let retainedModel = selectionPolicy.retainedModel {
                Text(error == nil ? "\(retainedModel.name) (current, unavailable)" : "\(retainedModel.name) (current)")
                    .tag("\(retainedModel.provider)/\(retainedModel.name)")
            } else if selectionPolicy.shown == nil {
                Text("Choose a Model").tag("")
            }
            ForEach(selectionPolicy.choices, id: \.selfKey) { choice in
                Text(choice.label).tag(choice.selfKey)
            }
        }
    }

    func optionSelection(key: String, resolvedValue: String?) -> Binding<String> {
        func displayedValue() -> String {
            // An unsupported stored value stays selected in its retained current row.
            if let stored = model?.options[key]?.string, !stored.isEmpty { return stored }
            return resolvedValue ?? ""
        }
        return Binding(get: displayedValue, set: { value in
            if value != displayedValue(), let next = selectionPolicy.setting(option: key, to: value) { model = next }
        })
    }

    @ViewBuilder
    private func optionPicker(_ label: String, key: String, choices: [ModelOptionChoice],
                              resolvedValue: String?) -> some View {
        if !choices.isEmpty {
            Picker(label, selection: optionSelection(key: key, resolvedValue: resolvedValue)) {
                ForEach(choices) { Text($0.label).tag($0.id) }
            }
        }
    }

    private func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        // A new channel's model, chosen on another server, waits for this server's models, and
        // stays only if they offer it.
        let carried = initialModel != nil ? nil : model
        if carried != nil { model = nil }
        do {
            let result = try await api.models(for: memberScope)
            catalog = result
            if let carried, ChannelModelSelection(model: carried, catalog: result, provider: provider).selected != nil {
                model = carried
            }
            // A new channel or agent opens on the default and sends it. An agent an older server
            // saved without a model only shows its default, so Save sends a model once you pick one.
            if memberScope == nil, let defaultModel = selectionPolicy.defaultModel {
                model = defaultModel
            }
        } catch {
            self.error = error
        }
    }

    static func catalogErrorPresentation(_ error: any Error, memberScoped: Bool)
        -> (title: String, message: String, canRetry: Bool) {
        if case ChannelAPIError.http(status: 404, message: _) = error {
            let message = memberScoped
                ? "Models aren't available. \(error.localizedDescription)"
                : "Models aren't available on this server."
            return ("Not Available", message, false)
        }
        return ("Couldn't Load", "Models could not be loaded. \(error.localizedDescription)", true)
    }
}

extension ModelSelectionFields where ExtraRows == EmptyView {
    public init(model: Binding<ModelConfiguration?>, openingModel: ModelConfiguration?,
         api: ChannelAPI, provider: String?,
         title: String = "Model", memberScope: (channelId: String, agentId: String)? = nil,
         help: [String] = []) {
        self.init(model: model, openingModel: openingModel, api: api, provider: provider,
                  title: title, memberScope: memberScope, help: help) { EmptyView() }
    }
}

private extension ProviderModel {
    var selfKey: String { "\(provider)/\(id)" }
}

struct ModelOptionChoice: Equatable, Identifiable {
    let id: String
    let label: String

    static func reasoning(_ values: [String], current: String?) -> [Self] {
        retaining(current, in: values.map { .init(id: $0, label: ModelConfiguration.reasoningLabel($0)) })
    }

    static func context(_ tiers: [ProviderModel.ContextTier], current: String?) -> [Self] {
        retaining(current, in: tiers.map { tier in
            let label = tier.tokenWindow.map {
                $0.formatted(.number.notation(.compactName).precision(.fractionLength(0...2))
                    .locale(Locale(identifier: "en_US")))
            } ?? ModelConfiguration.reasoningLabel(tier.name)
            return .init(id: tier.name, label: label)
        })
    }

    private static func retaining(_ current: String?, in choices: [Self]) -> [Self] {
        guard !choices.isEmpty, let current, !current.isEmpty,
              !choices.contains(where: { $0.id == current }) else { return choices }
        return [.init(id: current, label: "\(current) (current)")] + choices
    }
}
