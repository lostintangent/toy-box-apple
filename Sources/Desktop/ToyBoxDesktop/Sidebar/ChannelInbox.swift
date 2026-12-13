import AppKit
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// A channel's inbox, beside its row and on the Inbox page: each message for you, oldest first, an
/// open request on the transcript's wash with its choices, then why a choice drafts while several
/// are open, or that you're caught up, then the channel's own reply. Its host names the channel, so
/// it draws no header, and it fills the width it's given.
struct ChannelInbox: View {
    let channel: Channel
    let catalog: ChannelCatalogStore
    /// How tall the messages grow before they scroll, where the host doesn't scroll them itself.
    var maxHeight: CGFloat? = nil
    /// Shows the channel in this window, so an image opens over its conversation.
    var select: (() -> Void)? = nil
    /// Any click inside, which keeps the popover open once the pointer leaves it.
    var engaged: () -> Void = {}
    /// A reply or choice sent, which the popover closes on.
    var sent: () -> Void = {}
    /// Marks the channel read, from above the messages while any are unread.
    var markRead: (() -> Void)? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.channelTextScale) private var scale
    @FocusState private var isReplying: Bool
    /// The messages' height when the popover first showed, which it keeps while it's open, so new
    /// ones scroll inside and the reply never moves.
    @ViewState private var heldHeight: CGFloat?

    var body: some View {
        let listing = model.listing(for: catalog)
        let current = listing.channel(channel)
        let agents = listing.agents(channel)
        let session = model.inboxSession(for: catalog.channel(id: channel.id))
        let messages = catalog.unanswered(current)
        let open = messages.count { $0.request == true }
        VStack(alignment: .leading, spacing: 12) {
            if messages.isEmpty {
                caughtUp.frame(height: heldHeight)
            } else {
                list(messages, agents: agents, open: open, session: session,
                     markRead: current.unreadCount > 0 ? markRead : nil)
            }
            if open > 1 {
                Label("\(open) requests are open, so a choice adds to your reply instead of sending.",
                      systemImage: "info.circle")
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ChannelInboxReply(session: session, prompt: "Reply to \(ChannelAgent(id: channel.id, in: agents).name)",
                              isFocused: $isReplying, engaged: engaged, sent: sent)
        }
        // The sidebar's rows keep to one line, which a popover beside one would inherit.
        .lineLimit(nil)
    }

    @ViewBuilder
    private func list(_ messages: [ChannelMessage], agents: [ChannelAgent], open: Int,
                      session: ChannelComposerSession, markRead: (() -> Void)?) -> some View {
        let items = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                if index > 0 { Divider().padding(.vertical, 10) }
                ChannelInboxMessage(
                    message: message, channelID: channel.id, agents: agents, catalog: catalog,
                    choices: message.request == true
                        ? .init(sequence: message.sequence, labels: message.suggestedReplies,
                                isConnected: catalog.phase.failure == nil,
                                sends: SuggestedReplies.choiceSends(openRequests: open))
                        : nil,
                    select: select.flatMap { select in catalog.target(channel.id).map { .init(target: $0, select: select) } },
                    drafted: Set(message.suggestedReplies.filter(session.draft.holds(choice:))),
                    onChoose: { choose($0, answering: message, sends: open <= 1, session: session) },
                    onReply: {
                        engaged()
                        isReplying = true
                    })
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 6) {
            markReadBar(markRead)
            if let maxHeight {
                ScrollView {
                    items.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if heldHeight == nil { heldHeight = min(height, maxHeight) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: heldHeight)
            } else {
                items
            }
        }
    }

    /// A row of its own above the messages, so they never scroll under it.
    @ViewBuilder private func markReadBar(_ markRead: (() -> Void)?) -> some View {
        if let markRead {
            HStack {
                Spacer()
                Button("Mark as Read", systemImage: "checkmark.message") {
                    engaged()
                    markRead()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Mark as Read")
            }
        }
    }

    private var caughtUp: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 22 * scale, weight: .light))
                .foregroundStyle(.secondary)
            Text("You’re caught up")
                .font(.system(size: 13 * scale, weight: .semibold))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    /// With one request open, a choice answers it at once. With several, it joins the reply once,
    /// which takes the focus so Return sends it.
    private func choose(_ label: String, answering request: ChannelMessage, sends: Bool,
                        session: ChannelComposerSession) {
        engaged()
        guard sends else {
            if !session.draft.holds(choice: label) { session.addToReply(label) }
            isReplying = true
            return
        }
        guard let outbox = catalog.outbox else { return }
        let channelID = channel.id, server = catalog.api.baseURL
        Task {
            await outbox.send(label, to: channelID, on: server, answering: request.sequence)
            sent()
        }
    }
}

extension ChannelCatalogStore {
    /// A channel's inbox, less the requests the outbox is answering, which leave until the server
    /// settles them.
    func unanswered(_ channel: Channel) -> [ChannelMessage] {
        channel.inbox.filter { message in
            message.request != true || outbox?.answers(message.sequence, in: channel.id, on: api.baseURL) != true
        }
    }
}

/// One message for you: who sent it and when, then its words. An open request sits on the
/// transcript's wash, saying it needs your reply, with its attachments and answers.
private struct ChannelInboxMessage: View {
    let message: ChannelMessage
    let channelID: String
    let agents: [ChannelAgent]
    let catalog: ChannelCatalogStore
    /// Set on an open request.
    let choices: TranscriptRequestChoices?
    let select: TranscriptRequestAttachments.ChannelSelection?
    let drafted: Set<String>
    let onChoose: (String) -> Void
    let onReply: () -> Void
    @Environment(\.channelTextScale) private var scale
    @Environment(\.colorScheme) private var colorScheme

    /// A popover draws `.primary` vibrant, dimmer than the transcript's own text.
    private static let label = Color(nsColor: .labelColor)

    private var isRequest: Bool { message.request == true }
    private var sender: ChannelAgent { ChannelAgent(id: message.sender.agentId ?? "", in: agents) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if isRequest {
                request
            } else {
                words.environment(\.transcriptSurface, .canvas)
                attachments
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            AgentAvatarView(agent: sender, size: 16)
            Text(sender.name).fontWeight(.semibold).lineLimit(1)
                .foregroundStyle(Self.label)
            if let date = try? Date(message.timestamp, strategy: .iso8601) {
                Text(ChannelActivityTime.label(for: date, now: .now))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .help(date.formatted(date: .complete, time: .shortened))
            }
            if isRequest {
                HStack(spacing: 4) {
                    Image(systemName: Channel.Attention.waiting.symbol)
                        .foregroundStyle(Channel.Attention.waiting.color(in: colorScheme))
                    Text("Needs your reply").fontWeight(.semibold)
                        .foregroundStyle(Self.label)
                }
                .padding(.leading, 4)
            }
        }
        .font(.system(size: 12 * scale))
        .accessibilityElement(children: .combine)
    }

    private var words: some View {
        TranscriptMarkdown(content: message.text, agents: agents, baseURL: catalog.api.baseURL)
            .foregroundStyle(Self.label)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var attachments: some View {
        if message.attachments?.isEmpty == false {
            TranscriptRequestAttachments(message: message, agents: agents, api: catalog.api, channel: select)
        }
    }

    private var request: some View {
        VStack(alignment: .leading, spacing: 8) {
            words
            attachments
            TranscriptRequestActions(
                spacing: 6, sequence: message.sequence, choices: choices,
                replyHelp: "Reply to \(sender.name)",
                readAloud: .init(channelID: channelID, sequence: message.sequence, text: message.text),
                drafted: drafted, onChoose: onChoose, onReply: onReply)
                .controlSize(.small)
                .font(.system(size: 11 * scale))
        }
        .environment(\.transcriptSurface, .pendingAgent)
        .padding(10)
        .background {
            ZStack {
                ForEach(Array(TranscriptSurface.pendingAgent.fills(isDark: colorScheme == .dark).enumerated()),
                        id: \.offset) { $0.element }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

/// The channel's own reply, on its conversation's draft, so leaving keeps what you typed. Return
/// sends, and Send waits for the channel's server, as the choices do.
struct ChannelInboxReply: View {
    let session: ChannelComposerSession
    let prompt: String
    var isFocused: FocusState<Bool>.Binding
    let engaged: () -> Void
    let sent: () -> Void
    @Environment(\.channelTextScale) private var scale

    private var canSend: Bool { session.canSend() }

    var body: some View {
        @Bindable var draft = session.draft
        VStack(alignment: .leading, spacing: 8) {
            if !draft.attachments.isEmpty { ComposerImageStrip(draft: draft) }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(prompt, text: $draft.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13 * scale))
                    .lineLimit(1...5)
                    // As tall as Send, so one line centers on it and more grow up from its bottom.
                    .frame(minHeight: 22)
                    .focused(isFocused)
                    .onSubmit(send)
                    .onChange(of: isFocused.wrappedValue) { if $1 { engaged() } }
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(canSend ? Color.accentColor : Color(nsColor: .quaternaryLabelColor), in: Circle())
                        .foregroundStyle(canSend ? .white : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help("Send \u{00b7} Return")
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func send() {
        guard canSend else { return }
        engaged()
        Task { if await session.send() != nil { sent() } }
    }
}
