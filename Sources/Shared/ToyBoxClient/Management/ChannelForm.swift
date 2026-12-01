import ToyBoxKit
import Foundation

/// What New Channel and Edit Channel hold while you type, and what they send.
public struct ChannelForm: Sendable {
    /// The channel being edited, or nil for a new one.
    public let channel: ChannelDetails?
    public var name: String
    public var purpose: String
    public var model: ModelConfiguration?

    public init(_ channel: ChannelDetails? = nil) {
        self.channel = channel
        name = channel?.name ?? ""
        purpose = channel?.purpose ?? ""
        model = channel?.model
    }

    private var nextName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nextPurpose: String { purpose.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var nameViolation: String? { Channel.nameError(nextName) }
    public var purposeViolation: String? { Channel.purposeError(nextPurpose) }

    /// An empty name or a missing lead model only disables saving, since the field's prompt and the
    /// model section already say why. An edit also needs a change.
    public var isSubmittable: Bool {
        guard !nextName.isEmpty, model != nil,
              nameViolation == nil, purposeViolation == nil else { return false }
        return channel == nil || edit != nil
    }

    /// Only what Edit Channel changed, or nil for a new channel or an unchanged one.
    public var edit: EditChannelInput? {
        guard let channel else { return nil }
        let edit = EditChannelInput(
            name: nextName == channel.name ? nil : nextName,
            purpose: nextPurpose == (channel.purpose ?? "") ? nil : nextPurpose.isEmpty ? .clear : .set(nextPurpose),
            model: model == channel.model ? nil : model)
        return edit.name == nil && edit.purpose == nil && edit.model == nil ? nil : edit
    }

    /// Creates the channel with no working directory, since the app may run on another machine than
    /// its server, so the lead sets the folder.
    public func create(on api: ChannelAPI) async throws -> Channel {
        guard let model else { throw ChannelAPIError.invalidMessage("Choose a lead model.") }
        return try await api.createChannel(.init(
            name: nextName, purpose: nextPurpose.isEmpty ? nil : nextPurpose, model: model))
    }
}
