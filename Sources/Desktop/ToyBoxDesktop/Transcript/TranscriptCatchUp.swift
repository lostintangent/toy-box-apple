import ToyBoxClient
import ToyBoxIntelligence
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// Native landing geometry around the shared summary session.
@MainActor @Observable
final class TranscriptCatchUp {
    let session: TranscriptCatchUpSession
    /// Until the reader scrolls, uses the keyboard or reveals anything, the transcript doesn't follow
    /// its bottom, so the card's top stays where it landed.
    var isPinned = true

    /// Nil unless the landing is eligible: the model is available, the setting is on, All Messages is
    /// showing, this boundary's summary wasn't dismissed or declined, and enough unread text came from others.
    static func make(server: URL, state: ChannelState, openRequests: [ChannelMessage], unreadAfter: Int?,
                     filter: TranscriptFilter, isOn: Bool,
                     using intelligence: any ChannelIntelligenceService) -> TranscriptCatchUp? {
        guard let session = TranscriptCatchUpSession.make(
            server: server, state: state, openRequests: openRequests, unreadAfter: unreadAfter, filter: filter,
            boundaryIsLoaded: true, isOn: isOn, using: intelligence) else { return nil }
        return TranscriptCatchUp(session: session)
    }

    private init(session: TranscriptCatchUpSession) {
        self.session = session
    }

    /// Whether following the transcript's bottom must wait, so the card's top holds still.
    var holdsLanding: Bool { isPinned && session.phase != .collapsed }
}

/// Reads only the store's messages and roster, so it follows new messages but not every event. Its
/// height never animates, because that lays out the whole transcript every frame. Only its lines fade.
struct TranscriptCatchUpCard: View {
    let catchUp: TranscriptCatchUpSession
    let store: ChannelStore
    var onDismiss: () -> Void
    @Environment(\.channelTextScale) private var textScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            // Always present, so its lines are what's inserted and fade in while the card takes its
            // new height in one pass. Overlapping, so an update's crossfade never stacks old and new.
            // The clip keeps a shorter update's outgoing lines inside the card, and its 6 points
            // hold the lines' hover backgrounds and focus rings within the card's padding.
            ZStack(alignment: .topLeading) {
                if let summary = catchUp.summary {
                    content(summary)
                        .id(summary)
                        .transition(.opacity.animation(.easeOut(duration: 0.2)))
                }
            }
            .clipShape(Rectangle().inset(by: -6))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.03))
            shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.4 : colorScheme == .dark ? 0.14 : 0.1),
                               lineWidth: 1)
        }
        .opacity(catchUp.isFading ? 0 : 1)
        .animation(.easeOut(duration: 0.15), value: catchUp.isFading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(catchUp.title)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.line.3.summary")
                .font(.system(size: 12 * textScale, weight: .medium))
                .accessibilityHidden(true)
            Text(catchUp.title)
                .font(.system(size: 12 * textScale, weight: .semibold))
                .lineLimit(1)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            if catchUp.isGenerating {
                DelayedProgressView().controlSize(.mini).id(catchUp.generation)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    // The hit area reaches past the 18-point header without growing it.
                    .padding(.vertical, -5)
            }
            .buttonStyle(.plain)
            .padding(.trailing, -8)
            .help("Dismiss Summary")
            .accessibilityLabel("Dismiss Summary")
        }
        .foregroundStyle(.secondary)
        .frame(minHeight: 18)
    }

    private func content(_ summary: TranscriptCatchUpSession.Summary) -> some View {
        let messages = store.messages
        let agents = store.roster
        let newer = summary.newerMessageCount(in: messages)
        let isUpdating = catchUp.isGenerating
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let line = summary.catchUp.needsYou, let source = line.sources.first {
                    TranscriptCatchUpLine(line: line, messages: messages, agents: agents,
                                          isReplied: messages.answers(source))
                }
                ForEach(Array(summary.catchUp.changes.enumerated()), id: \.offset) { _, line in
                    TranscriptCatchUpLine(line: line, messages: messages, agents: agents, isReplied: nil)
                }
            }
            .opacity(isUpdating ? 0.5 : 1)
            .animation(.easeOut(duration: 0.2), value: isUpdating)
            HStack(spacing: 6) {
                Text("Summarized on this Mac\(newer.map { " · \($0) newer messages" } ?? "")")
                    .foregroundStyle(.tertiary)
                    .help("Made on this Mac from the messages below. Summaries can be wrong.")
                if newer != nil {
                    Button("Update") {
                        if let state = store.state {
                            catchUp.update(from: state, openRequests: store.requests, server: store.api.baseURL)
                        }
                    }
                        .buttonStyle(.borderless)
                        .fontWeight(.medium)
                        .foregroundStyle(.tint)
                        .disabled(isUpdating)
                }
            }
            .font(.system(size: 11 * textScale))
        }
        .padding(.top, 8)
    }
}

private struct TranscriptCatchUpLine: View {
    let line: CatchUp.Line
    let messages: [ChannelMessage]
    let agents: [ChannelAgent]
    /// Nil unless this is the Needs You line.
    let isReplied: Bool?
    @Environment(ChannelInteraction.self) private var interaction
    @Environment(\.channelTextScale) private var textScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: show) {
            HStack(alignment: .top, spacing: 8) {
                slot.frame(width: 16, height: 16 * max(1, textScale))
                Text(line.text)
                    .font(.system(size: 13 * textScale, weight: isReplied == nil ? .regular : .medium))
                    .foregroundStyle(isReplied == true ? .secondary : .primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
        }
        .buttonStyle(HoverFillButtonStyle(shape: RoundedRectangle(cornerRadius: 6, style: .continuous), inks: false))
        // The fill reaches 6 points past the text without moving it.
        .padding(.horizontal, -6)
        .onKeyPress(.return) {
            show()
            return .handled
        }
        .help("Show Message")
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Shows the message")
    }

    private var accessibilityText: String {
        guard let isReplied else { return line.text }
        return (isReplied ? "Replied: " : "Needs your reply: ") + line.text
    }

    @ViewBuilder private var slot: some View {
        switch TranscriptCatchUpSlot(line: line, messages: messages, isReplied: isReplied) {
        case .need(let isReplied):
            Image(systemName: isReplied ? "checkmark" : "questionmark.bubble.fill")
                .font(.system(size: 13, weight: isReplied ? .semibold : .regular))
                .foregroundStyle(isReplied ? Color.secondary : Channel.Attention.waiting.color(in: colorScheme))
        case .avatar(let agentId):
            AgentAvatarView(agent: ChannelAgent(id: agentId, in: agents), size: 16)
        case .event(let type):
            Image(systemName: ChannelSystemEventStyle.symbol(for: type))
                .font(.system(size: 13))
                .foregroundStyle(ChannelSystemEventStyle.symbolColor(for: type, in: colorScheme))
        case .unknown:
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private func show() {
        guard let source = line.sources.first else { return }
        interaction.reveal(sequence: source)
    }
}
