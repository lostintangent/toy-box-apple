import ToyBoxClient
import ToyBoxKit
import SwiftUI

/// The suggested replies a transcript offers inside its open requests. Both apps decide with this,
/// so the choices show and leave the same way on the Mac and the phone.
public struct TranscriptRequestChoices: Equatable, Sendable {
    /// Each open request's labels, by its sequence.
    private let bySequence: [Int: [String]]
    /// Sending needs a connected channel, so the choices wait for it like the composer does.
    public let canSend: Bool
    /// Whether a choice sends at once, or joins the reply while several requests are open. See
    /// `SuggestedReplies.choiceSends(openRequests:)`.
    public let sends: Bool

    public init?(request: ChannelMessage?, isConnected: Bool) {
        guard let request else { return nil }
        self.init(sequence: request.sequence, labels: request.suggestedReplies, isConnected: isConnected)
    }

    /// A channel's own choices, on each of its open requests: none on a request the outbox holds an
    /// answer to, Sending or Not sent, since a Not sent answer sits right below with Retry. Elsewhere
    /// a Not sent answer brings the request back, through the catalog's `waitingRequests`. A committed
    /// answer makes the transcript's request acknowledged instead.
    @MainActor
    public init?(store: ChannelStore, isConnected: Bool) {
        let answered = store.sending.compactMap(\.request).max() ?? 0
        self.init(labels: store.requests.reduce(into: [:]) { labels, request in
            if request.sequence > answered { labels[request.sequence] = request.suggestedReplies }
        }, isConnected: isConnected, sends: store.choiceSends)
    }

    /// None without labels.
    public init?(sequence: Int, labels: [String], isConnected: Bool, sends: Bool = true) {
        self.init(labels: [sequence: labels], isConnected: isConnected, sends: sends)
    }

    private init?(labels: [Int: [String]], isConnected: Bool, sends: Bool) {
        bySequence = labels.filter { !$0.value.isEmpty }
        guard !bySequence.isEmpty else { return nil }
        canSend = isConnected
        self.sends = sends
    }

    /// The labels for a transcript entry, only when it's one of these requests.
    public func labels(for sequence: Int) -> [String] {
        bySequence[sequence] ?? []
    }

    /// The newest request's labels, for a surface that shows only that one.
    public var labels: [String] {
        bySequence.max { $0.key < $1.key }?.value ?? []
    }

    /// Whether any of `messages` offers choices, so a row without them never redraws for them.
    public func offersChoices(in messages: [ChannelMessage]) -> Bool {
        messages.contains { bySequence[$0.sequence] != nil }
    }
}

extension ChannelInteraction {
    /// A tapped choice. With one request open it sends at once as the user's own message, through the
    /// outbox with a new ID, and the transcript follows its row to the end. With several it joins the
    /// reply instead, so it never answers a request the user hasn't seen. It reads the store when
    /// tapped, so a request arriving after the choices drew still holds it back.
    public func choose(_ label: String, store: ChannelStore) {
        guard store.choiceSends else { return addToReply(label) }
        guard let outbox = store.outbox else { return }
        Task { await outbox.send(label, to: store.id, on: store.api.baseURL) }
    }
}

/// A pending request's answers inside its bubble: its suggested replies in the lead's order, then Reply
/// with its arrow, as small bordered buttons at their natural widths that wrap onto the next line like
/// words. Long labels wrap in full, so the bubble grows taller, never wider. Without replies, Reply alone
/// still ends the request. A host whose reply field is always open passes no Reply. Read Aloud follows
/// Reply when the host passes the request's text. The host picks the spacing, control size and font. A chosen reply leaves at
/// once, before its send reaches the outbox, so a second tap can't send it twice. While several requests
/// are open, a choice adds to the reply instead and stays.
public struct TranscriptRequestActions: View {
    let spacing: CGFloat
    let sequence: Int
    let choices: TranscriptRequestChoices?
    let replyHelp: String
    let readAloud: TranscriptReadAloud.Request?
    /// The choices already in the reply, which show a check while several requests are open.
    let drafted: Set<String>
    let onChoose: (String) -> Void
    let onReply: (() -> Void)?
    /// Whether a chosen reply is being saved, which holds the choices as they were until it confirms.
    fileprivate var isHeld = false
    fileprivate var offersReply = true
    @Environment(\.transcriptReplyDraft) fileprivate var replyDraft
    @Environment(ChannelInteraction.self) private var interaction: ChannelInteraction?

    /// `sequence` is the pending request's own message, which shows `choices` only when they're its own.
    public init(spacing: CGFloat, sequence: Int, choices: TranscriptRequestChoices?, replyHelp: String = "",
                readAloud: TranscriptReadAloud.Request? = nil, drafted: Set<String> = [],
                onChoose: @escaping (String) -> Void, onReply: (() -> Void)? = nil) {
        self.spacing = spacing
        self.sequence = sequence
        self.choices = choices
        self.replyHelp = replyHelp
        self.readAloud = readAloud
        self.drafted = drafted
        self.onChoose = onChoose
        self.onReply = onReply
        self.offersReply = onReply != nil
    }

    /// An inbox card's request's actions, whose choices hold while the one chosen is saved. While the
    /// card holds a typed reply, a choice adds to it and Reply steps aside for its field.
    package init(_ request: ChannelMessage, in inbox: InboxCards.Inbox, cards: InboxCards, isConnected: Bool,
                 spacing: CGFloat, onChoose: @escaping (String) -> Void, onReply: @escaping () -> Void) {
        let isAnswering = cards.replying?.target == inbox.target
        let isHeld = isAnswering && cards.phase == .sending
        let isTyping = isAnswering && cards.phase == .composing
        let sends = inbox.choiceSends && !isTyping
        let text = request.text.isEmpty ? ChannelRequestMessage(message: request, agents: inbox.agents).quote : request.text
        let draft = isTyping ? cards.typedReply : nil
        self.init(spacing: spacing, sequence: request.sequence,
                  choices: .init(sequence: request.sequence, labels: request.suggestedReplies,
                                 isConnected: isConnected || isHeld, sends: sends),
                  replyHelp: "Reply to \(inbox.sender(of: request)?.name ?? "the request")",
                  readAloud: .init(channelID: inbox.channel.id, sequence: request.sequence, text: text),
                  drafted: Set(request.suggestedReplies.filter { draft?.holds(choice: $0) == true }),
                  onChoose: onChoose, onReply: onReply)
        self.isHeld = isHeld
        self.offersReply = !isTyping
    }

    /// A choice that joins the reply stays, since the reply can still change.
    fileprivate var sends: Bool { choices?.sends ?? true }

    /// A transcript's choices that join the reply read its draft, which typing changes on every key.
    /// Only the set they find reaches the chips, so typing redraws them only when a choice comes or goes.
    public var body: some View {
        let drafted = replyDraft.map { draft in
            sends ? [] : Set((choices?.labels(for: sequence) ?? []).filter(draft.holds(choice:)))
        } ?? self.drafted
        TranscriptRequestChips(actions: self, drafted: drafted).equatable()
    }

    static func didDrawChips(_ sequence: Int, replyDraft: ComposerDraft?) {
        #if DEBUG
        chipsDrew(sequence, replyDraft)
        #endif
    }

    #if DEBUG
    /// Each draw of a request's chips, by its sequence and the reply it reads, which a test counts to
    /// prove typing redraws none.
    package static var chipsDrew: (Int, ComposerDraft?) -> Void = { _, _ in }
    #endif

    /// A choice already in a transcript's reply takes you to the reply, as it does in the popover, rather
    /// than adding it twice. Elsewhere the host decides.
    fileprivate func chooseDrafted(_ label: String) {
        guard replyDraft != nil else { return onChoose(label) }
        interaction?.focusComposer()
    }
}

/// A request's chips, which compare only what they draw, since their actions only call back to the host.
private struct TranscriptRequestChips: View, @MainActor Equatable {
    let actions: TranscriptRequestActions
    let drafted: Set<String>
    @ViewState private var chosen = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        let (l, r) = (lhs.actions, rhs.actions)
        return lhs.drafted == rhs.drafted && l.spacing == r.spacing && l.sequence == r.sequence
            && l.choices == r.choices && l.replyHelp == r.replyHelp && l.readAloud == r.readAloud
            && l.isHeld == r.isHeld && l.offersReply == r.offersReply
    }

    var body: some View {
        TranscriptRequestActions.didDrawChips(actions.sequence, replyDraft: actions.replyDraft)
        let (spacing, sequence, choices, sends) = (actions.spacing, actions.sequence, actions.choices, actions.sends)
        let (replyHelp, readAloud, isHeld) = (actions.replyHelp, actions.readAloud, actions.isHeld)
        return ChoiceFlowLayout(spacing: spacing) {
            if !chosen || isHeld {
                ForEach(Array((choices?.labels(for: sequence) ?? []).enumerated()), id: \.offset) { index, label in
                    let isDrafted = !sends && drafted.contains(label)
                    Button {
                        if isDrafted { return actions.chooseDrafted(label) }
                        if sends {
                            chosen = true
                            // An answered request loses its Stop button, so it stops reading too.
                            if let readAloud { TranscriptReadAloud.shared.stop(readAloud) }
                        }
                        actions.onChoose(label)
                    } label: {
                        // A Mac bordered button keeps one line unless told otherwise, and would truncate. A
                        // label that wraps fills the row, rather than stopping at its widest line.
                        Group {
                            if isDrafted {
                                Label(label, systemImage: "checkmark")
                            } else if sends {
                                Text(label)
                            } else {
                                // The "+" ends the label's last line, and the non-breaking space keeps it
                                // from wrapping alone. It stays in the label's ink to read on any wash.
                                Text("\(label)\u{00A0}\(Image(systemName: "plus"))")
                            }
                        }
                        .lineLimit(nil).multilineTextAlignment(.leading)
                        .modifier(WrappedChipInset())
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // Adding to the reply needs no connection.
                    .disabled(sends && choices?.canSend != true)
                    .accessibilityAddTraits(isDrafted ? .isSelected : [])
                    .help(sends ? "Send \u{201C}\(label)\u{201D}" : "Add \u{201C}\(label)\u{201D} to Your Reply")
                    .accessibilityLabel(sends ? label : "Add to reply: \(label)")
                    .accessibilityHint(sends ? "Sends this reply" : "")
                    .accessibilityIdentifier("reply-\(sequence)-\(index + 1)")
                    .modifier(TouchTarget())
                }
            }
            if actions.offersReply, let onReply = actions.onReply {
                Button(action: onReply) {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
                .help(replyHelp)
                .accessibilityIdentifier("reply-\(sequence)")
                .modifier(TouchTarget())
            }
            if let readAloud {
                TranscriptReadAloudButton(request: readAloud)
                    .modifier(TouchTarget())
            }
        }
        .buttonStyle(.bordered)
        .allowsHitTesting(!isHeld)
        // A held reply that ends Not sent offers its choices again.
        .onChange(of: isHeld) { chosen = false }
        #if os(iOS)
        // iOS draws a bordered label in the accent color, which sets blue on the orange wash. The Mac's
        // is already primary.
        .tint(.primary)
        #endif
    }
}

private struct TranscriptReplyDraftKey: EnvironmentKey {
    static let defaultValue: ComposerDraft? = nil
}

extension EnvironmentValues {
    /// The channel's own draft, set over its transcript, whose request choices show a check once
    /// they're in it.
    public var transcriptReplyDraft: ComposerDraft? {
        get { self[TranscriptReplyDraftKey.self] }
        set { self[TranscriptReplyDraftKey.self] = newValue }
    }
}

/// A Mac bordered button narrower than its label's line insets it 5 points less, so a wrapped label
/// takes those back to line up with one-line chips.
private struct WrappedChipInset: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        ViewThatFits(in: .horizontal) {
            content
            content.padding(.horizontal, 5)
        }
        #else
        content
        #endif
    }
}

/// A small phone button still answers a 44-point touch, without its pill looking any taller.
private struct TouchTarget: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.contentShape(.interaction, MinimumTouchShape())
        #else
        content
        #endif
    }
}

private struct MinimumTouchShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: min(0, (rect.width - 44) / 2), dy: min(0, (rect.height - 44) / 2)))
    }
}

/// Buttons at their natural widths, left to right, wrapping onto the next line like words. A button
/// wider than the line takes the full width, where its label wraps rather than truncating.
public struct ChoiceFlowLayout: Layout {
    let spacing: CGFloat

    public init(spacing: CGFloat) {
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                              cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: .init(frame.size))
        }
    }

    /// Lines break as reactions' do, once each button has its width.
    private func arrange(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        let sizes = subviews.map { subview in
            let size = subview.sizeThatFits(.unspecified)
            guard size.width > width else { return size }
            let wrapped = subview.sizeThatFits(.init(width: width, height: nil))
            return CGSize(width: min(wrapped.width, width), height: wrapped.height)
        }
        return TranscriptReactionFlow(spacing: spacing, lineSpacing: spacing).frames(for: sizes, width: width)
    }
}
