import Foundation
import Testing
@testable import ToyBoxKit

struct ModelSelectionTests {
    @Test func reasoningLabelNamesARequestedEffortAndIgnoresAnEmptyOne() {
        func label(_ effort: JSONValue?) -> String? {
            ModelConfiguration(provider: "copilot", name: "model",
                               options: effort.map { ["reasoningEffort": $0] } ?? [:]).reasoningLabel
        }
        #expect(label(.string("xhigh")) == "Extra High")
        #expect(label(.string("adaptive_reasoning")) == "Adaptive Reasoning")
        #expect(label(.string("")) == nil && label(nil) == nil && label(.bool(true)) == nil)
    }

    @Test func catalogDecodesDefaultReasoningAndContextWindows() throws {
        let model = try JSONDecoder().decode(ProviderModel.self, from: Data(#"""
            {"id":"model","name":"Model","provider":"copilot",
             "supportedReasoningEfforts":["low","medium","xhigh"],"defaultReasoningEffort":"medium",
             "supportedContextTiers":[{"name":"default","tokenWindow":200000},
                                      {"name":"long_context","tokenWindow":1000000}]}
            """#.utf8))
        #expect(model.defaultReasoningEffort == "medium")
        #expect(model.supportedContextTiers?.map(\.tokenWindow) == [200_000, 1_000_000])
    }

    @Test func reasoningResolvesTheSupportedRequestThenDeclaredDefaultThenFirstValue() {
        var model = ProviderModel(id: "model", name: "Model", provider: "copilot",
                                  supportedReasoningEfforts: ["low", "medium", "xhigh"],
                                  defaultReasoningEffort: "medium")
        #expect(model.resolvedReasoningEffort(requested: "xhigh") == "xhigh")
        #expect(model.resolvedReasoningEffort(requested: "unsupported") == "medium")
        #expect(model.resolvedReasoningEffort(requested: nil) == "medium")
        #expect(model.resolvedReasoningEffort(requested: "") == "medium")
        model.defaultReasoningEffort = nil
        #expect(model.resolvedReasoningEffort(requested: "unsupported") == "low")
        #expect(model.resolvedReasoningEffort(requested: nil) == "low")
        model.defaultReasoningEffort = "declared-default"
        #expect(model.resolvedReasoningEffort(requested: nil) == "declared-default")
        model.supportedReasoningEfforts = []
        #expect(model.resolvedReasoningEffort(requested: nil) == "declared-default")
        model.defaultReasoningEffort = nil
        #expect(model.resolvedReasoningEffort(requested: nil) == nil)
    }

    @Test func contextResolvesOnlyASupportedRequestOrTheFirstTier() {
        var model = ProviderModel(id: "model", name: "Model", provider: "copilot",
                                  supportedContextTiers: [
                                    .init(name: "default", tokenWindow: 200_000),
                                    .init(name: "long_context", tokenWindow: 1_000_000)
                                  ])
        #expect(model.resolvedContextTier(requested: "long_context") == "long_context")
        #expect(model.resolvedContextTier(requested: "unsupported") == "default")
        #expect(model.resolvedContextTier(requested: nil) == "default")
        #expect(model.resolvedContextTier(requested: "") == "default")
        model.supportedContextTiers?.reverse()
        #expect(model.resolvedContextTier(requested: nil) == "long_context")
        model.supportedContextTiers = nil
        #expect(model.resolvedContextTier(requested: "default") == nil)
    }

    @Test func aModelWithoutACatalogStaysAndNothingClearsIt() {
        let model = ModelConfiguration(provider: "copilot", name: "existing-model",
                                       options: ["reasoningEffort": .string("high")])
        let selection = ChannelModelSelection(model: model, provider: "copilot")
        #expect(!selection.isEnabled)
        #expect(selection.key == "copilot/existing-model")
        #expect(selection.retainedModel == model)
        #expect(selection.selecting("") == model)
        #expect(selection.selecting("copilot/existing-model") == model)
    }

    @Test func choosingTheSameAvailableModelKeepsEveryOption() {
        let model = ModelConfiguration(provider: "copilot", name: "first",
                                       options: ["contextTier": .string("long")])
        let selection = ChannelModelSelection(model: model, catalog: catalog())
        #expect(selection.selected?.id == "first")
        #expect(selection.retainedModel == nil)
        #expect(selection.selecting("copilot/first") == model)
        #expect(selection.selecting("copilot/second") == .init(provider: "copilot", name: "second"))
        #expect(selection.selecting("unknown/model") == model)
        #expect(selection.selecting("") == model)
    }

    @Test func catalogProviderTakesPrecedenceWithoutChangingDefaultEligibility() {
        var catalog = catalog()
        catalog.provider = "other"
        let selection = ChannelModelSelection(model: nil, catalog: catalog, provider: "copilot")
        #expect(selection.choices.map(\.provider) == ["other"])
        #expect(selection.defaultModel == catalog.defaultModel)
        #expect(ChannelModelSelection(model: nil, catalog: catalog, provider: "incompatible").defaultModel == nil)
        catalog.defaultModel = .init(provider: "copilot", name: "missing")
        #expect(ChannelModelSelection(model: nil, catalog: catalog).defaultModel == nil)
    }

    @Test func thePickerShowsTheDefaultUntilAModelIsChosenAndNeverReplacesOne() {
        let catalog = catalog()
        let opening = ChannelModelSelection(model: nil, catalog: catalog)
        #expect(opening.shown == catalog.defaultModel)
        #expect(opening.key == "copilot/first")
        #expect(opening.selected?.id == "first")
        #expect(opening.setting(option: "reasoningEffort", to: "high")
                == .init(provider: "copilot", name: "first", options: ["reasoningEffort": .string("high")]))
        let none = ChannelModelSelection(model: nil, catalog: catalog, provider: "incompatible")
        #expect(none.shown == nil && none.key == "" && none.setting(option: "reasoningEffort", to: "high") == nil)
        let unavailable = ModelConfiguration(provider: "copilot", name: "unavailable")
        let existing = ChannelModelSelection(model: unavailable, catalog: catalog)
        #expect(existing.defaultModel == nil && existing.shown == unavailable && existing.retainedModel == unavailable)
    }

    @Test func aModelIsNamedAsThePickerNamesItOrByItsIDs() {
        let catalog = ModelCatalog(models: [
            .init(id: "claude-opus-5.5", name: "Claude Opus 5.5", provider: "copilot", providerName: "GitHub Copilot"),
            .init(id: "gpt-5.5", name: "GPT-5.5", provider: "codex"),
        ])
        #expect(ModelConfiguration(provider: "copilot", name: "claude-opus-5.5").label(in: catalog)
                == "Claude Opus 5.5 · GitHub Copilot")
        #expect(catalog.models[0].label == "Claude Opus 5.5 · GitHub Copilot")
        #expect(ModelConfiguration(provider: "codex", name: "gpt-5.5").label(in: catalog) == "GPT-5.5 · codex")
        #expect(ModelConfiguration(provider: "codex", name: "retired").label(in: catalog) == "retired · codex")
        #expect(ModelConfiguration(provider: "copilot", name: "claude-opus-5.5").label(in: nil)
                == "claude-opus-5.5 · copilot")
    }

    private func catalog() -> ModelCatalog {
        .init(models: [
            .init(id: "first", name: "First", provider: "copilot"),
            .init(id: "second", name: "Second", provider: "copilot"),
            .init(id: "first", name: "Other First", provider: "other"),
        ], defaultModel: .init(provider: "copilot", name: "first"))
    }
}
