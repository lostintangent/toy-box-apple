import AppKit
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI
import TranscriptKit
import ToyBoxWidgetViews

/// A channel's inbox, beside its row and on the Inbox page: each message for you, oldest first, an
/// open request on the transcript's wash with its choices, then the channel's own reply, which is
/// always there. A quiet channel shows the reply alone. One you've just emptied closes a host that
/// asks it to, and otherwise says you're caught up above the reply, offering the next channel where
/// there is one. A channel's widget is a page of its own above the same reply, which its host
/// switches to. Its host names the channel, so it draws no header, and it fills the width it's given.
struct ChannelInbox: View {
    /// The inbox as the list shows it, with the requests the outbox is answering already gone.
    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    /// The page its host shows, from `inbox.shown(_:)`.
    var page: InboxCards.Inbox.Page = .inbox
    /// How tall the messages grow before they scroll, where the host doesn't scroll them itself.
    var maxHeight: CGFloat? = nil
    /// Shows the channel in this window, so an image opens over its conversation.
    var select: (() -> Void)? = nil
    /// The Inbox page's next channel with something for you, which this one offers once it empties.
    var next: Next? = nil
    /// Any click inside, which keeps the popover open once the pointer leaves it.
    var engaged: () -> Void = {}
    /// Takes a reply or choice as the outbox takes it, before it's saved, which the popover closes on
    /// in the update that shows it. False sends nothing, as once the popover has closed, so a click or
    /// Return already on its way can't send again. The page and menu bar stay open and take every one.
    var sent: () -> Bool = { true }
    /// The inbox emptied with nothing typed, which the popover closes on instead of saying you're caught up.
    var emptied: (() -> Void)? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isReplying: Bool
    /// The messages' height when the popover first showed, which it keeps while it's open, so new
    /// ones scroll inside and the reply never moves.
    @ViewState private var heldHeight: CGFloat?
    /// Set once it empties here, so it says you're caught up rather than showing the reply alone.
    @ViewState private var wasEmptied = false

    /// A popover draws `.primary` and `.secondary` vibrant, dimmer than the window's own text.
    static let label = Color(nsColor: .labelColor)
    /// The popover's glass is lighter than `secondaryLabelColor` assumes, which leaves its text under 4.5:1.
    static let secondaryText = label.opacity(0.7)

    var body: some View {
        let store = catalog.channel(id: inbox.channel.id)
        // The conversation's draft, sending while the server is connected, since the channel needn't be open.
        let session = ChannelComposerSession(store: store, draft: model.composerSession(for: store).draft) { [catalog] in
            catalog.phase.failure == nil
        }
        let messages = inbox.messages
        VStack(alignment: .leading, spacing: 12) {
            if page == .widget, let widget = inbox.widget {
                ChannelInboxWidget(file: widget, maxHeight: maxHeight, press: press)
            } else if !messages.isEmpty {
                list(messages, session: session)
            } else if emptied == nil, wasEmptied || next != nil {
                ChannelInboxCaughtUp(next: next, replying: $isReplying).frame(height: heldHeight)
            }
            ChannelInboxReply(session: session,
                              prompt: inbox.channel.attention == .waiting
                                  ? "Reply to \(ChannelAgent(id: inbox.channel.id, in: inbox.agents).name)"
                                  : "Message the team",
                              isFocused: $isReplying, engaged: engaged, sent: sent)
        }
        // The sidebar's rows keep to one line, which a popover beside one would inherit.
        .lineLimit(nil)
        // Messages fade as they leave, so you see what a click read.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: messages.map(\.id))
        .onChange(of: messages.isEmpty) { _, isEmpty in
            guard isEmpty else { return }
            wasEmptied = true
            // An inbox read elsewhere leaves the widget showing.
            if page == .inbox, !session.draft.hasContent { emptied?() }
        }
    }

    @ViewBuilder
    private func list(_ messages: [ChannelMessage], session: ChannelComposerSession) -> some View {
        let items = VStack(alignment: .leading, spacing: 14) {
            ForEach(messages) { message in
                ChannelInboxMessage(
                    message: message, inbox: inbox, catalog: catalog,
                    select: select.map { .init(target: inbox.target, select: $0) },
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
        let channelID = inbox.channel.id
        Task { await catalog.markRead(channelID, through: sequence) }
    }

    /// A widget's button sends its message as a reply does, which the popover closes on with the check.
    private func press(_ button: ChannelWidget.Button) {
        engaged()
        guard sent() else { return }
        let (outbox, channelID, server) = (model.outbox, inbox.channel.id, catalog.api.baseURL)
        Task { await outbox.send(button.send, to: channelID, on: server) }
    }

    /// A choice sends as the catalog decides when it's clicked, and otherwise joins the reply once,
    /// which takes the focus so Return sends it.
    private func choose(_ label: String, answering request: Int, session: ChannelComposerSession) {
        engaged()
        Task {
            guard await !catalog.choose(label, answering: request, in: inbox.channel.id, if: sent) else { return }
            session.addToReply(label)
            isReplying = true
        }
    }
}

extension InboxCards.Inbox {
    /// The page a host shows, given the one it opened on or was switched to: that page while the
    /// channel has a widget, so a message arriving never turns it from the widget, and an inbox
    /// emptied here keeps its page, caught up, until you leave.
    func shown(_ page: Page) -> Page {
        widget == nil ? .inbox : page
    }

    /// Whether the host shows the switch over `page`: while both pages have something, and over an
    /// inbox emptied here, so the switch never leaves from under the pointer.
    func switches(on page: Page) -> Bool {
        widget != nil && (!messages.isEmpty || shown(page) == .inbox)
    }
}

/// The channel's widget as its inbox's page, growing to show every block and scrolling once it's
/// taller than `maxHeight`. It draws its last load at once and loads it again as it shows.
private struct ChannelInboxWidget: View {
    let file: ChannelWidgetFile
    let maxHeight: CGFloat?
    let press: (ChannelWidget.Button) -> Void
    @Environment(AppModel.self) private var model
    @ViewState private var isLoading = true
    @ViewState private var height: CGFloat?

    var body: some View {
        let loaded = model.widgets.loaded(file)
        Group {
            switch loaded?.widget {
            case .success(let widget)?:
                let page = ChannelWidgetPage(widget, staleSince: loaded?.isStale == true ? loaded?.fetchedAt : nil,
                                             images: loaded?.images ?? [:]) { button in
                    Button(button.title) { press(button) }
                }
                if let maxHeight {
                    ScrollView {
                        page.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: height.map { min($0, maxHeight) })
                } else {
                    page
                }
            case .failure(let problem)?:
                status("This widget can’t be shown", detail: problem.description)
            case nil:
                if isLoading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else {
                    status("Can’t connect", detail: file.title)
                }
            }
        }
        .task(id: file) {
            await model.widgets.load(file)
            isLoading = false
        }
    }

    private func status(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(ChannelInbox.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One message for you, at the sidebar's sizes and text scale, whose unread kind lights under the
/// pointer. Clicking it reads it, so only a request's words select.
private struct ChannelInboxMessage: View {
    let message: ChannelMessage
    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let select: TranscriptRequestAttachments.ChannelSelection?
    let onChoose: (String) -> Void
    let onRead: () -> Void
    @ViewState private var isHovered = false
    @Environment(\.channelTextScale) private var scale

    var body: some View {
        InboxMessageRow(message: message, inbox: inbox, catalog: catalog, style: style, now: .now,
                        onRead: onRead, onChoose: onChoose) { surface in
            TranscriptMarkdown(content: message.text, agents: inbox.agents, baseURL: catalog.api.baseURL,
                               selectable: surface == .pendingAgent)
                .environment(\.transcriptSurface, surface)
                .foregroundStyle(ChannelInbox.label)
                .fixedSize(horizontal: false, vertical: true)
        } attachments: {
            TranscriptRequestAttachments(message: message, agents: inbox.agents, api: catalog.api, channel: select)
        }
        .background {
            if isHovered, message.request != true {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(ChannelInbox.label.opacity(0.05))
                    .padding(-6)
            }
        }
        .onHover { isHovered = $0 }
    }

    /// Each mark sits in a channel row's 16-point mark column, with its 6-point gap before the words.
    private var style: InboxMessageStyle {
        InboxMessageStyle(gutter: 16 + 6, mark: 16, dot: 7, symbol: .system(size: 13),
                          body: .system(size: TranscriptKit.TranscriptMarkdown.bodySize * scale),
                          caption: .system(size: 12 * scale), avatar: 16,
                          label: ChannelInbox.label, secondary: ChannelInbox.secondaryText,
                          bubble: (spacing: 8, inset: 10),
                          choices: (spacing: 6, font: .system(size: 11 * scale)))
    }
}

/// An emptied inbox on the Inbox page or in the menu bar, which says you're caught up and offers the
/// next channel where there is one. "Here" stays honest while another channel waits. Next takes Return
/// unless the reply under it has the focus, where Return sends.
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
                    Text("Next: \(next.channel) \(Image(systemName: "arrow.right"))")
                }
                .accessibilityLabel("Next: \(next.channel)")
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(replying.wrappedValue ? nil : .defaultAction)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

/// The channel's own reply, on its conversation's draft, so leaving keeps what you typed. Return
/// sends, and Send waits for the channel's server, as the choices do.
struct ChannelInboxReply: View {
    let session: ChannelComposerSession
    let prompt: String
    var isFocused: FocusState<Bool>.Binding
    let engaged: () -> Void
    let sent: () -> Bool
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
        Task { await session.send(if: sent) }
    }
}
