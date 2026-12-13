import AppKit
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

// A waiting row answers its request from a popover beside it, through the phone's Needs You cards.

/// What a row needs to answer its request from its popover, which the sidebar opens one at a time.
struct SidebarAnswers {
    let cards: InboxCards
    /// The row's server, which the reply goes to.
    let catalog: ChannelCatalogStore
    /// Whether this row's popover is open.
    @Binding var isOpen: Bool
    /// Set once the person clicks into the open popover, so leaving it no longer closes it.
    @Binding var isPinned: Bool
    /// Selects the row's channel in this window, so an image opens over its conversation.
    let select: () -> Void
}

/// The request alone, since the row beside it shows the channel: the whole question in the
/// transcript's own body, then its choices, Reply and Read Aloud, or the typed reply's field in
/// their place. The question scrolls past 15 lines.
struct SidebarRequestPopover: View {
    let entry: ChannelWaitingRequest
    let answers: SidebarAnswers
    @Binding var isHovered: Bool
    @Environment(\.channelTextScale) private var textScale
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var questionHeight: CGFloat?

    private static let width: CGFloat = 336
    private static let inset: CGFloat = 12

    private var cards: InboxCards { answers.cards }
    private var catalog: ChannelCatalogStore { answers.catalog }
    private var isConnected: Bool { catalog.phase.failure == nil }
    private var isReplying: Bool { cards.replying?.target == entry.target }
    private var inbox: InboxCards.Inbox {
        .init(target: entry.target, channel: entry.channel, agents: entry.request?.agents ?? [])
    }

    var body: some View {
        let words = TranscriptMarkdown(content: entry.markdown, agents: entry.request?.agents ?? [], baseURL: catalog.api.baseURL)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: words.bodySize * textScale))
            + words.lineSpacing * textScale
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                words
                    .environment(\.transcriptSurface, .pendingAgent)
                    // The sidebar's rows keep to one line, which the popover would inherit.
                    .lineLimit(nil)
                    // A popover draws `.primary` vibrant, dimmer than the transcript's own body.
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .fixedSize(horizontal: false, vertical: true)
                    // The popover sizes itself before it lays out, so the question wraps at its own width.
                    .frame(width: Self.width - 2 * Self.inset, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { questionHeight = $0 }
            }
            .modifier(NeedsYouQuestion(words: questionHeight, lineHeight: lineHeight))
            entry.request.map { TranscriptRequestAttachments(message: $0.message, agents: $0.agents, api: catalog.api,
                                                                       channel: .init(target: entry.id.target, select: answers.select)) }
            footer
        }
        .padding(Self.inset)
        .frame(width: Self.width)
        .background {
            ZStack {
                ForEach(Array(TranscriptSurface.pendingAgent.fills(isDark: colorScheme == .dark).enumerated()),
                        id: \.offset) { $0.element }
            }
            .ignoresSafeArea()
        }
        .onHover { isHovered = $0 }
    }

    @ViewBuilder private var footer: some View {
        if isReplying && cards.isLifted, let draft = cards.typedReply {
            SidebarReplyField(cards: cards, draft: draft, isConnected: isConnected,
                              prompt: "Reply to \(entry.requester?.name ?? "the request")")
        } else if let request = entry.request {
            TranscriptRequestActions(request.message, in: inbox, cards: cards, isConnected: isConnected, spacing: 6,
                                     onChoose: { choose($0, to: request.message) }, onReply: reply)
                .controlSize(.small)
                .font(.system(size: 11 * textScale))
        }
    }

    private func choose(_ choice: String, to request: ChannelMessage) {
        answers.isPinned = true
        Task { await cards.send(choice, to: request, in: inbox, on: catalog) }
    }

    private func reply() {
        answers.isPinned = true
        cards.reply(in: inbox, on: catalog)
    }
}

/// A typed reply's field in the actions' place, focused at once, with Send at its end. Return
/// sends, and Send waits for a connection to the request's server, as the choices do.
private struct SidebarReplyField: View {
    let cards: InboxCards
    @Bindable var draft: ComposerDraft
    let isConnected: Bool
    let prompt: String
    @Environment(\.channelTextScale) private var textScale
    @FocusState private var focused: Bool

    private var canSend: Bool { cards.canSend && isConnected }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(prompt, text: $draft.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14 * textScale))
                .lineLimit(1...5)
                // As tall as Send, so one line centers on it and more grow up from its bottom.
                .frame(minHeight: 24)
                .focused($focused)
                .disabled(cards.phase != .composing)
                .onSubmit(send)
            // The inbox's Reply button, sized to the field.
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(canSend ? Color.accentColor : Color(nsColor: .quaternaryLabelColor), in: Circle())
                    .foregroundStyle(canSend ? .white : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("Reply \u{00b7} Return")
            .accessibilityLabel("Reply")
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task { focused = true }
    }

    private func send() {
        guard canSend else { return }
        Task { await cards.send() }
    }
}
