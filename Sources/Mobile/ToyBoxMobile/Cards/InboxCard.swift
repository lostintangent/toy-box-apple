import ToyBoxClient
import ToyBoxKit
import PhotosUI
import SwiftUI
import ToyBoxUI
import UniformTypeIdentifiers

/// A channel's inbox on the Inbox page, under the page's title: each message for you, oldest first,
/// an open request on the transcript's wash with its choices. The channel's reply is the page's
/// field, pinned below, so one emptied says you're caught up, offering the next channel where there
/// is one.
struct InboxCard: View {
    let channel: Channel
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    /// The page's next channel with something for you, which this one offers once it empties.
    var next: Next? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var inbox: InboxCards.Inbox? {
        guard let target = catalog.target(channel.id) else { return nil }
        // A choice being saved holds the inbox as it was.
        if let sending = cards.sending, sending.target == target { return sending }
        return .init(target: target, channel: channel, agents: model.listing(for: catalog).agents(channel))
    }

    var body: some View {
        if let inbox {
            // The outbox answers a request as soon as it has the reply, so a held inbox shows its own.
            let messages = cards.sending?.target == inbox.target ? inbox.messages : catalog.unanswered(inbox.channel)
            Group {
                if messages.isEmpty {
                    caughtUp
                } else {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(messages) { message in
                            InboxCardMessage(message: message, inbox: inbox, catalog: catalog, cards: cards)
                                .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(inbox.channel.name) inbox")
                }
            }
            // Messages fade as they leave, so you see what a tap read.
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: messages.map(\.id))
        }
    }

    /// "Here" stays honest while another channel waits.
    private var caughtUp: some View {
        VStack(spacing: 16) {
            Label(next == nil ? "You’re caught up" : "You’re caught up here", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
            if let next {
                Button(action: next.go) {
                    HStack(spacing: 6) {
                        Text("Next: \(next.channel)")
                        Image(systemName: "arrow.right")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    /// A channel to go on to, by its name.
    struct Next {
        let channel: String
        let go: () -> Void
    }
}

/// One message for you, with its time ending its first line. The lead, the inbox's usual voice, goes
/// unnamed, and a member's name and avatar start the line. An ordinary message is unread, with a dot in
/// its gutter, and tapping it reads through it. An open request says it needs your reply, then sits on
/// the transcript's wash with its attachments and choices.
private struct InboxCardMessage: View {
    let message: ChannelMessage
    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    let cards: InboxCards
    @Environment(\.colorScheme) private var colorScheme

    static let gutter: CGFloat = 20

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
        } else {
            let member = inbox.member(of: message)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    InboxUnreadDot(diameter: 10, font: member == nil ? .body : .footnote)
                        .frame(width: Self.gutter, alignment: .leading)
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
                attachments.padding(.leading, Self.gutter)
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
                Text(ChannelActivityTime.label(for: date, now: .now))
                    .font(.footnote)
                    .foregroundStyle(ChannelInk.secondary)
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityLabel(ChannelActivityTime.spokenLabel(for: date, now: .now))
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

/// The channel's reply, pinned under its inbox on the page's glass, on the channel's own draft, so
/// leaving keeps what you typed. A choice that joins the reply goes in through its editor and takes
/// the focus, and Send waits for the channel list's connection, as the choices do.
struct InboxReplyField: View {
    let inbox: InboxCards.Inbox
    let cards: InboxCards
    @ViewState private var session: ComposerSession
    @ViewState private var showPhotos = false
    @ViewState private var photoItems: [PhotosPickerItem] = []
    @ViewState private var reattachingImageID: UUID?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.softwareKeyboardIsVisible) private var keyboardIsVisible
    @Environment(\.scenePhase) private var scenePhase

    init(inbox: InboxCards.Inbox, catalog: ChannelCatalogStore, cards: InboxCards) {
        self.inbox = inbox
        self.cards = cards
        _session = .init(initialValue: ComposerSession(composer: cards.composer(for: inbox, on: catalog)))
    }

    private var draft: ComposerDraft { session.draft }
    private var isSending: Bool { cards.sending?.target == inbox.target }
    private var canSend: Bool { session.canSend && !isSending }
    /// Text that centers on the photo button and Send at one line.
    private static let insets = UIEdgeInsets(top: 12, left: 4, bottom: 12, right: 4)

    var body: some View {
        VStack(spacing: 0) {
            if !draft.attachments.isEmpty {
                ComposerImageStrip(draft: draft) { reattachingImageID = $0 }
            }
            if draft.isOverLimit || draft.error != nil {
                notice.padding(.horizontal, 16).padding(.top, 10)
            }
            HStack(alignment: .bottom, spacing: 0) {
                Button { showPhotos = true } label: { ComposerAttachmentLabel() }
                    .accessibilityLabel("Attach images and videos")
                    .accessibilityShowsLargeContentViewer()
                ZStack(alignment: .topLeading) {
                    if draft.text.isEmpty {
                        let lead = inbox.agents.first { $0.id == inbox.channel.id }?.name ?? "Lead"
                        ComposerPlaceholder(isListening: false,
                                            prompt: inbox.channel.requests.isEmpty ? "Message your team" : "Reply to \(lead)",
                                            shortPrompt: inbox.channel.requests.isEmpty ? "Message" : "Reply")
                            .padding(.leading, Self.insets.left)
                            .padding(.top, Self.insets.top)
                            .accessibilityHidden(true)
                    }
                    NativeComposerInput(
                        text: Bindable(draft).text, editor: session.editor, completionIsVisible: false,
                        onSend: send, onCompletionKey: { _ in false },
                        onPasteImages: { providers in for provider in providers { draft.attachProvider(provider) } },
                        insets: Self.insets)
                }
                sendButton
            }
            .padding(.horizontal, 4)
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, sizeClass == .compact ? 12 : 16)
        .padding(.bottom, ComposerBottomSpacing.value(compact: sizeClass == .compact, keyboardVisible: keyboardIsVisible))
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
        .onChange(of: cards.addition) { _, addition in
            guard let addition, addition.target == inbox.target else { return }
            session.addToReply(addition.words)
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

    private var sendButton: some View {
        Button(action: send) {
            Group {
                if isSending {
                    ProgressView().frame(width: 32, height: 32)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 32, height: 32)
                        .background(canSend ? Color.accentColor : Color(uiColor: .quaternaryLabel), in: Circle())
                        .foregroundStyle(canSend ? .white : .secondary)
                }
            }
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canSend || scenePhase != .active)
        .accessibilityLabel("Send Reply")
        .accessibilityShowsLargeContentViewer()
    }

    private func send() {
        guard canSend else { return }
        let session = session
        Task { await cards.send(inbox) { await session.send() } }
    }
}
