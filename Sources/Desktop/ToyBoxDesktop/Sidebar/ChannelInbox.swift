import AppKit
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI
import TranscriptKit

/// A channel's inbox, beside its row and on the Inbox page: each message for you, oldest first, an
/// open request on the transcript's wash with its choices, then the channel's own reply, which is
/// always there. A quiet channel shows the reply alone, and one you've just emptied says you're caught
/// up above it, offering the next channel where there is one. Its host names the channel, so it draws
/// no header, and it fills the width it's given.
struct ChannelInbox: View {
    let channel: Channel
    let catalog: ChannelCatalogStore
    /// How tall the messages grow before they scroll, where the host doesn't scroll them itself.
    var maxHeight: CGFloat? = nil
    /// Shows the channel in this window, so an image opens over its conversation.
    var select: (() -> Void)? = nil
    /// The Inbox page's next channel with something for you, which this one offers once it empties.
    var next: Next? = nil
    /// Any click inside, which keeps the popover open once the pointer leaves it.
    var engaged: () -> Void = {}
    /// A reply or choice sent, which the popover closes on.
    var sent: () -> Void = {}
    /// Dismisses the host 3 seconds after "You’re caught up" while the draft is empty.
    var caughtUp: (() -> Void)? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isReplying: Bool
    /// The messages' height when the popover first showed, which it keeps while it's open, so new
    /// ones scroll inside and the reply never moves.
    @ViewState private var heldHeight: CGFloat?
    /// Whether it has shown a message, so emptying it confirms you're caught up.
    @ViewState private var heldMessages = false

    /// A popover draws `.primary` and `.secondary` vibrant, dimmer than the window's own text.
    static let label = Color(nsColor: .labelColor)
    /// The popover's glass is lighter than `secondaryLabelColor` assumes, which leaves its text under 4.5:1.
    static let secondaryText = label.opacity(0.7)
    /// Where an unread message's dot sits, before its first line.
    static let gutter: CGFloat = 14

    var body: some View {
        let listing = model.listing(for: catalog)
        let current = listing.channel(channel)
        let agents = listing.agents(channel)
        let session = model.inboxSession(for: catalog.channel(id: channel.id))
        let messages = catalog.unanswered(current)
        let asks = messages.contains { $0.request == true }
        let idle = caughtUp != nil && messages.isEmpty && heldMessages && !session.draft.hasContent
        VStack(alignment: .leading, spacing: 12) {
            if !messages.isEmpty {
                list(messages, in: current, agents: agents, session: session)
            } else if heldMessages || next != nil {
                ChannelInboxCaughtUp(next: next, replying: $isReplying).frame(height: heldHeight)
            }
            ChannelInboxReply(session: session,
                              prompt: asks ? "Reply to \(ChannelAgent(id: channel.id, in: agents).name)" : "Message the team",
                              isFocused: $isReplying, engaged: engaged, sent: sent)
        }
        // The sidebar's rows keep to one line, which a popover beside one would inherit.
        .lineLimit(nil)
        // Messages fade as they leave, so you see what a click read.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: messages.map(\.id))
        .onChange(of: messages.isEmpty, initial: true) { if !$1 { heldMessages = true } }
        .task(id: idle) {
            guard idle, (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            caughtUp?()
        }
    }

    @ViewBuilder
    private func list(_ messages: [ChannelMessage], in current: Channel, agents: [ChannelAgent],
                      session: ChannelComposerSession) -> some View {
        let items = VStack(alignment: .leading, spacing: 14) {
            ForEach(messages) { message in
                ChannelInboxMessage(
                    message: message, channelID: channel.id,
                    // The lead's ID is its channel's, and the lead is the inbox's usual voice, so only a
                    // member is named.
                    member: message.sender.agentId.flatMap { $0 == channel.id ? nil : ChannelAgent(id: $0, in: agents) },
                    agents: agents, catalog: catalog,
                    choices: message.request == true
                        ? .init(sequence: message.sequence, labels: message.suggestedReplies,
                                isConnected: catalog.phase.failure == nil,
                                sends: current.choiceSends(answering: message.sequence))
                        : nil,
                    select: select.flatMap { select in catalog.target(channel.id).map { .init(target: $0, select: select) } },
                    onChoose: { choose($0, answering: message.sequence, session: session) },
                    onRead: { read(through: message.sequence) })
                .transition(.opacity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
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

    /// A channel to go on to, by its name.
    struct Next {
        let channel: String
        let go: () -> Void
    }

    /// Reads the channel through a message, which leaves with every message before it.
    private func read(through sequence: Int) {
        engaged()
        let channelID = channel.id
        Task { await catalog.markRead(channelID, through: sequence) }
    }

    /// A choice answers the channel's one open request at once, decided from the channel as the catalog
    /// has it when it's clicked. Otherwise it joins the reply once, which takes the focus so Return
    /// sends it.
    private func choose(_ label: String, answering request: Int, session: ChannelComposerSession) {
        engaged()
        let now = catalog.channels.first { $0.id == channel.id }
        guard now?.choiceSends(answering: request) == true else {
            session.addToReply(label)
            isReplying = true
            return
        }
        guard let outbox = catalog.outbox else { return }
        let channelID = channel.id, server = catalog.api.baseURL
        Task {
            await outbox.send(label, to: channelID, on: server, answering: request)
            sent()
        }
    }
}

/// One message for you, with its time ending its first line. The lead, the inbox's usual voice, goes
/// unnamed, and a member's name and avatar start the line. An ordinary message is unread, with a dot in
/// its gutter, and clicking it reads through it, so its text isn't selectable. An open request says it
/// needs your reply, then sits on the transcript's wash with its attachments and answers.
private struct ChannelInboxMessage: View {
    let message: ChannelMessage
    let channelID: String
    /// Who sent it, or nil for the lead.
    let member: ChannelAgent?
    let agents: [ChannelAgent]
    let catalog: ChannelCatalogStore
    /// Set on an open request.
    let choices: TranscriptRequestChoices?
    let select: TranscriptRequestAttachments.ChannelSelection?
    let onChoose: (String) -> Void
    let onRead: () -> Void
    @ViewState private var isHovered = false
    @Environment(\.channelTextScale) private var scale
    @Environment(\.colorScheme) private var colorScheme

    private var isRequest: Bool { message.request == true }

    var body: some View {
        if isRequest {
            VStack(alignment: .leading, spacing: 6) {
                firstLine {
                    HStack(spacing: 6) {
                        Image(systemName: Channel.Attention.waiting.symbol)
                            .foregroundStyle(Channel.Attention.waiting.color(in: colorScheme))
                        Text("Needs your reply").fontWeight(.semibold)
                            .foregroundStyle(ChannelInbox.label)
                    }
                    .font(.system(size: 12 * scale))
                    .accessibilityElement(children: .combine)
                }
                request
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    InboxUnreadDot(diameter: 7, font: .system(size: (member == nil ? TranscriptKit.TranscriptMarkdown.bodySize : 12) * scale))
                        .frame(width: ChannelInbox.gutter, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        if let member {
                            firstLine {
                                HStack(spacing: 6) {
                                    AgentAvatarView(agent: member, size: 16)
                                    Text(member.name).fontWeight(.semibold).lineLimit(1)
                                        .foregroundStyle(ChannelInbox.label)
                                }
                                .font(.system(size: 12 * scale))
                            }
                            words(selectable: false)
                        } else {
                            firstLine { words(selectable: false) }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAction(.default, onRead)
                .accessibilityAction(named: "Mark as Read", onRead)
                attachments.padding(.leading, ChannelInbox.gutter)
            }
            .environment(\.transcriptSurface, .canvas)
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(ChannelInbox.label.opacity(0.05))
                        .padding(-6)
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture(perform: onRead)
            .help("Mark as Read")
        }
    }

    /// A line that ends with the message's time.
    private func firstLine(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            content().frame(maxWidth: .infinity, alignment: .leading)
            if let date = try? Date(message.timestamp, strategy: .iso8601) {
                Text(ChannelActivityTime.label(for: date, now: .now))
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(ChannelInbox.secondaryText)
                    .monospacedDigit()
                    .fixedSize()
                    .help(date.formatted(date: .complete, time: .shortened))
            }
        }
    }

    private func words(selectable: Bool = true) -> some View {
        TranscriptMarkdown(content: message.text, agents: agents, baseURL: catalog.api.baseURL, selectable: selectable)
            .foregroundStyle(ChannelInbox.label)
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
            words()
            attachments
            TranscriptRequestActions(
                spacing: 6, sequence: message.sequence, choices: choices,
                readAloud: .init(channelID: channelID, sequence: message.sequence, text: message.text),
                onChoose: onChoose)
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

/// An emptied inbox, which says you're caught up and offers the next channel where there is one. "Here"
/// stays honest while another channel waits. Next takes Return unless the reply under it has the focus,
/// where Return sends.
struct ChannelInboxCaughtUp: View {
    let next: ChannelInbox.Next?
    var replying: FocusState<Bool>.Binding
    @Environment(\.channelTextScale) private var scale

    var body: some View {
        VStack(spacing: 12) {
            Label(next == nil ? "You’re caught up" : "You’re caught up here", systemImage: "checkmark.circle")
                .font(.system(size: 13 * scale))
                .foregroundStyle(ChannelInbox.secondaryText)
            if let next {
                Button(action: next.go) {
                    Label("Next: \(next.channel)", systemImage: "arrow.right")
                        .labelStyle(TrailingIconLabelStyle())
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(replying.wrappedValue ? nil : .defaultAction)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

/// A label whose symbol follows its title, as Next's arrow points onward.
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.title
            configuration.icon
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
