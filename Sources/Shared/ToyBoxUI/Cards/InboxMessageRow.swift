import SwiftUI
import ToyBoxClient
import ToyBoxKit

/// One message for you in a channel's inbox, with its time ending its first line. The lead, the
/// inbox's usual voice, goes unnamed, and a member's name and avatar start the line. An ordinary
/// message is unread, with a dot in its gutter, and clicking or tapping it reads through it. An open
/// request has the waiting mark there instead, and sits on the transcript's wash with its attachments
/// and choices. Each app sets its own words, attachments and sizes.
package struct InboxMessageRow<Words: View, Attachments: View>: View {
    let message: ChannelMessage
    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let style: InboxMessageStyle
    let now: Date
    /// Keeps the choices as they were while the one chosen is saved.
    let isHeld: Bool
    let onRead: () -> Void
    let onChoose: (String) -> Void
    /// The message's words on the surface they sit on.
    let words: (TranscriptSurface) -> Words
    let attachments: Attachments
    @Environment(\.colorScheme) private var colorScheme

    package init(message: ChannelMessage, inbox: InboxCards.Inbox, catalog: ChannelCatalogStore,
                 style: InboxMessageStyle, now: Date, isHeld: Bool = false, onRead: @escaping () -> Void,
                 onChoose: @escaping (String) -> Void, @ViewBuilder words: @escaping (TranscriptSurface) -> Words,
                 @ViewBuilder attachments: () -> Attachments) {
        (self.message, self.inbox, self.catalog, self.style, self.now) = (message, inbox, catalog, style, now)
        (self.isHeld, self.onRead, self.onChoose, self.words) = (isHeld, onRead, onChoose, words)
        self.attachments = attachments()
    }

    private var hasAttachments: Bool { message.attachments?.isEmpty == false }

    package var body: some View {
        if message.request == true {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                mark(.waiting, line: style.body).tooltip("Needs your reply")
                firstLine { request }
            }
        } else {
            let member = inbox.member(of: message)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    mark(.unread, line: member == nil ? style.body : style.caption)
                    VStack(alignment: .leading, spacing: 4) {
                        if let member {
                            firstLine {
                                HStack(spacing: 6) {
                                    AgentAvatarView(agent: member, size: style.avatar)
                                    Text(member.name).fontWeight(.semibold).lineLimit(1).foregroundStyle(style.label)
                                }
                                .font(style.caption)
                            }
                            text(on: .canvas)
                        } else {
                            firstLine { text(on: .canvas) }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("inbox-message-\(message.sequence)")
                .accessibilityAction(.default, onRead)
                .accessibilityAction(named: "Mark as Read", onRead)
                if hasAttachments { attachments.padding(.leading, style.gutter) }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onRead)
            .tooltip("Mark as Read")
        }
    }

    /// The message's mark in the gutter before its words, centered on their first line, set in `line`:
    /// the unread dot, or a request's waiting symbol, like a channel row's. Every mark shares one column.
    private func mark(_ attention: Channel.Attention, line: Font) -> some View {
        let color = attention.color(in: colorScheme)
        // A blank in the line's font gives the mark that line's baseline and height to center on.
        return Text(verbatim: " ")
            .font(line)
            .hidden()
            .overlay {
                if attention == .unread {
                    Circle().fill(color).frame(width: style.dot, height: style.dot)
                } else {
                    Image(systemName: attention.symbol)
                        .font(style.symbol)
                        .foregroundStyle(color)
                        // Past this the symbol outgrows the gutter and runs into the words.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(attention == .waiting ? "Needs your reply" : "Unread")
            .frame(width: style.mark)
            .frame(width: style.gutter, alignment: .leading)
    }

    /// A line that ends with the message's time.
    private func firstLine(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            content().frame(maxWidth: .infinity, alignment: .leading)
            if let date = try? Date(message.timestamp, strategy: .iso8601) {
                Text(ChannelActivityTime.label(for: date, now: now))
                    .font(style.caption)
                    .foregroundStyle(style.secondary)
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityLabel(ChannelActivityTime.spokenLabel(for: date, now: now))
                    .tooltip(date.formatted(date: .complete, time: .shortened))
            }
        }
    }

    private func text(on surface: TranscriptSurface) -> some View {
        words(surface).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var request: some View {
        ZStack(alignment: .topLeading) {
            // A request without words still has a first line, so its mark and time sit where its
            // words would, rather than on its images or choices.
            if message.text.isEmpty { Text(verbatim: " ").font(style.body).hidden() }
            VStack(alignment: .leading, spacing: style.bubble.spacing) {
                if !message.text.isEmpty { text(on: .pendingAgent) }
                if hasAttachments { attachments }
                TranscriptRequestActions(
                    message, channelID: inbox.channel.id, agents: inbox.agents, isConnected: catalog.phase.failure == nil,
                    sends: InboxCards.choiceSends(answering: message.sequence, channelID: inbox.channel.id, on: catalog),
                    isHeld: isHeld, spacing: style.choices.spacing, onChoose: onChoose)
                    .controlSize(.small)
                    .font(style.choices.font)
            }
        }
        .padding(style.bubble.inset)
        .transcriptBubble(.pendingAgent, cornerRadius: style.bubble.inset, cornerStyle: .continuous,
                          canvasIsBlack: style.bubble.canvasIsBlack)
    }
}

/// How an app sizes and inks its inbox messages around its own words.
package struct InboxMessageStyle {
    /// The gutter before the words, and the mark's column at its start.
    let gutter: CGFloat, mark: CGFloat
    /// The unread dot's diameter and the waiting symbol's font.
    let dot: CGFloat, symbol: Font
    /// The words' first line, and the line with the sender's name and the time.
    let body: Font, caption: Font
    let avatar: CGFloat
    /// The sender's name and the time.
    let label: Color, secondary: Color
    /// A request's bubble: the space between its parts, its padding, which its corners match, and
    /// whether it sits on the phone's black canvas.
    let bubble: (spacing: CGFloat, inset: CGFloat, canvasIsBlack: Bool)
    let choices: (spacing: CGFloat, font: Font)

    package init(gutter: CGFloat, mark: CGFloat, dot: CGFloat, symbol: Font, body: Font, caption: Font, avatar: CGFloat,
                 label: Color, secondary: Color, bubble: (spacing: CGFloat, inset: CGFloat, canvasIsBlack: Bool),
                 choices: (spacing: CGFloat, font: Font)) {
        (self.gutter, self.mark, self.dot, self.symbol) = (gutter, mark, dot, symbol)
        (self.body, self.caption, self.avatar, self.label, self.secondary) = (body, caption, avatar, label, secondary)
        (self.bubble, self.choices) = (bubble, choices)
    }
}

private extension View {
    /// The Mac's tooltip. The phone has no pointer to show one over.
    @ViewBuilder func tooltip(_ text: String) -> some View {
        #if os(macOS)
        help(text)
        #else
        self
        #endif
    }
}
