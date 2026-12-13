import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI
import UIKit

// A channel's inbox card: its open requests and unread messages for you, oldest first, each with
// who sent it, and each request with its own choices and Reply. The list opens it in a row, and
// the Inbox page shows one per channel.

/// A channel's inbox, under the channel's heading, which opens the channel. Lifted above the dimmed
/// list, or in place on the Inbox page, a typed reply's field and its Cancel and Send take the
/// card's last line. In the list, the messages scroll once the card would run past `maxHeight`.
struct InboxCard: View {
    /// How far the card's sides sit outside the row's content.
    static let margin: CGFloat = 12

    /// Where the card sits in the list.
    struct ListPlacement {
        var now: Date
        var isCollapsed: Bool
        /// The copy above the dimmed list while a typed reply is open.
        var isLifted = false
        /// The tallest the card can be and still fit in the list's visible area.
        var maxHeight: CGFloat
    }

    private let source: Source
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    private let list: ListPlacement?
    private var showsServer = false
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var messagesHeight: CGFloat?
    @ViewState private var chrome: CGFloat = 0
    /// The request whose choice began the typed reply, kept in view above the field as it opens and
    /// the keyboard rises, until you scroll yourself.
    @ViewState private var drafting: ChannelMessage.ID?

    private enum Source {
        case inbox(InboxCards.Inbox)
        case channel(Channel)
    }

    /// The Inbox page's card for a channel, which stays open, keeps its place once the inbox empties
    /// and opens a typed reply in place. `showsServer` names the channel's server under its name.
    init(channel: Channel, catalog: ChannelCatalogStore, cards: InboxCards, showsServer: Bool = false) {
        source = .channel(channel)
        self.catalog = catalog
        self.cards = cards
        list = nil
        self.showsServer = showsServer
    }

    /// The list's open card.
    init(_ inbox: InboxCards.Inbox, catalog: ChannelCatalogStore, cards: InboxCards, list: ListPlacement) {
        source = .inbox(inbox)
        self.catalog = catalog
        self.cards = cards
        self.list = list
    }

    private var inbox: InboxCards.Inbox? {
        switch source {
        case .inbox(let inbox): return inbox
        case .channel(let channel):
            guard let target = catalog.target(channel.id) else { return nil }
            // A reply being saved holds the card as it was.
            if let replying = cards.replying, replying.target == target, cards.phase == .sending { return replying }
            return .init(target: target, channel: channel, agents: model.listing(for: catalog).agents(channel))
        }
    }

    /// Whether the card shows the typed reply's field.
    private var isTyping: Bool {
        guard cards.phase == .composing, cards.replying?.target == inbox?.target else { return false }
        return list.map(\.isLifted) ?? true
    }

    var body: some View {
        if let inbox {
            card(inbox)
        }
    }

    private func card(_ inbox: InboxCards.Inbox) -> some View {
        let channel = inbox.channel
        let scroll = NeedsYouQuestion(words: messagesHeight, lineHeight: fade,
                                      limit: (list?.maxHeight ?? .infinity) - chrome, lines: .infinity)
        let growsFromRow = list != nil
        return HStack(alignment: .cardMark, spacing: 12) {
            ChannelMark(channel.avatar, api: catalog.api, size: 28)
                .alignmentGuide(.cardMark) { $0[VerticalAlignment.center] }
            VStack(alignment: .leading, spacing: 0) {
                heading(inbox)
                    // The list's card keeps its mark where the row it grows from had it, and the page's,
                    // with no row, centers it on the name like a channel row.
                    .alignmentGuide(.cardMark) { growsFromRow ? $0[.bottom] + 4 : $0[VerticalAlignment.center] }
                    .padding(.bottom, 8)
                if list != nil {
                    ScrollViewReader { proxy in
                        ScrollView {
                            messages(inbox, scroll: proxy)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { messagesHeight = $0 }
                        }
                        .modifier(scroll)
                        .onScrollPhaseChange { _, phase in
                            if phase == .interacting { drafting = nil }
                        }
                        .onChange(of: scroll.height) {
                            if let drafting, isTyping { proxy.scrollTo(ClearOfFade(message: drafting), anchor: .bottom) }
                        }
                        .onChange(of: isTyping) { if !isTyping { drafting = nil } }
                        .accessibilityIdentifier("inbox-card-messages")
                    }
                } else {
                    messages(inbox)
                }
                footer(inbox)
            }
        }
        // The card reaches `margin` past its row on each side, so its content keeps the row's edges
        // and the time and chevron hold still as it opens and closes.
        .padding(Self.margin)
        // Everything but the messages, which are what give way.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chrome = max($0 - (scroll.height ?? 0), 0) }
        // A lifted card's base and shadow come from the list, so they outlast its shrink into its row.
        .background { CardSurface(surface: inbox.surface, tint: inbox.tint(in: colorScheme)) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(channel.name) inbox")
        .accessibilityAction(.escape) {
            if isTyping { cards.cancel() } else { fold() }
        }
    }

    private func messages(_ inbox: InboxCards.Inbox, scroll: ScrollViewProxy? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if inbox.messages.isEmpty {
                Text("You’re caught up")
                    .font(.body)
                    .foregroundStyle(ChannelInk.secondary)
            }
            ForEach(Array(inbox.messages.enumerated()), id: \.element.id) { index, message in
                VStack(alignment: .leading, spacing: 0) {
                    if index > 0 {
                        Divider().padding(.vertical, 12)
                    }
                    InboxCardMessage(message: message, inbox: inbox, catalog: catalog, cards: cards,
                                     now: list?.now ?? .now) { choice in
                        Task {
                            await cards.send(choice, to: message, in: inbox, on: catalog)
                            guard let scroll, cards.phase == .composing else { return }
                            drafting = message.id
                            withAnimation { scroll.scrollTo(ClearOfFade(message: message.id), anchor: .bottom) }
                        }
                    } reply: {
                        cards.reply(in: inbox, to: inbox.sender(of: message), on: catalog)
                    }
                }
                .overlay(alignment: .bottom) {
                    // Reaches a fade's height below the message, so scrolling it to the bottom edge
                    // leaves the message whole above the fade that says more follows.
                    if scroll != nil {
                        let fade = fade
                        Color.clear
                            .frame(height: fade * 2)
                            .alignmentGuide(.bottom) { $0[.bottom] - fade }
                            .id(ClearOfFade(message: message.id))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Tapping the words folds the list's card back into its row, and links and buttons keep their own taps.
        .contentShape(Rectangle())
        .onTapGesture(perform: fold)
    }

    /// The height of the messages' fade, one line of body text.
    private var fade: CGFloat { UIFont.preferredFont(forTextStyle: .body).lineHeight }

    /// Where a message ends once clear of the fade below it.
    private struct ClearOfFade: Hashable {
        let message: ChannelMessage.ID
    }

    /// Folds the list's card, unless a reply holds it.
    private func fold() {
        if list?.isLifted == false, cards.phase == nil { cards.fold() }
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
            ChannelSidebarRow.Activity(channel: channel, now: list?.now ?? .now, isCollapsed: list?.isCollapsed ?? true)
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
    let now: Date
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
                Text(ChannelActivityTime.label(for: date, now: now))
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
        .accessibilityLabel([sender?.name, date.map { ChannelActivityTime.spokenLabel(for: $0, now: now) },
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

extension View {
    /// The row's avatar, which wears the done check once the row's reply sends from its card, then
    /// settles back to the channel's own avatar.
    func needsYouMark(_ check: CardChecks.Check?) -> some View {
        // The check's mark settles on the channel's own avatar, so handing back to it is invisible.
        ZStack {
            if let check {
                NeedsYouMark(check: check, avatar: self).transition(.identity)
            } else {
                self.transition(.identity)
            }
        }
    }

    /// Lifts the open card's typed reply, drawn by `lifted`, above the list from the card's row at
    /// `card` in global space, and rises above the keyboard. Once the reply sends, the card shrinks
    /// back into its row, drawn by `row`. Holds the list while lifted, and closes the open card and
    /// ends the reply as a draft when anything in `context` changes, or ends the reply when the
    /// channel leaves `targets`. Reports the list's visible area in global space to `bounds` while
    /// no reply holds the list.
    func inboxCardList<Card: View, Row: View>(
        _ cards: InboxCards, card: CGRect?, targets: [ChannelTarget], bounds: Binding<CGRect>,
        endsWhenChanging context: [AnyHashable?],
        @ViewBuilder lifted: @escaping (_ inbox: InboxCards.Inbox, _ maxHeight: CGFloat) -> Card,
        @ViewBuilder row: @escaping (_ target: ChannelTarget) -> Row
    ) -> some View {
        modifier(InboxCardList(cards: cards, card: card, targets: targets, bounds: bounds, context: context,
                              lifted: lifted, row: row))
    }
}

private struct InboxCardList<Card: View, Row: View>: ViewModifier {
    let cards: InboxCards
    let card: CGRect?
    let targets: [ChannelTarget]
    @Binding var bounds: CGRect
    let context: [AnyHashable?]
    let lifted: (InboxCards.Inbox, CGFloat) -> Card
    let row: (ChannelTarget) -> Row
    /// The lifted card's row, kept while the card shrinks back into it.
    @ViewState private var cardRow: CGRect?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let inbox = cards.isLifted ? cards.replying : cards.landing
        content
            .cardList(isLifted: cards.isLifted, target: cards.replying?.target, targets: targets,
                      endsWhenChanging: context, end: cards.leave) { list in
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if !cards.isLifted { bounds = frame }
                }
                if let inbox, let cardRow {
                    let row = cardRow.offsetBy(dx: -list.minX, dy: -list.minY)
                    // The list's visible area, above the keyboard, inside the safe area and any bar.
                    let room = CGRect(origin: .zero, size: list.size).insetBy(dx: 0, dy: 8)
                    CardLayout(placement: .init(row: row, room: room), x: row.minX, isLifted: cards.isLifted) {
                        landing(inbox, maxHeight: room.height)
                            .frame(width: row.width)
                    }
                }
            }
            // Going anywhere from the list closes the open card too, though not leaving the app.
            .onChange(of: context) { cards.fold() }
            .onChange(of: card) { _, card in
                if let card { cardRow = card }
            }
            // Another card's reply opens from its own row, once the list reports it.
            .onChange(of: inbox?.target) { cardRow = nil }
    }

    /// The lifted card, or, once it sends, its row with the check, which the card's shape clips as
    /// it shrinks onto the list's own. The base and shadow sit outside the clip and fade as it lands.
    private func landing(_ inbox: InboxCards.Inbox, maxHeight: CGFloat) -> some View {
        ZStack(alignment: .top) {
            if cards.isLifted {
                lifted(inbox, maxHeight)
            } else {
                row(inbox.target)
                    .environment(\.cardMarkTaps, false)
            }
        }
        .clipShape(CardShape())
        .background {
            CardSurface(surface: inbox.surface, tint: inbox.tint(in: colorScheme),
                        base: cards.isLifted, wash: false, edge: false, shadow: cards.isLifted)
        }
        .accessibilityAddTraits(cards.isLifted ? .isModal : [])
        .accessibilityHidden(!cards.isLifted)
        .allowsHitTesting(cards.isLifted)
    }
}

/// The talk card's mark on a row whose card has just shrunk into it. The row only now draws it, so
/// it starts on the channel's avatar and swaps to the check once it's on screen.
private struct NeedsYouMark<Avatar: View>: View {
    let check: CardChecks.Check
    let avatar: Avatar
    @ViewState private var glyph = CardMark.Glyph.channel

    var body: some View {
        avatar.cardMark(glyph)
            .task(id: check) {
                withAnimation((check == .sent ? CardMotion.sent : .settle).animation) {
                    glyph = check == .sent ? .check : .channel
                }
            }
    }
}

private extension VerticalAlignment {
    /// Centers the channel's mark on the card's heading.
    enum CardMark: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    static let cardMark = VerticalAlignment(CardMark.self)
}
