import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

// A channel's inbox card on the Inbox page: its open requests and unread messages for you, oldest
// first, each with who sent it, and each request with its own choices and Reply.

/// A channel's inbox, under the channel's heading, which opens the channel. It stays open, keeps its
/// place once the inbox empties, and a typed reply's field and its Cancel and Send take its last line.
struct InboxCard: View {
    let channel: Channel
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    /// Names the channel's server under its name.
    var showsServer = false
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    private var inbox: InboxCards.Inbox? {
        guard let target = catalog.target(channel.id) else { return nil }
        // A reply being saved holds the card as it was.
        if let replying = cards.replying, replying.target == target, cards.phase == .sending { return replying }
        return .init(target: target, channel: channel, agents: model.listing(for: catalog).agents(channel))
    }

    /// Whether the card shows the typed reply's field.
    private var isTyping: Bool {
        cards.phase == .composing && cards.replying?.target == inbox?.target
    }

    var body: some View {
        if let inbox {
            card(inbox)
        }
    }

    private func card(_ inbox: InboxCards.Inbox) -> some View {
        HStack(alignment: .cardMark, spacing: 12) {
            ChannelMark(inbox.channel.avatar, api: catalog.api, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                heading(inbox)
                    // Centers the mark on the name, like a channel row.
                    .alignmentGuide(.cardMark) { $0[VerticalAlignment.center] }
                    .padding(.bottom, 8)
                messages(inbox)
                footer(inbox)
            }
        }
        .padding(12)
        .background { CardSurface(surface: inbox.surface, tint: inbox.tint(in: colorScheme)) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(inbox.channel.name) inbox")
        .accessibilityAction(.escape) {
            if isTyping { cards.cancel() }
        }
    }

    private func messages(_ inbox: InboxCards.Inbox) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if inbox.messages.isEmpty {
                Text("You’re caught up")
                    .font(.body)
                    .foregroundStyle(ChannelInk.secondary)
            }
            ForEach(Array(inbox.messages.enumerated()), id: \.element.id) { index, message in
                if index > 0 {
                    Divider().padding(.vertical, 12)
                }
                InboxCardMessage(message: message, inbox: inbox, catalog: catalog, cards: cards) { choice in
                    Task { await cards.send(choice, to: message, in: inbox, on: catalog) }
                } reply: {
                    cards.reply(in: inbox, on: catalog)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ inbox: InboxCards.Inbox) -> some View {
        let channel = inbox.channel
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button { open(inbox) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name)
                        .font(.headline)
                        .lineLimit(1)
                    if showsServer {
                        Text(catalog.name)
                            .font(.footnote)
                            .foregroundStyle(ChannelInk.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsServer ? "\(channel.name), \(catalog.name)" : channel.name)
            .accessibilityValue(channel.inboxSpoken ?? "")
            .accessibilityHint("Opens the channel")
            ChannelSidebarRow.Activity(channel: channel, now: .now, isCollapsed: true)
                .contentShape(Rectangle())
                .onTapGesture { open(inbox) }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func footer(_ inbox: InboxCards.Inbox) -> some View {
        if isTyping, let draft = cards.typedReply {
            InboxReplyField(cards: cards, draft: draft, catalog: catalog,
                            prompt: "Reply to \(inbox.agents.first?.name ?? inbox.channel.name)")
                .padding(.top, 12)
        } else {
            let several = inbox.channel.requests.count > 1
            // Messages without a request have nothing to answer, so the card offers one Reply to the channel.
            let replies = inbox.channel.requests.isEmpty
            // The row's own count, so Mark as Read shows exactly while the row looks unread.
            let unread = inbox.channel.unreadCount > 0
            if several || replies || unread {
                VStack(alignment: .leading, spacing: 12) {
                    if several {
                        Label("\(inbox.channel.requests.count) requests are open, so a choice adds to your reply instead of sending.",
                              systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(ChannelInk.secondary)
                            .labelStyle(InlineLabelStyle())
                    }
                    if replies || unread {
                        ChoiceFlowLayout(spacing: 8) {
                            if replies {
                                Button { cards.reply(in: inbox, on: catalog) } label: {
                                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                                }
                                .accessibilityIdentifier("inbox-reply")
                            }
                            if unread {
                                Button { Task { await catalog.markRead(inbox.channel.id) } } label: {
                                    Label("Mark as Read", systemImage: "checkmark.message")
                                }
                                .accessibilityIdentifier("inbox-mark-read")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .font(.footnote)
                        .labelStyle(InlineLabelStyle())
                        .tint(.primary)
                    }
                }
                .padding(.top, 12)
            }
        }
    }

    private func open(_ inbox: InboxCards.Inbox) {
        let sequence = inbox.messages.first?.sequence
        Task { await model.openChannel(id: inbox.channel.id, sequence: sequence, on: inbox.target.serverURL) }
    }
}

/// One message in an inbox card: who sent it and when, whether it needs your reply, its words and
/// attachments, then a request's own choices and Reply.
private struct InboxCardMessage: View {
    let message: ChannelMessage
    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    let choose: (String) -> Void
    let reply: () -> Void

    private var isRequest: Bool { message.request == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if !message.text.isEmpty {
                TranscriptBody(text: message.text, agents: inbox.agents, baseURL: catalog.api.baseURL,
                               surface: inbox.surface)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !(message.attachments ?? []).isEmpty {
                TranscriptRequestAttachments(message: message, agents: inbox.agents, api: catalog.api)
            }
            if isRequest {
                // A choice holds the card as it was while it's saved, as the talk card holds its note.
                TranscriptRequestActions(message, in: inbox, cards: cards, isConnected: catalog.phase.failure == nil,
                                         spacing: 8, onChoose: choose, onReply: reply)
                    .controlSize(.small)
                    .font(.footnote)
                    .labelStyle(InlineLabelStyle())
                    .padding(.top, 4)
            }
        }
    }

    private var header: some View {
        let sender = inbox.sender(of: message)
        let date = try? Date(message.timestamp, strategy: .iso8601)
        return HStack(alignment: .center, spacing: 6) {
            if let sender {
                AgentAvatarView(agent: sender, size: 18)
                Text(sender.name)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
            if let date {
                Text(ChannelActivityTime.label(for: date, now: .now))
                    .font(.footnote)
                    .foregroundStyle(ChannelInk.secondary)
                    .fixedSize()
            }
            if isRequest {
                HStack(spacing: 4) {
                    Image(systemName: Channel.Attention.waiting.symbol)
                        .foregroundStyle(Channel.Attention.waiting.color(in: colorScheme))
                    Text("Needs your reply")
                        .font(.footnote.weight(.semibold))
                }
                .fixedSize()
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([sender?.name, date.map { ChannelActivityTime.spokenLabel(for: $0, now: .now) },
                             isRequest ? "Needs your reply" : nil].compactMap { $0 }.joined(separator: ", "))
    }

    @Environment(\.colorScheme) private var colorScheme
}

/// A list draws a bare label as its row's icon, in a column of its own, so Reply sets its arrow
/// beside its title instead.
private struct InlineLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

/// A typed reply's field at the card's foot, then Cancel and Send. It edits the channel's own draft,
/// so the words show in the channel too. Send waits for a connection to the channel's server, as the
/// choices do, and the words stay until it's back.
struct InboxReplyField: View {
    let cards: InboxCards
    @Bindable var draft: ComposerDraft
    let catalog: ChannelCatalogStore
    let prompt: String
    @FocusState private var focused: Bool

    private var isConnected: Bool { catalog.phase.failure == nil }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            TextField(prompt, text: $draft.text, axis: .vertical)
                .font(.body)
                .lineLimit(1...5)
                .focused($focused)
                .disabled(cards.phase != .composing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAction(.escape) { cards.cancel() }
            if !draft.attachments.isEmpty {
                // The draft's attachments send with the reply, so the card says they're there.
                Label(draft.attachments.count == 1 ? "1 attachment" : "\(draft.attachments.count) attachments",
                      systemImage: "paperclip")
                    .font(.footnote)
                    .foregroundStyle(ChannelInk.secondary)
                    .labelStyle(InlineLabelStyle())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            CardControls(canSend: cards.canSend && isConnected,
                         isSending: cards.phase == .sending, sendLabel: "Send Reply", cancel: cards.cancel,
                         send: { if isConnected { Task { await cards.send() } } })
                // The circles end where the card's content does.
                .padding(.trailing, -6)
        }
        .task { focused = true }
    }
}

extension InboxCards.Inbox {
    /// A card that waits for you wears the request's wash, and one with only messages the agent bubble's.
    var surface: TranscriptSurface { isWaiting ? .pendingAgent : .agent }

    func tint(in colorScheme: ColorScheme) -> Color {
        isWaiting ? Channel.Attention.waiting.color(in: colorScheme) : .secondary
    }
}

private extension VerticalAlignment {
    /// Centers the channel's mark on the card's heading.
    enum CardMark: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    static let cardMark = VerticalAlignment(CardMark.self)
}
