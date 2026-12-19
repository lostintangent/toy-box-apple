/// What an empty reply field says, the same in every one: the inbox's card, popover, page and menu
/// bar, both channel composers and Quick Send.
public struct ComposerPrompt: Equatable, Sendable {
    /// "Reply to" the lead while the channel asks you something, else "Message the team".
    public let text: String
    /// What it drops to where it doesn't fit.
    public let short: String

    /// The prompt while the channel is `asking` you something, counting the outbox's answers, naming
    /// its `lead`, or "Lead" before the catalog names one.
    public init(asking: Bool, lead: String?) {
        text = asking ? "Reply to \(lead ?? "Lead")" : "Message the team"
        short = asking ? "Reply" : "Message"
    }
}
