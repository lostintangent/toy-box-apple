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
/// which stays in thumb reach, showing fewer lines when larger text leaves it short. Tapping the reply
/// lifts the card above the dimmed list and the keyboard, where its `isLifted` copy edits it, and
/// putting the keyboard away lands that copy back on it. Once you've read through a card you tapped
/// open, with nothing typed, it folds back into its row at once, as a sent one does. One from Message
/// shows only what's for you.
struct InboxCard: View {
    /// How far the card's sides sit outside the row's content.
    static let margin: CGFloat = 12
    /// The mark's column and its gap, where the messages' dots sit, so their words line up with the name.
    static let column: CGFloat = 28 + 12
    /// How a message fades into the card, and how the rest of it moves as one comes or goes.
    static let messageFade = Animation.easeOut(duration: 0.2)
    /// How a read message fades out of the card, in half the time the rest moves, so the line sliding
    /// up over it shows only a faint ghost of it.
    static let messageLeave = Animation.easeOut(duration: 0.1)
    /// How the open card grows or shrinks as a message reaches it or a read leaves some, with their
    /// fade, so Reduce Motion snaps both.
    static var resize: Animation? { UIAccessibility.isReduceMotionEnabled ? nil : messageFade }

    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    let now: Date
    /// Whether this is the list's lifted copy, which draws as the card at rest once the list lowers it.
    var isLifted = false
    /// The tallest the card can be and still fit in the list's visible area.
    let maxHeight: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The inbox the card last showed before it began to fold.
    @ViewState private var held: InboxCards.Inbox?

    var body: some View {
        // A read here folds the card as it reads, so this folds one read anywhere else.
        let isReadThrough = !isLifted && cards.isReadThrough(inbox, on: catalog)
        let isFolding = !isLifted && cards.isFolding(inbox, on: catalog)
        let shown = isFolding ? held ?? inbox : inbox
        let messages = shown.messages
        let composer = cards.composer(for: inbox, on: catalog)
        InboxCardColumn(maxHeight: maxHeight - Self.margin * 2, least: Self.fade * 2 + Self.gap) {
            heading(shown.channel)
            Group {
                if !messages.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            ForEach(messages) { message in
                                InboxCardMessage(message: message, inbox: shown, catalog: catalog, cards: cards, now: now)
                                    .transition(.asymmetric(insertion: .opacity, removal: leaving))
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
            .animation(reduceMotion ? nil : Self.messageFade, value: messages.map(\.id))
            InboxReplyField(inbox: shown, composer: composer, cards: cards, isEditing: isUp)
                .padding(.leading, Self.column)
                .padding(.top, 12)
                .layoutValue(key: InboxCardColumn.Shrinks.self, value: true)
        }
        // The card reaches `margin` past its row on each side, so its content keeps the row's edges.
        .padding(Self.margin)
        // A lifted card's surface comes from the list, so it rides the card's shrink into its row.
        .background {
            if !isLifted { CardSurface(waiting: shown.isWaiting) }
        }
        .preference(key: InboxCardWaits.self, value: isLifted ? inbox.isWaiting : nil)
        // The lifted copy leaves as its card lands in a row. Anything in it that animated on the way out,
        // like a sent card's messages, would hold it over the row until the landing ends.
        .transaction { if isLifted && cards.opened != inbox.target { $0.animation = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(inbox.channel.name) inbox")
        .accessibilityAction(.escape, stepBack)
        .onChange(of: inbox, initial: true) { _, inbox in
            if !isFolding { held = inbox }
        }
        .onChange(of: isReadThrough, initial: true) { _, isReadThrough in
            if isReadThrough { cards.fold(inbox.target) }
        }
    }

    /// Whether the card is up for its reply, as the lifted copy while the list holds it there.
    private var isUp: Bool { isLifted && cards.isLifted }

    /// How a read message leaves, which its own animation would play even under Reduce Motion.
    private var leaving: AnyTransition { reduceMotion ? .opacity : .opacity.animation(Self.messageLeave) }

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

/// One message for you, whose mark sits under the row's avatar. Tapping it reads the channel through
/// it, and it leaves with every message before it. Its own view, so typing a reply redraws none of them.
private struct InboxCardMessage: View {
    let message: ChannelMessage
    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    let now: Date

    var body: some View {
        InboxMessageRow(
            message: message, inbox: inbox, catalog: catalog, style: Self.style, now: now,
            onRead: { cards.read(through: message.sequence, in: inbox, on: catalog) },
            onChoose: { choice in Task { await cards.choose(choice, answering: message.sequence, in: inbox, on: catalog) } }
        ) { surface in
            TranscriptBody(text: message.text, agents: inbox.agents, baseURL: catalog.api.baseURL, surface: surface)
        } attachments: {
            TranscriptRequestAttachments(message: message, agents: inbox.agents, api: catalog.api)
        }
    }

    private static let style = InboxMessageStyle(
        gutter: InboxCard.column, mark: 28, dot: 10, symbol: .footnote.weight(.semibold), body: .body,
        caption: .footnote, avatar: 18, label: .primary, secondary: ChannelInk.secondary,
        bubble: (spacing: 10, inset: 12), choices: (spacing: 8, font: .footnote))
}

/// Stacks the card's heading, messages and reply within `maxHeight`. The reply, marked `Shrinks`, fits
/// what's left after `least` of messages, and the messages, marked `GivesWay`, take whatever the rest
/// leaves, going under `least` only when the reply at one line with its photos and notice whole can't
/// fit, and leaving before those scroll. It sizes them all in one pass, so messages that fit never start
/// collapsed.
private struct InboxCardColumn: Layout {
    struct GivesWay: LayoutValueKey {
        static let defaultValue = false
    }

    struct Shrinks: LayoutValueKey {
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
        let natural = zip(subviews, subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height })
        let fixed = natural.reduce(0) { $0 + ($1.0[GivesWay.self] || $1.0[Shrinks.self] ? 0 : $1.1) }
        let messages = natural.reduce(0) { $0 + ($1.0[GivesWay.self] ? min($1.1, least) : 0) }
        let reply = ProposedViewSize(width: width, height: max(0, maxHeight - fixed - messages))
        let heights = natural.map { subview, height in
            guard subview[Shrinks.self] else { return height }
            let fit = subview.dimensions(in: reply)
            return min(height, max(fit.height, fit[.inboxReplyWhole]))
        }
        let room = maxHeight - zip(subviews, heights).reduce(0) { $0 + ($1.0[GivesWay.self] ? 0 : $1.1) }
        return zip(subviews, heights).map { subview, height in
            if subview[GivesWay.self] { return min(height, max(0, room)) }
            guard subview[Shrinks.self], room < 0 else { return height }
            return subview.sizeThatFits(.init(width: width, height: max(0, height + room))).height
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

/// The card's reply on the channel's own draft, so leaving keeps what you typed. The card at rest and
/// its lifted copy show the same field, so lifting changes only the keyboard. At rest, the words lift
/// the card, so reading never raises the keyboard, and the photo button lifts it with Photos open.
/// Lifted, it takes the focus, and a choice that joins the reply goes in through its editor. Losing the
/// focus, a tap on the dimmed list or Escape lowers the card with the words kept. Send works from
/// either and waits for the channel list's connection, as the choices do.
struct InboxReplyField: View {
    let inbox: InboxCards.Inbox
    let composer: ChannelComposerSession
    let cards: InboxCards
    /// Whether this is the lifted card's field, with the keyboard up for it.
    let isEditing: Bool
    @ViewState private var showPhotos = false
    @ViewState private var photoItems: [PhotosPickerItem] = []
    @ViewState private var reattachingImageID: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(InboxCardHold.self) private var hold

    /// Text that centers on the photo button and Send at one line, with the space below it outside
    /// the text view, as in the channel composer, so the caret never scrolls onto the field's edge.
    static let insets = UIEdgeInsets(top: 11, left: 4, bottom: 0, right: 4)
    /// A fill rather than glass, since the field sits on the card's content.
    static let fill = Color(uiColor: .tertiarySystemFill)
    static let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    private var session: ComposerSession {
        hold.session(for: composer, isOpen: cards.opened == inbox.target || cards.landing == inbox.target)
    }
    private var draft: ComposerDraft { composer.draft }
    private var canSend: Bool { session.canSend }
    /// The photo picker and file importer take the focus without lowering the card.
    private var isPicking: Bool { showPhotos || reattachingImageID != nil }

    var body: some View {
        let session = session
        InboxReplyStack {
            if !draft.attachments.isEmpty || hasNotice {
                ViewThatFits(in: .vertical) {
                    accessories
                    ScrollView { accessories }
                        .scrollBounceBehavior(.basedOnSize)
                        .scrollIndicatorsFlash(onAppear: true)
                }
            }
            HStack(alignment: .bottom, spacing: 0) {
                // The card at rest is a list row, where a default button takes the whole row's taps.
                Button(action: attach) { ComposerAttachmentLabel() }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Attach images and videos")
                    .accessibilityShowsLargeContentViewer()
                if isEditing {
                    ZStack(alignment: .topLeading) {
                        if draft.text.isEmpty {
                            prompt.accessibilityHidden(true)
                        }
                        NativeComposerInput(
                            text: Bindable(draft).text, editor: session.editor, completionIsVisible: false,
                            onSend: send, onCompletionKey: { _ in false },
                            onPasteImages: { providers in for provider in providers { draft.attachProvider(provider) } },
                            onEscape: cards.lower, insets: Self.insets)
                    }
                    .padding(.bottom, Self.insets.top)
                } else {
                    words
                }
                Button(action: send) { ComposerSendLabel(isActive: canSend) }
                    .buttonStyle(.plain)
                    .disabled(!canSend || scenePhase != .active)
                    .accessibilityLabel("Send Reply")
                    .accessibilityShowsLargeContentViewer()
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
            Task { await session.importPhotos(items) }
        }
        // The lifted copy stays through its landing, so it can lift again without appearing again.
        .onChange(of: isEditing, initial: true) { _, isEditing in
            guard isEditing else { return }
            if hold.takeOpensPhotos() {
                showPhotos = true
            } else if let words = cards.takeAddition(for: inbox.target) {
                session.addToReply(words)
            } else {
                session.editor.focus()
            }
        }
        .onChange(of: cards.addition) {
            if isEditing, let words = cards.takeAddition(for: inbox.target) { session.addToReply(words) }
        }
        .onChange(of: isPicking) { _, picking in
            if isEditing, !picking { session.editor.focus() }
        }
        .onChange(of: session.editor.isFocused) { was, isFocused in
            if isEditing, was, !isFocused, !isPicking { cards.lower() }
        }
    }

    private var prompt: some View {
        InboxReplyPrompt(inbox: inbox)
            .padding(.leading, Self.insets.left)
            .padding(.top, Self.insets.top)
    }

    /// The words at rest, in the text view's layout, so lifting moves none of them.
    private var words: some View {
        Button { cards.lift(inbox.target) } label: {
            ZStack(alignment: .topLeading) {
                if draft.text.isEmpty {
                    prompt
                }
                ComposerRestingText(text: draft.text, selection: session.editor.selection, insets: Self.insets)
            }
            .padding(.bottom, Self.insets.top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(draft.text.isEmpty ? InboxReplyPrompt.prompt(for: inbox) : "Reply")
        .accessibilityValue(draft.text)
        .accessibilityHint("Edits your reply")
        .accessibilityIdentifier("inbox-reply")
    }

    private var hasNotice: Bool { draft.isOverLimit || draft.error != nil }

    private var accessories: some View {
        VStack(spacing: 0) {
            if hasNotice {
                notice.padding(.horizontal, 12).padding(.vertical, 8)
            }
            if !draft.attachments.isEmpty {
                ComposerImageStrip(draft: draft) { reattachingImageID = $0 }
            }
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

    /// Lifted, Photos opens over the field. At rest, the card lifts and its lifted copy opens it.
    private func attach() {
        if isEditing {
            showPhotos = true
        } else {
            cards.lift(inbox.target)
            if cards.isLifted { hold.opensPhotos() }
        }
    }

    private func send() {
        guard canSend else { return }
        let session = session
        Task { await session.send { cards.takeReply(from: inbox) } }
    }
}

/// The reply's notice and photos above its words and Send. Short of room, the words drop lines down to
/// one before the notice and photos scroll, so Send stays in reach. Its `inboxReplyWhole` guide is its
/// height at one line with them whole, so the card's messages can give way before they scroll.
private struct InboxReplyStack: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: heights(subviews, width: width, height: proposal.height).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights(subviews, width: bounds.width, height: bounds.height)) {
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: height))
            y += height
        }
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .inboxReplyWhole, let words = subviews.last else { return nil }
        let line = words.sizeThatFits(.init(width: bounds.width, height: 0)).height
        return bounds.minY + subviews.dropLast().reduce(line) {
            $0 + $1.sizeThatFits(.init(width: bounds.width, height: nil)).height
        }
    }

    /// The words take one line, the photos and notice what's left up to their whole height, and the
    /// words the rest.
    private func heights(_ subviews: Subviews, width: CGFloat, height: CGFloat?) -> [CGFloat] {
        guard let words = subviews.last else { return [] }
        let line = words.sizeThatFits(.init(width: width, height: 0)).height
        let room = (height ?? .infinity) - line
        let accessories = subviews.dropLast().map { subview in
            let natural = subview.sizeThatFits(.init(width: width, height: nil)).height
            // Half a point of slack keeps a height summed from them from scrolling them.
            return natural < room + 0.5 ? natural : max(0, room)
        }
        let left = height.map { max(0, $0 - accessories.reduce(0, +)) }
        return accessories + [words.sizeThatFits(.init(width: width, height: left)).height]
    }
}

private extension VerticalAlignment {
    enum InboxReplyWhole: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
    }

    static let inboxReplyWhole = VerticalAlignment(InboxReplyWhole.self)
}

private extension CardSurface {
    /// A card that waits for you wears the request's wash, and one with only messages the agent bubble's.
    init(waiting: Bool, base: Bool = false, wash: Bool = true, edge: Bool = true, shadow: Bool = false,
         animations: Animations = Animations()) {
        self.init(surface: waiting ? .pendingAgent : .agent, tint: waiting ? .orange : .secondary, base: base,
                  wash: wash, edge: edge, shadow: shadow, animations: animations)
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
    /// the open card when anything in `context` changes or its row leaves `targets`. Reports the list's
    /// visible area in global space to `bounds` while the card isn't lifted.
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

/// What the list holds for its open card. Its row reports its frame in global space, from the moment
/// its card lifts, so a card from Message draws straight over its row, and the row never grows beneath
/// it. Its copy at rest and its lifted copy share its reply, which ends once its card has closed, so a
/// card opened again starts at the draft's end, as the channel's composer does, whatever the channel
/// did to its words meanwhile. Photos still arriving count on the draft, so they hold every Send until
/// they land. The list puts the keyboard away the moment the card stops being lifted, however it
/// leaves, since the field would otherwise keep the focus until the card's motion removes it, holding
/// the keyboard up until the card lands.
@MainActor @Observable private final class InboxCardHold {
    struct Row: Equatable {
        var target: ChannelTarget
        var frame: CGRect
    }

    var row: Row?
    @ObservationIgnored private var session: ComposerSession?
    @ObservationIgnored private var photosRequested = false

    func frame(of target: ChannelTarget?) -> CGRect? {
        row.flatMap { $0.target == target ? $0.frame : nil }
    }

    /// The open card's session. A card on its way out after its reply ended gets one of its own, so
    /// nothing it does outlasts it.
    func session(for composer: ChannelComposerSession, isOpen: Bool) -> ComposerSession {
        if let session, session.composer === composer { return session }
        let session = ComposerSession(composer: composer)
        if isOpen { self.session = session }
        return session
    }

    /// Asks the lifted copy to open Photos as it lifts.
    func opensPhotos() { photosRequested = true }

    func takeOpensPhotos() -> Bool {
        defer { photosRequested = false }
        return photosRequested
    }

    /// Puts the keyboard away, and drops a Photos request that a lift ended before its copy arrived.
    func resign() {
        photosRequested = false
        session?.editor.resign()
    }

    func end() {
        session = nil
        photosRequested = false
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

/// Whether the list's lifted card waits for you, which its surface beneath it shows.
private struct InboxCardWaits: PreferenceKey {
    static let defaultValue: Bool? = nil
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) {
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
    /// Whether the lifted card last waited for you. A card landing in its row is gone before its
    /// surface is, so the surface keeps its look.
    @ViewState private var waited = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let target = cards.isLifted ? cards.opened : cards.landing
        content
            .environment(hold)
            // Leaving the app only lowers the card. Its channel leaving the list, as when its server
            // collapses, ends it, so it holds no order while it's out of sight.
            .cardList(isLifted: cards.isLifted, target: cards.opened, targets: targets, endsWhenChanging: context,
                      end: cards.leave, lower: cards.lower) { list in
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
                    .environment(hold)
                }
            }
            .onChange(of: cards.isLifted) { _, isLifted in
                if !isLifted { hold.resign() }
            }
            .onChange(of: cards.opened == nil && cards.landing == nil) { _, ends in
                if ends { hold.end() }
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
        .backgroundPreferenceValue(InboxCardWaits.self) { waits in
            CardSurface(waiting: waits ?? waited, base: isOpen, wash: isOpen, edge: isOpen, shadow: cards.isLifted,
                        animations: .init(base: fades, wash: fades, edge: fades, shadow: cards.isLifted ? nil : lands))
        }
        .onPreferenceChange(InboxCardWaits.self) { waits in
            if let waits { waited = waits }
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

/// A list row and the card it opens into, which resizes with the messages' fade as a message reaches
/// the open card or a read here or elsewhere leaves some, since those come with no animation. A read
/// through all of them folds it on the spring.
struct InboxCardResizingRow<Content: View>: View {
    let isCardOut: Bool
    /// The inbox's tally, from `InboxCardRowStack.tally(of:)`.
    let tally: Int?
    @ViewBuilder let content: Content
    /// The tally the row last resized to, which catches up with `tally` once its change has come.
    @ViewState private var resized: Int?

    init(isCardOut: Bool, tally: Int?, @ViewBuilder content: () -> Content) {
        self.isCardOut = isCardOut
        self.tally = tally
        self.content = content()
        _resized = ViewState(initialValue: tally)
    }

    var body: some View {
        InboxCardRowStack(isCardOut: isCardOut, tally: tally) { content }
            // `.transaction(value: tally)` misses about 1 in 4 changes once the list sizes the row, and
            // the row's own `withAnimation` never reaches it, so this compares the tally instead.
            .transaction {
                if isCardOut, tally != nil, tally != resized, let resize = InboxCard.resize {
                    $0.animation = resize
                }
            }
            .onChange(of: tally) { _, tally in resized = tally }
    }
}

/// A list row and the card it opens into, at its top, as tall as the one leaving at first and as the
/// one arriving once the card has opened or folded. The list sizes its cell to it on every frame, so
/// the rows below move with the card and the row's clip, which the card fills, opens and closes from
/// its top. A message arriving in the open card, or a read that leaves some, resizes it the same way,
/// from the height it had then.
struct InboxCardRowStack: Layout {
    struct IsCard: LayoutValueKey {
        static let defaultValue = false
    }

    /// The row's last heights as a row and as its card, and the change its card is resizing with. A
    /// view on its way out leaves the layout at once, though it still draws, so its height stays here.
    struct Heights {
        var row: CGFloat?
        var card: CGFloat?
        var change: Change?
    }

    /// A message reaching the open card or a read taking some from it, kept from when it came, so the
    /// card resizes from the height it had then, and one on top of it resizes from where that one was.
    struct Change {
        /// The card's height as it came.
        var from: CGFloat
        /// The inbox's tally as it came, partway through any change before it.
        var start: CGFloat
        /// The inbox's tally with it.
        var end: CGFloat

        /// How far the card has resized, from 0 to 1, as `tally` moves from `start` to `end`. One that
        /// came without an animation has already played.
        func growth(at tally: CGFloat) -> CGFloat {
            end != start ? min(max((tally - start) / (end - start), 0), 1) : 1
        }

        func height(at tally: CGFloat, card: CGFloat) -> CGFloat {
            from + (card - from) * growth(at: tally)
        }
    }

    /// How far the row is from its row, at 0, to its card, at 1.
    var progress: CGFloat
    /// The inbox's tally, from `tally(of:)`, or 0 once it's empty.
    var tally: CGFloat
    /// The tally once its change has played, which an animation never interpolates.
    private let tallied: CGFloat

    init(isCardOut: Bool, tally: Int?) {
        progress = isCardOut ? 1 : 0
        self.tally = CGFloat(tally ?? 0)
        tallied = self.tally
    }

    /// A number that rises as a message reaches `channel`'s inbox and as a read takes any from it, or
    /// nil once nothing's left there. A read can leave an older request newest, so it counts the
    /// newest message read through instead.
    static func tally(of channel: Channel) -> Int? {
        guard let newest = channel.inbox.last?.sequence else { return nil }
        return channel.seenThrough + max(channel.seenThrough, newest)
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, tally) }
        set { (progress, tally) = (newValue.first, newValue.second) }
    }

    func makeCache(subviews: Subviews) -> Heights { Heights() }

    // Rebuilding the cache as the card leaves would lose the height it folds from.
    func updateCache(_ cache: inout Heights, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Heights) -> CGSize {
        let previous = cache.card
        var width: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(proposal)
            width = max(width, size.width)
            if subview[IsCard.self] { cache.card = size.height } else { cache.row = size.height }
        }
        if cache.change?.end != tallied, let previous {
            let from = cache.change?.height(at: tally, card: previous) ?? previous
            cache.change = Change(from: from, start: tally, end: tallied)
        }
        let row = cache.row ?? cache.card ?? 0
        let card = cache.card.map { cache.change?.height(at: tally, card: $0) ?? $0 } ?? row
        return CGSize(width: proposal.width ?? width, height: row + (card - row) * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Heights) {
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}
