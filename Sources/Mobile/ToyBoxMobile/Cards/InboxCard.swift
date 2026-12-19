import ToyBoxClient
import ToyBoxKit
import PhotosUI
import SwiftUI
import ToyBoxUI
import ToyBoxWidgetViews
import UIKit
import UniformTypeIdentifiers

/// A channel's inbox, lifted over the dimmed channel list from its marked row: its heading, whose name
/// steps back and whose › opens the channel, each message for you, oldest first, then the
/// channel's reply. The card is never taller than `maxHeight`, so its messages scroll above the reply,
/// which stays in thumb reach, showing fewer lines when larger text leaves it short. Tapping the reply
/// raises the keyboard, and the card rises above it. Once you've read through a card you tapped open,
/// with nothing typed, it folds back into its row at once, as a sent one does. One from Message shows
/// only what's for you. A channel with a widget has it as a page of its own, under a switch while the
/// inbox has something too, and its card opens on the inbox when that has something and on the widget
/// otherwise. The widget's buttons send as the reply does.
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

    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    let now: Date
    /// The tallest the card can be and still fit in the list's visible area.
    let maxHeight: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(InboxCardHold.self) private var hold: InboxCardHold?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var headingFocused: Bool
    /// The inbox the card last showed before it began to fold.
    @ViewState private var held: InboxCards.Inbox?
    /// The page the card opened on or was switched to, which it shows while it has it, so a message
    /// arriving never turns it away from the widget.
    @ViewState private var page: InboxCards.Inbox.Page

    init(inbox: InboxCards.Inbox, catalog: ChannelCatalogStore, cards: InboxCards, now: Date, maxHeight: CGFloat) {
        self.inbox = inbox
        self.catalog = catalog
        self.cards = cards
        self.now = now
        self.maxHeight = maxHeight
        _page = ViewState(initialValue: inbox.pages.first ?? .inbox)
    }

    var body: some View {
        // A sent card's words go the moment it lands, so they aren't laid out again on their way out.
        // Reduce Motion fades the card where it is, words and all.
        if reduceMotion || cards.landing != inbox.target {
            content
        }
    }

    @ViewBuilder private var content: some View {
        let isFolding = cards.isFolding(inbox, on: catalog)
        let shown = isFolding ? held ?? inbox : inbox
        let messages = shown.messages
        let pages = shown.pages
        let current = pages.contains(page) ? page : pages.first ?? .inbox
        // A card with a widget spaces its switch and pages apart, which a card of messages alone keeps close.
        let gap = shown.widget == nil ? Self.gap : Self.pageGap
        let composer = cards.composer(for: inbox, on: catalog)
        InboxCardColumn(maxHeight: maxHeight - Self.margin * 2, least: Self.fade * 2 + gap) {
            VStack(alignment: .leading, spacing: 12) {
                heading(shown.channel)
                if pages.count > 1 {
                    InboxPagePicker(inbox: shown, page: Binding {
                        page
                    } set: { page in
                        hold?.switchPage(of: inbox.target)
                        self.page = page
                    }
                    .animation(reduceMotion ? nil : Self.messageFade))
                        .padding(.leading, Self.column)
                }
            }
            Group {
                switch current {
                case .inbox where !messages.isEmpty:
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
                    .padding(.top, gap)
                case .widget:
                    if let widget = shown.widget {
                        InboxCardWidget(file: widget, inbox: shown, catalog: catalog, cards: cards, fade: Self.fade)
                            .padding(.top, gap)
                    }
                default:
                    EmptyView()
                }
            }
            // Messages fade as they leave, so you see what a tap read.
            .animation(reduceMotion ? nil : Self.messageFade, value: messages.map(\.id))
            InboxReplyField(inbox: shown, composer: composer, cards: cards, isEditing: isUp)
                .padding(.leading, Self.column)
                .padding(.top, shown.widget == nil ? 12 : Self.pageGap)
        }
        // The card reaches `margin` past its row on each side, so its content keeps the row's edges.
        .padding(Self.margin)
        // The card's surface comes from the list, so it rides the card's fold into its row. A sent
        // card's words are gone as it lands, so its surface keeps the look it had.
        .preference(key: InboxCardWaits.self,
                    value: cards.landing == inbox.target ? nil : shown.channel.attention == .waiting)
        // Anything in a card on its way back into its row that animated on the way, like a sent card's
        // messages, would hold it over the row until its motion ends.
        .transaction { if cards.opened != inbox.target { $0.animation = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(inbox.channel.name) inbox")
        .accessibilityAction(.escape, cards.back)
        .onChange(of: inbox, initial: true) { _, inbox in
            if !isFolding { held = inbox }
        }
        // An inbox read elsewhere leaves the card on its widget, where a message arriving later keeps it.
        .onChange(of: inbox.pages) { _, pages in
            if !pages.contains(page), let first = pages.first { page = first }
        }
        // A read here folds the card as it reads, so this folds one read anywhere else. One already
        // folding isn't open, so folding it again does nothing.
        .onChange(of: isFolding, initial: true) { _, isFolding in
            if isFolding { cards.fold(inbox.target) }
        }
        // A card tapped open starts VoiceOver at its heading. Message's starts at its reply.
        .onChange(of: cards.opened == inbox.target, initial: true) { _, isOpen in
            if isOpen, !cards.isReplyFocused { headingFocused = true }
        }
    }

    /// Whether the card is up for its reply, with the keyboard up for it.
    private var isUp: Bool { cards.isReplyFocused && cards.opened == inbox.target }

    /// How a read message leaves, which its own animation would play even under Reduce Motion.
    private var leaving: AnyTransition { reduceMotion ? .opacity : .opacity.animation(Self.messageLeave) }

    /// The height of the messages' fade, one line of body text.
    private static var fade: CGFloat { UIFont.preferredFont(forTextStyle: .body).lineHeight }
    /// The space between the heading and the messages.
    private static let gap: CGFloat = 8
    /// The space above and below a page in a card with a widget.
    private static let pageGap: CGFloat = 16

    /// The channel's mark and name, where the row had them, which step back, putting the keyboard away
    /// and then folding the card into its row, then its time and ›, which open the channel.
    private func heading(_ channel: Channel) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(action: cards.back) {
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
            .accessibilityHint(isUp && !cards.isMessaging ? "Dismisses the keyboard" : "Collapses the inbox")
            .accessibilityFocused($headingFocused)
            Button { model.selection = inbox.target } label: {
                // The card is the only way to its channel, so its › shows even where rows draw none.
                ChannelSidebarRow.Activity(channel: channel, now: now, isCollapsed: true)
                    .contentShape(.interaction, InboxCardHeadingTarget(leading: 8, trailing: Self.margin))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open channel")
        }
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

/// Stacks the card's heading, any messages and the reply within `maxHeight`. The reply fits what's left
/// after `least` of messages, and the messages take whatever the rest leaves, going under `least` only
/// when the reply at one line with its photos and notice whole can't fit, and leaving before those
/// scroll. It sizes them all in one pass, so messages that fit never start collapsed.
private struct InboxCardColumn: Layout {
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

    /// The heading's height, the messages' if there are any, then the reply's.
    private func heights(_ subviews: Subviews, width: CGFloat) -> [CGFloat] {
        let natural = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
        let (heading, messages, reply) = (natural[0], natural.dropFirst().dropLast(), subviews[subviews.count - 1])
        let left = max(0, maxHeight - heading - min(messages.first ?? 0, least))
        let fit = reply.dimensions(in: .init(width: width, height: left))
        let wanted = min(natural[natural.count - 1], max(fit.height, fit[.inboxReplyWhole]))
        let room = maxHeight - heading - wanted
        let shown = room < 0 ? reply.sizeThatFits(.init(width: width, height: max(0, wanted + room))).height : wanted
        return [heading] + messages.map { min($0, max(0, room)) } + [shown]
    }
}

/// The channel's widget as its card's page, every block whole, scrolling with the card when larger text
/// makes it taller than the room. The card loads it again as it opens, drawing its last load at once,
/// and its buttons send as the reply does.
private struct InboxCardWidget: View {
    let file: ChannelWidgetFile
    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    let fade: CGFloat
    @Environment(AppModel.self) private var model
    @ViewState private var isLoading = true

    var body: some View {
        let loaded = model.widgets?.loaded(file)
        Group {
            switch loaded?.widget {
            case .success(let widget)?:
                ScrollView {
                    ChannelWidgetPage(widget, staleSince: loaded?.isStale == true ? loaded?.fetchedAt : nil,
                                      images: loaded?.images ?? [:]) { button in
                        Button(button.title) { Task { await cards.send(button, in: inbox, on: catalog) } }
                    }
                    .padding(.leading, InboxCard.column)
                }
                .modifier(InboxCardScroll(fade: fade))
            case .failure(let problem)?:
                status("This widget can't be shown", detail: problem.description)
            case nil:
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    status("Can't connect", detail: file.title)
                }
            }
        }
        .accessibilityIdentifier("inbox-card-widget")
        .task(id: file) {
            await model.widgets?.load(file)
            isLoading = false
        }
    }

    private func status(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.footnote).foregroundStyle(ChannelInk.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, InboxCard.column)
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

/// The card's reply on the channel's own draft, so leaving keeps what you typed. Lifting it changes only
/// the keyboard. At rest, the words lift it, so reading never raises the keyboard, and the photo button
/// lifts it with Photos open. Lifted, it takes the focus, and a choice that joins the reply goes in
/// through its editor. Losing the focus or Escape puts the keyboard away with the words kept, and a tap
/// on the dimmed list folds the card. Send works either way and waits for the channel list's
/// connection, as the choices do.
struct InboxReplyField: View {
    let inbox: InboxCards.Inbox
    let composer: ChannelComposerSession
    let cards: InboxCards
    /// Whether the card is lifted for its reply, with the keyboard up for it.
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
        .onChange(of: isEditing, initial: true) { _, isEditing in
            guard isEditing, !showPhotos else { return }
            if let words = cards.takeAddition(for: inbox.target) {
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
        Button { cards.focusReply(inbox.target) } label: {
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

    /// Photos opens over the field, lifting it first at rest, and the keyboard comes up once it closes.
    private func attach() {
        if !isEditing { cards.focusReply(inbox.target) }
        showPhotos = cards.isReplyFocused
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

    /// Lifts the open card over the dimmed list from its row, which `inboxCardRow` marks, drawn by
    /// `card`, and rises above the keyboard. One tap on the dimmed list folds it. It folds back into
    /// its row, drawn by `row`, and once its reply sends, or lowered from Message, it shrinks back into
    /// it, with the check. Holds the list while it's open, and folds it when anything in `context`
    /// changes or its row leaves `targets`. Reports the list's visible area in global space to `bounds`
    /// while no card is open.
    func inboxCardList<Card: View, Row: View>(
        _ cards: InboxCards, targets: [ChannelTarget], bounds: Binding<CGRect>,
        endsWhenChanging context: [AnyHashable?],
        @ViewBuilder card: @escaping (_ target: ChannelTarget, _ maxHeight: CGFloat) -> Card,
        @ViewBuilder row: @escaping (_ target: ChannelTarget) -> Row
    ) -> some View {
        modifier(InboxCardList(cards: cards, targets: targets, bounds: bounds, context: context,
                               card: card, row: row))
    }

    /// The list row of `target`, which its card lifts from and closes back into, reaching `leading` and
    /// `trailing` past the row's sides like the card. It hides while the card covers it, and VoiceOver
    /// returns to it once the card has closed in the list.
    func inboxCardRow(_ target: ChannelTarget, cards: InboxCards, leading: CGFloat, trailing: CGFloat) -> some View {
        modifier(InboxCardRow(target: target, cards: cards, leading: leading, trailing: trailing))
    }
}

/// What the list holds for its open card. Its row reports its frame in global space from the moment its
/// card opens until the card is back in it, which the card grows from and closes into. Its reply ends
/// once the card has closed, so a card opened again starts at the draft's end, as the channel's
/// composer does, whatever the channel did to its words meanwhile. Photos still arriving count on the
/// draft, so they hold every Send until they land. The list puts the keyboard away the moment the card
/// stops being lifted, however it closes, since the field would otherwise keep the focus until the
/// card's motion removes it, holding the keyboard up until the card has closed.
@MainActor @Observable private final class InboxCardHold {
    struct Row: Equatable {
        var target: ChannelTarget
        var frame: CGRect
    }

    var row: Row?
    /// The row whose card has grown over the list. Its first frame draws as the row, so it grows from
    /// there in the card's own spring.
    var grown: ChannelTarget?
    /// The open card that switched pages, and its height as it first did, which places its top from
    /// then on, so its heading and switch never move from under the finger.
    var switched: (target: ChannelTarget, height: CGFloat)?
    /// The lifted card's height as last laid out.
    @ObservationIgnored var height: CGFloat = 0
    /// False once the card closes because the person went somewhere else, so VoiceOver stays there.
    var returnsFocus = true
    @ObservationIgnored private var session: ComposerSession?

    func frame(of target: ChannelTarget?) -> CGRect? {
        row.flatMap { $0.target == target ? $0.frame : nil }
    }

    /// Holds `target`'s card where it is as it switches pages.
    func switchPage(of target: ChannelTarget) {
        if switched?.target != target { switched = (target, height) }
    }

    /// The open card's session. A card on its way out after its reply ended gets one of its own, so
    /// nothing it does outlasts it.
    func session(for composer: ChannelComposerSession, isOpen: Bool) -> ComposerSession {
        if let session, session.composer === composer { return session }
        let session = ComposerSession(composer: composer)
        if isOpen { self.session = session }
        return session
    }

    func resign() {
        session?.editor.resign()
    }

    func end() {
        session = nil
        grown = nil
    }
}

private struct InboxCardRow: ViewModifier {
    let target: ChannelTarget
    let cards: InboxCards
    let leading: CGFloat
    let trailing: CGFloat
    @Environment(InboxCardHold.self) private var hold: InboxCardHold?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focused: Bool

    func body(content: Content) -> some View {
        let isShown = cards.opened == target || cards.landing == target || cards.folding == target
        // The card draws this row until it's back in it. Reduce Motion fades the card over the row
        // instead.
        let isCovered = isShown && !reduceMotion && hold?.frame(of: target) != nil
        content
            .animation(nil) { $0.opacity(isCovered ? 0 : 1) }
            .accessibilityFocused($focused)
            .background {
                if isShown {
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
            .onChange(of: isShown) { _, isShown in
                if !isShown, hold?.returnsFocus != false { focused = true }
            }
    }
}

/// Whether the open card waits for you, which its surface beneath it shows.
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
    let card: (ChannelTarget, CGFloat) -> Card
    let row: (ChannelTarget) -> Row
    @ViewState private var hold = InboxCardHold()
    /// Whether the card last waited for you. A sent card's words are gone before its surface is, so
    /// the surface keeps its look.
    @ViewState private var waited = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let target = cards.opened ?? cards.landing ?? cards.folding
        content
            .environment(hold)
            // Leaving the app only puts the keyboard away. Its channel leaving the list, as when its
            // server collapses, folds it, so it holds no order while it's out of sight.
            .cardList(isLifted: cards.opened != nil, target: cards.opened, targets: targets, endsWhenChanging: context,
                      end: leave, lower: cards.lower) { list in
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if cards.opened == nil { bounds = frame }
                }
                if cards.opened != nil {
                    // Steps back, keeping any words, and opens nothing beneath.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: cards.back)
                        .accessibilityHidden(true)
                }
                if let target, let frame = hold.frame(of: target) {
                    lifted(target, row: frame.offsetBy(dx: -list.minX, dy: -list.minY), list: list.size)
                        // Another card opening as one closes starts from its own row.
                        .id(target)
                        .environment(hold)
                }
            }
            .onChange(of: cards.isReplyFocused) { _, isFocused in
                if !isFocused { hold.resign() }
            }
            .onChange(of: cards.opened) { _, opened in
                if opened != nil { hold.returnsFocus = true }
                hold.switched = nil
            }
            .onChange(of: target == nil) { _, ends in
                if ends { hold.end() }
            }
    }

    /// Folds the card as the person goes somewhere else, which keeps VoiceOver.
    private func leave() {
        if cards.opened != nil { hold.returnsFocus = false }
        cards.leave()
    }

    /// The card over its row: drawn as the row on its first frame, then grown into the card in one
    /// motion, rising only as far as it needs to fit, then holding its top as it switches pages. It
    /// closes back the same way, the card fading to its row as it folds, and a sent card's words going
    /// at once, so it shrinks as its row with the check. The card's shape clips both, with the surface
    /// outside the clip, so its shadow shows. The surface fades as the card lands, showing the list's
    /// own row. Reduce Motion fades the card in and out where it ends up.
    private func lifted(_ target: ChannelTarget, row: CGRect, list: CGSize) -> some View {
        // The list's visible area, above the keyboard, inside the safe area and any bar.
        let room = CGRect(origin: .zero, size: list).insetBy(dx: 0, dy: 8)
        let isOpen = cards.opened == target
        let isShown = isOpen && hold.grown == target
        let isGrown = isShown || reduceMotion
        // A row the list left partly under its top bar opens its card from the room's top, so its
        // heading shows.
        let from = isGrown ? CGRect(x: row.minX, y: max(row.minY, room.minY), width: row.width, height: row.height) : row
        let fade = Animation.easeInOut(duration: 0.2)
        // The card lands about 0.2 seconds into its shrink, as the talk card does, and Reduce Motion's
        // fade is over by then.
        let lands = reduceMotion ? fade : .easeOut(duration: 0.2).delay(0.2)
        let shows = isOpen ? fade : lands
        let placement = CardPlacement(row: from, room: room)
        // A card that switched pages keeps the top it had, leaving the room below it to its page.
        let top = hold.switched.flatMap { $0.target == target ? placement.top(height: $0.height) : nil }
        return CardLayout(placement: placement, x: row.minX, isLifted: isGrown, top: top) {
            ZStack(alignment: .top) {
                if !reduceMotion {
                    // Only a picture of the row, so VoiceOver finds the card alone.
                    self.row(target)
                        .environment(\.cardMarkTaps, false)
                        .opacity(isShown ? 0 : 1)
                        .accessibilityHidden(true)
                }
                if isOpen || cards.folding == target || reduceMotion && cards.landing == target {
                    card(target, top.map { room.maxY - $0 } ?? room.height)
                        .opacity(isGrown ? 1 : 0)
                        // A view that arrives as the card moves would start where it ends up, not on the card.
                        .geometryGroup()
                        // A leaving view fades where it was, so a sent card's words go at once as it shrinks.
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
            }
            .frame(width: row.width)
            // Sized by layout, so the card's edge always moves in the same transaction as its top.
            .frame(maxHeight: isGrown ? .infinity : row.height, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { hold.height = $0 }
            .clipShape(CardShape())
            .backgroundPreferenceValue(InboxCardWaits.self) { waits in
                // A card that waits for you wears the request's wash, and one with only messages the agent bubble's.
                let waits = waits ?? waited
                CardSurface(surface: waits ? .pendingAgent : .agent, tint: waits ? .orange : .secondary,
                            base: (isOpen, isOpen ? nil : lands), wash: (isOpen, shows), edge: (isOpen, shows),
                            shadow: (isOpen, shows))
            }
            .onPreferenceChange(InboxCardWaits.self) { waits in
                if let waits { waited = waits }
            }
            .opacity(reduceMotion && !isShown ? 0 : 1)
        }
        .transition(.asymmetric(insertion: .identity, removal: .opacity))
        .accessibilityAddTraits(isOpen ? .isModal : [])
        .accessibilityHidden(!isOpen)
        .allowsHitTesting(isOpen)
        // Grows from the row once it has drawn as the row, in the card's own spring.
        .onChange(of: isOpen, initial: true) { _, isOpen in
            if isOpen, hold.grown != target {
                withAnimation(CardMotion.open.animation(reduceMotion: reduceMotion)) { hold.grown = target }
            }
        }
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
