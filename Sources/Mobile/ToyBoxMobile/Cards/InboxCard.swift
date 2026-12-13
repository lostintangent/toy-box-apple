import ToyBoxClient
import ToyBoxKit
import PhotosUI
import SwiftUI
import ToyBoxUI
import UIKit
import UniformTypeIdentifiers

/// A channel's inbox, opened in place from its marked row in the channel list: its heading, whose name
/// folds the card and whose › opens the channel, each message for you, oldest first, then the
/// channel's reply. The card is never taller than `maxHeight`, so its messages scroll above the reply,
/// which stays in thumb reach. Tapping the reply lifts the card above the dimmed list and the keyboard,
/// where its `isLifted` copy edits it, and putting the keyboard away lands that copy back on it. Once
/// you've read through a card you tapped open, with nothing typed, it says you're caught up and folds
/// back into its row 3 seconds later. One from Message shows only what's for you.
struct InboxCard: View {
    /// How far the card's sides sit outside the row's content.
    static let margin: CGFloat = 12
    /// The mark's column and its gap, where the messages' dots sit, so their words line up with the name.
    static let column: CGFloat = 28 + 12

    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    let now: Date
    /// Whether this is the list's lifted copy, which draws as the card at rest once the list lowers it.
    var isLifted = false
    /// The tallest the card can be and still fit in the list's visible area.
    let maxHeight: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A choice being saved holds the card as it was, and the outbox answers a request as soon as
        // it has the reply, so the held card shows its own.
        let held = cards.sending.flatMap { $0.target == inbox.target ? $0 : nil }
        let shown = held ?? inbox
        let messages = held?.messages ?? catalog.unanswered(shown.channel)
        let composer = cards.composer(for: inbox, on: catalog)
        let idle = messages.isEmpty && !composer.draft.hasContent && !cards.isLifted && !cards.isMessaging && !isLifted
        InboxCardColumn(maxHeight: maxHeight - Self.margin * 2, least: Self.fade * 2 + Self.gap) {
            heading(shown.channel)
            Group {
                if messages.isEmpty {
                    if !cards.isMessaging {
                        Label("You’re caught up", systemImage: "checkmark.circle")
                            .foregroundStyle(ChannelInk.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .padding(.top, Self.gap)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            ForEach(messages) { message in
                                InboxCardMessage(message: message, inbox: shown, catalog: catalog, cards: cards, now: now)
                                    .transition(.opacity)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .modifier(InboxCardScroll(fade: Self.fade))
                    // Lifted over the keyboard, the newest message stays above the reply.
                    .defaultScrollAnchor(isUp ? .bottom : .top)
                    .accessibilityIdentifier("inbox-card-messages")
                    .padding(.top, Self.gap)
                    .layoutValue(key: InboxCardColumn.GivesWay.self, value: true)
                }
            }
            // Messages fade as they leave, so you see what a tap read.
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: messages.map(\.id))
            Group {
                if isUp {
                    // A leaving view fades where it was, so the field goes at once as the card comes down.
                    InboxReplyField(inbox: shown, composer: composer, cards: cards)
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                } else {
                    InboxCardField(inbox: shown, draft: composer.draft, cards: cards)
                }
            }
            .padding(.leading, Self.column)
            .padding(.top, 12)
        }
        // The card reaches `margin` past its row on each side, so its content keeps the row's edges.
        .padding(Self.margin)
        // A lifted card's surface comes from the list, so it rides the card's shrink into its row.
        .background {
            if !isLifted { CardSurface(surface: shown.surface, tint: shown.tint(in: colorScheme)) }
        }
        .preference(key: InboxCardShown.self, value: isLifted ? shown : nil)
        // The lifted copy leaves as its card lands in a row. Anything in it that animated on the way out,
        // like a sent card's messages, would hold it over the row until the landing ends.
        .transaction { if isLifted && cards.opened != inbox.target { $0.animation = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(shown.channel.name) inbox")
        .accessibilityAction(.escape, stepBack)
        .task(id: idle) {
            guard idle else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { cards.fold(inbox.target) }
        }
    }

    /// Whether the card is up for its reply, as the lifted copy while the list holds it there.
    private var isUp: Bool { isLifted && cards.isLifted }

    /// The height of the messages' fade, one line of body text.
    private static var fade: CGFloat { UIFont.preferredFont(forTextStyle: .body).lineHeight }
    /// The space between the heading and the messages.
    private static let gap: CGFloat = 8

    /// The channel's mark and name, where the row had them, which fold the card back into its row, then
    /// its time and ›, which open the channel.
    private func heading(_ channel: Channel) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(action: stepBack) {
                HStack(spacing: 12) {
                    ChannelMark(channel.avatar, api: catalog.api, size: 28)
                    Text(channel.name)
                        .font(.headline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.interaction, InboxCardHeadingTarget(leading: Self.margin))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(channel.name)
            .accessibilityValue(channel.inboxSpoken ?? "")
            .accessibilityHint(isLifted && !cards.isMessaging ? "Lowers the card, keeping your reply" : "Collapses the inbox")
            Button { model.selection = inbox.target } label: {
                // The card is the only way to its channel, so its › shows even where rows draw none.
                ChannelSidebarRow.Activity(channel: channel, now: now, isCollapsed: true)
                    .contentShape(.interaction, InboxCardHeadingTarget(leading: 8, trailing: Self.margin))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open channel")
        }
    }

    /// A lifted card lowers back to its row, and a resting one folds into it.
    private func stepBack() {
        if isLifted { cards.lower() } else { cards.fold(inbox.target) }
    }
}

/// A heading half's touch area: at least 44 points tall around its line, reaching `leading` and
/// `trailing` points past it, so the halves meet without either moving.
private struct InboxCardHeadingTarget: Shape {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let grow = max(0, CardMetrics.hitTarget - rect.height) / 2
        return Path(CGRect(x: rect.minX - leading, y: rect.minY - grow,
                           width: rect.width + leading + trailing, height: rect.height + grow * 2))
    }
}

/// One message for you, with its time ending its first line. The lead, the inbox's usual voice, goes
/// unnamed, and a member's name and avatar start the line. An ordinary message is unread, with a dot in
/// the mark's column, and tapping it reads through it. An open request says it needs your reply, then
/// sits on the transcript's wash with its attachments and choices.
private struct InboxCardMessage: View {
    let message: ChannelMessage
    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    let now: Date
    @Environment(\.colorScheme) private var colorScheme

    private var isRequest: Bool { message.request == true }
    private var date: Date? { try? Date(message.timestamp, strategy: .iso8601) }

    var body: some View {
        if isRequest {
            VStack(alignment: .leading, spacing: 8) {
                firstLine {
                    HStack(spacing: 6) {
                        Image(systemName: Channel.Attention.waiting.symbol)
                            .foregroundStyle(Channel.Attention.waiting.color(in: colorScheme))
                        Text("Needs your reply").fontWeight(.semibold)
                    }
                    .font(.footnote)
                }
                request
            }
            .padding(.leading, InboxCard.column)
        } else {
            let member = inbox.member(of: message)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    InboxUnreadDot(diameter: 10, font: member == nil ? .body : .footnote)
                        .frame(width: 28)
                        .frame(width: InboxCard.column, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        if let member {
                            firstLine {
                                HStack(spacing: 6) {
                                    AgentAvatarView(agent: member, size: 18)
                                    Text(member.name).fontWeight(.semibold).lineLimit(1)
                                }
                                .font(.footnote)
                            }
                            words(on: .canvas)
                        } else {
                            firstLine { words(on: .canvas) }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("inbox-message-\(message.sequence)")
                .accessibilityAction(.default, read)
                .accessibilityAction(named: "Mark as Read", read)
                attachments.padding(.leading, InboxCard.column)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: read)
        }
    }

    /// Reads the channel through this message, which leaves with every message before it.
    private func read() {
        let channelID = inbox.channel.id, sequence = message.sequence
        Task { await catalog.markRead(channelID, through: sequence) }
    }

    /// A line that ends with the message's time.
    private func firstLine(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            content().frame(maxWidth: .infinity, alignment: .leading)
            if let date {
                Text(ChannelActivityTime.label(for: date, now: now))
                    .font(.footnote)
                    .foregroundStyle(ChannelInk.secondary)
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityLabel(ChannelActivityTime.spokenLabel(for: date, now: now))
            }
        }
    }

    private func words(on surface: TranscriptSurface) -> some View {
        TranscriptBody(text: message.text, agents: inbox.agents, baseURL: catalog.api.baseURL, surface: surface)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var attachments: some View {
        if message.attachments?.isEmpty == false {
            TranscriptRequestAttachments(message: message, agents: inbox.agents, api: catalog.api)
        }
    }

    private var request: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !message.text.isEmpty { words(on: .pendingAgent) }
            attachments
            // A choice holds the inbox as it was while it's saved, as the talk card holds its note.
            TranscriptRequestActions(message, in: inbox, cards: cards, isConnected: catalog.phase.failure == nil,
                                     sends: InboxCards.choiceSends(answering: message.sequence,
                                                                   channelID: inbox.channel.id, on: catalog),
                                     spacing: 8) { choice in
                Task { await cards.choose(choice, answering: message.sequence, in: inbox, on: catalog) }
            }
            .controlSize(.small)
            .font(.footnote)
        }
        .padding(12)
        .transcriptBubble(.pendingAgent, cornerStyle: .continuous, canvasIsBlack: true)
    }
}

/// Stacks the card's heading, messages and reply, giving the messages, marked `GivesWay`, whatever
/// `maxHeight` leaves once everything else has its own height, never under `least`. It sizes them all
/// in one pass, so messages that fit never start collapsed.
private struct InboxCardColumn: Layout {
    struct GivesWay: LayoutValueKey {
        static let defaultValue = false
    }

    let maxHeight: CGFloat
    let least: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: heights(subviews, width: width).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights(subviews, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: height))
            y += height
        }
    }

    private func heights(_ subviews: Subviews, width: CGFloat) -> [CGFloat] {
        let natural = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
        let room = maxHeight - zip(subviews, natural).reduce(0) { $0 + ($1.0[GivesWay.self] ? 0 : $1.1) }
        return zip(subviews, natural).map { subview, height in
            subview[GivesWay.self] ? min(height, max(least, room)) : height
        }
    }
}

/// The card's messages, in the scroll view that holds them, fading out over a line at whichever edge
/// they continue past. Messages that fit don't fade.
private struct InboxCardScroll: ViewModifier {
    let fade: CGFloat
    /// Whether the messages run on above or below what's shown.
    @ViewState private var hidden: Edge.Set = []

    func body(content: Content) -> some View {
        content
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Edge.Set.self) { geometry in
                guard geometry.contentSize.height > geometry.containerSize.height + 1 else { return [] }
                let visible = geometry.visibleRect
                return Edge.Set().union(visible.minY > 1 ? .top : [])
                    .union(visible.maxY < geometry.contentSize.height - 1 ? .bottom : [])
            } action: { hidden = $1 }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(hidden.contains(.top) ? 0 : 1), .black],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: fade)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(hidden.contains(.bottom) ? 0 : 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: fade)
                }
            }
    }
}

/// The reply as the card in its row shows it, the channel's draft or its prompt, and how many
/// attachments wait in it. Tapping it lifts the card to edit it, so reading never raises the keyboard.
/// Only the lifted editor sends, since only it shows everything that will go.
private struct InboxCardField: View {
    let inbox: InboxCards.Inbox
    let draft: ComposerDraft
    let cards: InboxCards

    var body: some View {
        let attached = draft.attachedCount
        Button { cards.lift(inbox.target) } label: {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                Group {
                    if draft.text.isEmpty {
                        InboxReplyPrompt(inbox: inbox)
                    } else {
                        Text(draft.text).lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let attached {
                    // Words only, so nothing in the resting field looks like a button of its own.
                    Text(attached)
                        .foregroundStyle(ChannelInk.secondary)
                        .fixedSize()
                }
            }
            .padding(.vertical, InboxReplyField.insets.top)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(InboxReplyField.fill, in: InboxReplyField.shape)
            .contentShape(InboxReplyField.shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(draft.text.isEmpty && attached == nil ? InboxReplyPrompt.prompt(for: inbox) : "Reply")
        .accessibilityValue([draft.text, attached ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityHint("Edits your reply")
        .accessibilityIdentifier("inbox-reply")
    }
}

private extension ComposerDraft {
    /// What's attached, for a field that doesn't show it: "1 photo", "2 videos" or "3 attachments".
    var attachedCount: String? {
        let count = attachments.count, videos = attachments.filter(\.isVideo).count
        guard count > 0 else { return nil }
        let noun = videos == 0 ? "photo" : videos == count ? "video" : "attachment"
        return "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}

/// The reply's prompt, to the lead while the channel asks you something.
private struct InboxReplyPrompt: View {
    let inbox: InboxCards.Inbox

    static func prompt(for inbox: InboxCards.Inbox) -> String {
        inbox.channel.requests.isEmpty ? "Message your team" : "Reply to \(lead(of: inbox))"
    }

    private static func lead(of inbox: InboxCards.Inbox) -> String {
        inbox.agents.first { $0.id == inbox.channel.id }?.name ?? "Lead"
    }

    var body: some View {
        ComposerPlaceholder(isListening: false, prompt: Self.prompt(for: inbox),
                            shortPrompt: inbox.channel.requests.isEmpty ? "Message" : "Reply")
    }
}

private struct InboxSendFace: View {
    let isActive: Bool
    var isSending = false

    var body: some View {
        Group {
            if isSending {
                ProgressView().frame(width: 32, height: 32)
            } else {
                Image(systemName: "arrow.up")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 32, height: 32)
                    .background(isActive ? Color.accentColor : Color(uiColor: .quaternaryLabel), in: Circle())
                    .foregroundStyle(isActive ? .white : .secondary)
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .accessibilityShowsLargeContentViewer()
    }
}

/// The lifted card's reply, on the channel's own draft, so leaving keeps what you typed. It takes the
/// focus as it lifts, and a choice that joins the reply goes in through its editor. Losing the focus,
/// a tap on the dimmed list or Escape lowers the card with the words kept. Send waits for the channel
/// list's connection, as the choices do.
struct InboxReplyField: View {
    let inbox: InboxCards.Inbox
    let cards: InboxCards
    @ViewState private var session: ComposerSession
    @ViewState private var showPhotos = false
    @ViewState private var photoItems: [PhotosPickerItem] = []
    @ViewState private var reattachingImageID: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(InboxCardKeyboard.self) private var keyboard: InboxCardKeyboard?

    /// Text that centers on the photo button and Send at one line, with the space below it outside
    /// the text view, as in the channel composer, so the caret never scrolls onto the field's edge.
    static let insets = UIEdgeInsets(top: 11, left: 4, bottom: 0, right: 4)
    /// A fill rather than glass, since the field sits on the card's content.
    static let fill = Color(uiColor: .tertiarySystemFill)
    static let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    init(inbox: InboxCards.Inbox, composer: ChannelComposerSession, cards: InboxCards) {
        self.inbox = inbox
        self.cards = cards
        _session = .init(initialValue: ComposerSession(composer: composer))
    }

    private var draft: ComposerDraft { session.draft }
    private var isSending: Bool { cards.sending?.target == inbox.target }
    private var canSend: Bool { session.canSend && !isSending }
    /// The photo picker and file importer take the focus without lowering the card.
    private var isPicking: Bool { showPhotos || reattachingImageID != nil }

    var body: some View {
        VStack(spacing: 0) {
            if !draft.attachments.isEmpty {
                ComposerImageStrip(draft: draft) { reattachingImageID = $0 }
            }
            if draft.isOverLimit || draft.error != nil {
                notice.padding(.horizontal, 12).padding(.top, 10)
            }
            HStack(alignment: .bottom, spacing: 0) {
                Button { showPhotos = true } label: { ComposerAttachmentLabel() }
                    .accessibilityLabel("Attach images and videos")
                    .accessibilityShowsLargeContentViewer()
                ZStack(alignment: .topLeading) {
                    if draft.text.isEmpty {
                        InboxReplyPrompt(inbox: inbox)
                            .padding(.leading, Self.insets.left)
                            .padding(.top, Self.insets.top)
                            .accessibilityHidden(true)
                    }
                    NativeComposerInput(
                        text: Bindable(draft).text, editor: session.editor, completionIsVisible: false,
                        onSend: send, onCompletionKey: { _ in false },
                        onPasteImages: { providers in for provider in providers { draft.attachProvider(provider) } },
                        onEscape: cards.lower, insets: Self.insets)
                }
                .padding(.bottom, Self.insets.top)
                Button(action: send) { InboxSendFace(isActive: canSend, isSending: isSending) }
                    .buttonStyle(.plain)
                    .disabled(!canSend || scenePhase != .active)
                    .accessibilityLabel("Send Reply")
            }
            .padding(.horizontal, 4)
        }
        .background(Self.fill, in: Self.shape)
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current)
        .fileImporter(isPresented: Binding(get: { reattachingImageID != nil }, set: { if !$0 { reattachingImageID = nil } }),
                      allowedContentTypes: [.image, .movie]) { [draft] result in
            if let id = reattachingImageID, case .success(let url) = result {
                Task { _ = await draft.reattach(id: id, from: url) }
            }
            reattachingImageID = nil
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            let session = session
            Task { await session.importPhotos(items) }
        }
        .onAppear {
            keyboard?.editor = session.editor
            if let words = cards.takeAddition(for: inbox.target) { session.addToReply(words) } else { session.editor.focus() }
        }
        .onChange(of: cards.addition) {
            if let words = cards.takeAddition(for: inbox.target) { session.addToReply(words) }
        }
        .onChange(of: isPicking) { _, picking in
            if !picking { session.editor.focus() }
        }
        .onChange(of: session.editor.isFocused) { was, isFocused in
            if was, !isFocused, !isPicking { cards.lower() }
        }
    }

    private var notice: some View {
        Label {
            Text(draft.isOverLimit ? "Messages are limited to 12,000 characters." : draft.error ?? "")
        } icon: {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func send() {
        guard canSend else { return }
        let session = session
        Task { await cards.send(inbox) { await session.send() } }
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
    func inboxCheck(_ check: CardChecks.Check?) -> some View {
        // The check's mark settles on the channel's own avatar, so handing back to it is invisible.
        ZStack {
            if let check {
                InboxCheckMark(check: check, avatar: self).transition(.identity)
            } else {
                self.transition(.identity)
            }
        }
    }

    /// Lifts the open card above the list from its row, which `inboxCardRow` marks, drawn by `lifted`,
    /// and rises above the keyboard. One tap on the dimmed list lowers it. Lowered, a card tapped open
    /// lands back on itself in the list, and once its reply sends, or lowered from Message, the card
    /// shrinks back into its row, drawn by `row`. Holds the list while lifted, and lowers and folds
    /// the open card when anything in `context` changes. Reports the list's visible area in global
    /// space to `bounds` while the card isn't lifted.
    func inboxCardList<Card: View, Row: View>(
        _ cards: InboxCards, targets: [ChannelTarget], bounds: Binding<CGRect>,
        endsWhenChanging context: [AnyHashable?],
        @ViewBuilder lifted: @escaping (_ target: ChannelTarget, _ maxHeight: CGFloat) -> Card,
        @ViewBuilder row: @escaping (_ target: ChannelTarget) -> Row
    ) -> some View {
        modifier(InboxCardList(cards: cards, targets: targets, bounds: bounds, context: context,
                               lifted: lifted, row: row))
    }

    /// The list row of `target`, which its card lifts from and lands back in, reaching `leading` and
    /// `trailing` past the row's sides like the card. It hides while the lifted card covers it.
    func inboxCardRow(_ target: ChannelTarget, cards: InboxCards, leading: CGFloat, trailing: CGFloat) -> some View {
        modifier(InboxCardRow(target: target, cards: cards, leading: leading, trailing: trailing))
    }
}

/// The row the lifted card rises from and lands back in, in global space. Only that row reports its
/// frame, from the moment its card lifts, so a card from Message draws straight over its row, and the
/// row never grows beneath it.
@MainActor @Observable private final class InboxCardHold {
    struct Row: Equatable {
        var target: ChannelTarget
        var frame: CGRect
    }

    var row: Row?

    func frame(of target: ChannelTarget?) -> CGRect? {
        row.flatMap { $0.target == target ? $0.frame : nil }
    }
}

private struct InboxCardRow: ViewModifier {
    let target: ChannelTarget
    let cards: InboxCards
    let leading: CGFloat
    let trailing: CGFloat
    @Environment(InboxCardHold.self) private var hold: InboxCardHold?

    func body(content: Content) -> some View {
        let isLifted = cards.isLifted && cards.opened == target
        let isLanding = cards.landing == target
        // A card that stays open lands on itself, so this copy stays hidden until the landing one is gone.
        let isCovered = (isLifted || isLanding && cards.opened == target) && hold?.frame(of: target) != nil
        content
            .animation(nil) { $0.opacity(isCovered ? 0 : 1) }
            .background {
                // A card lands back on its row, so the row reports until it has.
                if isLifted || isLanding {
                    // Measured inside the padding, since the padded view keeps the row's narrower frame.
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            hold?.row = .init(target: target, frame: frame)
                        }
                        .padding(.leading, -leading)
                        .padding(.trailing, -trailing)
                        .onDisappear {
                            if hold?.row?.target == target { hold?.row = nil }
                        }
                }
            }
    }
}

/// The lifted card's reply field, which the list puts the keyboard away from the moment the card stops
/// being lifted, however it leaves. The field would otherwise keep the focus until the card's motion
/// removes it, holding the keyboard up until the card lands.
@MainActor @Observable private final class InboxCardKeyboard {
    @ObservationIgnored weak var editor: ComposerEditor?
}

/// The inbox the list's lifted card shows, whose surface the list draws beneath it.
private struct InboxCardShown: PreferenceKey {
    static let defaultValue: InboxCards.Inbox? = nil
    static func reduce(value: inout InboxCards.Inbox?, nextValue: () -> InboxCards.Inbox?) {
        value = value ?? nextValue()
    }
}

private struct InboxCardList<Card: View, Row: View>: ViewModifier {
    let cards: InboxCards
    let targets: [ChannelTarget]
    @Binding var bounds: CGRect
    let context: [AnyHashable?]
    let lifted: (ChannelTarget, CGFloat) -> Card
    let row: (ChannelTarget) -> Row
    @ViewState private var hold = InboxCardHold()
    @ViewState private var keyboard = InboxCardKeyboard()
    /// The inbox the lifted card last showed. A card landing in its row is gone before its surface is,
    /// so the surface keeps its look.
    @ViewState private var shown: InboxCards.Inbox?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let target = cards.isLifted ? cards.opened : cards.landing
        content
            .environment(hold)
            // Leaving the app or the channel leaving the list only lowers the card.
            .cardList(isLifted: cards.isLifted, target: cards.opened, targets: targets, endsWhenChanging: [],
                      end: cards.lower) { list in
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if !cards.isLifted { bounds = frame }
                }
                if cards.isLifted {
                    // Puts the keyboard away, keeping the words, and opens nothing beneath.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: cards.lower)
                        .accessibilityHidden(true)
                }
                if let target, let frame = hold.frame(of: target) {
                    let row = frame.offsetBy(dx: -list.minX, dy: -list.minY)
                    // The list's visible area, above the keyboard, inside the safe area and any bar.
                    let room = CGRect(origin: .zero, size: list.size).insetBy(dx: 0, dy: 8)
                    CardLayout(placement: .init(row: row, room: room), x: row.minX, isLifted: cards.isLifted) {
                        landing(target, maxHeight: room.height)
                            .frame(width: row.width)
                    }
                    // The card is already there in its row, so it lifts without fading in. Only the
                    // keyboard moves it.
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    .environment(keyboard)
                }
            }
            .onChange(of: context) { cards.leave() }
            .onChange(of: cards.isLifted) { _, isLifted in
                if !isLifted { keyboard.editor?.resign() }
            }
    }

    /// The lifted card, or, as it lands, the card at rest while it's still open, or its row, with the
    /// check once it sends, which the card's shape clips as it shrinks onto the list's own. The card's
    /// surface sits outside the clip, so its shadow shows. The shadow fades as it lands, and so does the
    /// rest of the surface on the way to a row, which then shows through, while a card that stays open
    /// keeps its surface over its own hidden copy.
    private func landing(_ target: ChannelTarget, maxHeight: CGFloat) -> some View {
        let isOpen = cards.isLifted || cards.opened == target
        // The card lands about 0.2 seconds into its shrink, as the talk card does, and Reduce Motion's
        // shrink is over by then.
        let lands = reduceMotion ? CardMotion.sent.animation(reduceMotion: true) : .easeOut(duration: 0.2).delay(0.2)
        let fades = isOpen ? nil : lands
        return ZStack(alignment: .top) {
            if isOpen {
                lifted(target, maxHeight)
                    // A view that arrives as the card moves would start where it ends up, not on the card.
                    .geometryGroup()
                    // A leaving view fades where it was, so the card's words go at once as it shrinks.
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            } else {
                row(target)
                    .environment(\.cardMarkTaps, false)
            }
        }
        .clipShape(CardShape())
        .backgroundPreferenceValue(InboxCardShown.self) { inbox in
            let inbox = inbox ?? shown
            CardSurface(surface: inbox?.surface ?? .agent, tint: inbox?.tint(in: colorScheme) ?? .secondary,
                        base: isOpen, wash: isOpen, edge: isOpen, shadow: cards.isLifted,
                        animations: .init(base: fades, wash: fades, edge: fades, shadow: cards.isLifted ? nil : lands))
        }
        .onPreferenceChange(InboxCardShown.self) { inbox in
            if let inbox { shown = inbox }
        }
        .accessibilityAddTraits(cards.isLifted ? .isModal : [])
        .accessibilityHidden(!cards.isLifted)
        .allowsHitTesting(cards.isLifted)
    }
}

/// The card's mark on a row whose card has just shrunk into it. The row only now draws it, so it
/// starts on the channel's avatar and swaps to the check once it's on screen.
private struct InboxCheckMark<Avatar: View>: View {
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
