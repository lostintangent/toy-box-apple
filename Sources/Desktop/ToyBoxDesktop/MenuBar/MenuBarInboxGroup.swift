import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// One channel in the menu bar's Inbox: its name and mark, its newest messages for you, each open
/// request with its choices, then Reply on the channel's own draft. A channel it empties while the
/// inbox is open says it's caught up until the next opening.
struct MenuBarInboxGroup: View {
    let group: Inbox.Group
    let showsServer: Bool
    let presentationID: UUID
    @Binding var replying: ChannelTarget?
    var isReplying: FocusState<Bool>.Binding
    /// Opens the channel, at a request when given one.
    let open: (Int?) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    static let limit = 3

    /// The newest messages, up to the limit, keeping every open request, since a request hidden behind
    /// More in the channel couldn't be answered here. They stay oldest first, as the inbox lists them.
    static func shown(_ messages: [ChannelMessage]) -> [ChannelMessage] {
        var room = max(limit - messages.count { $0.request == true }, 0)
        return messages.reversed().filter { message in
            guard message.request != true else { return true }
            room -= 1
            return room >= 0
        }.reversed()
    }

    var body: some View {
        let channel = group.channel, catalog = group.catalog
        let messages = catalog.unanswered(channel)
        let shown = Self.shown(messages)
        let open = messages.count { $0.request == true }
        let session = model.inboxSession(for: catalog.channel(id: channel.id))
        VStack(alignment: .leading, spacing: 6) {
            header(channel, isWaiting: open > 0)
            VStack(alignment: .leading, spacing: 10) {
                if shown.isEmpty {
                    Label("You’re caught up", systemImage: "checkmark.circle")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                ForEach(shown) { message in
                    item(message, open: open, session: session)
                }
                if shown.count < messages.count {
                    Button("More in the channel") { self.open(channel.requests.last?.sequence) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 14)
                }
                if open > 1 {
                    Label("\(open) requests are open, so a choice adds to your reply instead of sending.",
                          systemImage: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if replying == group.target {
                    ChannelInboxReply(session: session, prompt: "Reply to \(ChannelAgent(id: channel.id, in: group.agents).name)",
                                      isFocused: isReplying, engaged: {}, sent: { replying = nil })
                        .id("reply-\(group.target.identifier)")
                } else if !shown.isEmpty {
                    Button { reply() } label: {
                        Label("Reply", systemImage: "arrowshape.turn.up.left")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .frame(minHeight: 28)
                    .accessibilityLabel("Reply in \(channel.name)")
                }
            }
            // Messages line up with the channel's name, past its mark and the gap.
            .padding(.leading, 32)
        }
    }

    private func header(_ channel: Channel, isWaiting: Bool) -> some View {
        HStack(spacing: 8) {
            ChannelMark(channel.avatar, api: group.catalog.api, size: 24)
            Button { open(channel.requests.last?.sequence) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(channel.name).font(.system(size: 13, weight: .semibold))
                    if showsServer {
                        Text(group.catalog.name).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }
            .buttonStyle(.plain)
            .help("Open \(channel.name)")
            Spacer(minLength: 0)
            if isWaiting {
                Image(systemName: Channel.Attention.waiting.symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(Channel.Attention.waiting.color(in: colorScheme))
                    .accessibilityLabel("Needs your reply")
            } else if let count = channel.unreadCountLabel {
                ChannelUnreadCount(count, font: .system(size: 11, weight: .semibold), height: 16)
                    .accessibilityLabel(channel.unreadCountSpoken ?? count)
            }
            Button { open(channel.requests.last?.sequence) } label: {
                Image(systemName: "arrow.up.forward.app").frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Open \(channel.name)")
            .help("Open \(channel.name)")
        }
    }

    /// A request's bubble or an update's dot, then its words, with a member's name first, since the
    /// lead is the channel's usual voice.
    private func item(_ message: ChannelMessage, open: Int, session: ChannelComposerSession) -> some View {
        let isRequest = message.request == true
        let quote = ChannelRequestMessage(message: message, agents: group.agents).quote
        let sender = message.sender.agentId.flatMap { $0 == group.channel.id ? nil : $0 }
        let words = sender.map { "\(ChannelAgent(id: $0, in: group.agents).name): \(quote)" } ?? quote
        return HStack(alignment: .top, spacing: 6) {
            Group {
                if isRequest {
                    Image(systemName: Channel.Attention.waiting.symbol)
                        .font(.system(size: 10))
                        .foregroundStyle(Channel.Attention.waiting.color(in: colorScheme))
                } else {
                    Circle().fill(Channel.Attention.unread.color(in: colorScheme)).frame(width: 6, height: 6)
                }
            }
            .frame(width: 8, height: 17)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                if isRequest {
                    MenuBarInboxRequestText(quote: words, presentationID: presentationID)
                        .accessibilityLabel("Needs your reply: \(words)")
                    if let choices = TranscriptRequestChoices(
                        sequence: message.sequence, labels: message.suggestedReplies,
                        isConnected: group.catalog.phase.failure == nil,
                        sends: SuggestedReplies.choiceSends(openRequests: open)) {
                        // The group's own Reply opens the field, so the choices draw without one.
                        TranscriptRequestActions(
                            spacing: 6, sequence: message.sequence, choices: choices,
                            drafted: Set(message.suggestedReplies.filter(session.draft.holds(choice:))),
                            onChoose: { choose($0, answering: message, sends: choices.sends, session: session) })
                            .controlSize(.small)
                    }
                } else {
                    Text(words)
                        .font(.system(size: 13))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func reply() {
        replying = group.target
        isReplying.wrappedValue = true
    }

    /// With one request open, a choice answers it at once. With several, it joins the reply once.
    private func choose(_ label: String, answering request: ChannelMessage, sends: Bool,
                        session: ChannelComposerSession) {
        guard sends else {
            if !session.draft.holds(choice: label) { session.addToReply(label) }
            reply()
            return
        }
        guard let outbox = group.catalog.outbox else { return }
        let channelID = group.channel.id, server = group.catalog.api.baseURL
        Task { await outbox.send(label, to: channelID, on: server, answering: request.sequence) }
    }
}
