import ToyBoxKit
import Foundation
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

struct ManagementFormTests {
    private let model = ModelConfiguration(provider: "test", name: "test")

    private func sentBody(_ submit: (ChannelAPI) async throws -> Void) async throws -> JSONValue {
        let channel = testState().channel
        let mock = MockTransport { request, _ in
            request.url?.path.contains("/members") == true
                ? try .json(ChannelAgent(id: "ada", name: "Ada")) : try .json(channel)
        }
        try await submit(try mock.api())
        #expect(mock.requests.count == 1)
        return try JSONDecoder().decode(JSONValue.self, from: requestBody(try #require(mock.requests.first)))
    }

    @Test(arguments: ["", "  ", "  A purpose  "])
    func aNewChannelSendsTrimmedValuesAndOmitsWhatsEmpty(purpose: String) async throws {
        var form = ChannelForm()
        form.name = "  Discussion  "
        form.purpose = purpose
        form.model = model
        let body = try await sentBody { _ = try await form.submit(to: $0) }
        var expected: [String: JSONValue] = [
            "name": .string("Discussion"),
            "model": .object(["provider": .string("test"), "name": .string("test")])
        ]
        let trimmed = purpose.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { expected["purpose"] = .string(trimmed) }
        #expect(body == .object(expected))
    }

    @Test func anEditSendsOnlyWhatChangedAndClearsAnEmptiedPurpose() async throws {
        var form = ChannelForm(ChannelDetails(Channel(
            id: "test", name: "Discussion", purpose: "Keep", directory: "/srv/discussion",
            model: model, updatedAt: "2026-10-26T12:00:00Z")))
        #expect(!form.isSubmittable)
        form.purpose = "  "
        #expect(form.isSubmittable)
        let body = try await sentBody { _ = try await form.submit(to: $0) }
        #expect(body == .object(["purpose": .null]))
    }

    @Test func anAgentEditSendsOnlyItsChangedModel() async throws {
        var form = MemberForm(ChannelAgent(id: "ada", name: "Ada", role: "Builds", model: model))
        form.model = ModelConfiguration(provider: "claude", name: "sonnet")
        form.role = " Builds "
        let body = try await sentBody { _ = try await form.submit(to: $0, channelId: "test") }
        #expect(body == .object(["model": .object(["provider": .string("claude"), "name": .string("sonnet")])]))
        // An agent an older server saved without a model sends none until one is chosen.
        var older = MemberForm(ChannelAgent(id: "ada", name: "Ada"))
        older.name = "Ida"
        let renamed = try await sentBody { _ = try await older.submit(to: $0, channelId: "test") }
        #expect(renamed == .object(["name": .string("Ida")]))
    }
}
