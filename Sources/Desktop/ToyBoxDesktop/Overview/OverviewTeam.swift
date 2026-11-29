import AppKit
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// The team in `teamOrder`.
struct OverviewTeamList: View {
    @Environment(ManagementPresenter.self) private var management
    let store: ChannelStore
    let showsOnlyWorking: Bool
    @ViewState private var slots = OverviewSlots()

    var body: some View {
        let roster = store.roster
        let presence = store.presence
        let isConnected = store.phase.isConnected
        let isAvailable = !store.phase.isUnavailable
        // Slots come from the whole roster, so turning the filter on or off never moves a row's slot.
        let entries = slots.entries(roster.teamOrder, in: store.id)
        let shown = entries.filter {
            !showsOnlyWorking
                || ChannelOverviewFilter.keepsWorkingAgent(presence: presence[$0.item.id], isAvailable: isAvailable)
        }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { entry in
                let agent = entry.item
                let isLead = agent.id == roster.first?.id
                OverviewAgentRow(agent: agent, key: entry.key, presence: presence[agent.id], isLead: isLead,
                                 model: isLead ? agent.model ?? store.details?.model : agent.model,
                                 store: store, isConnected: isConnected, isAvailable: isAvailable)
            }
            if showsOnlyWorking, !roster.isEmpty, shown.isEmpty {
                OverviewEmptyText(ChannelOverviewFilter.noWorkingAgentsText(isAvailable: isAvailable))
            }
            OverviewAddAgentRow(isConnected: isConnected, isAvailable: isAvailable) {
                if let target = store.target { management.present(.addMember(target, name: "")) }
            }
        }
    }
}

struct OverviewAgentRow: View {
    private enum Focus { case row, menu }

    @Environment(ManagementPresenter.self) private var management
    @Environment(ChannelInteraction.self) private var interaction
    @Environment(\.channelTextScale) private var textScale
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let agent: ChannelAgent
    /// Names the agent for this visit to the channel. See `OverviewSlots`.
    let key: String
    let presence: ChannelAgent.Status?
    let isLead: Bool
    let model: ModelConfiguration?
    /// The channel, whose catalogs name the model in About.
    let store: ChannelStore
    /// Enables member management.
    let isConnected: Bool
    /// Shows the last reported presence, which stays through a reconnect.
    let isAvailable: Bool
    @ViewState private var about = OverviewItemState(false)
    @ViewState private var isHovering = false
    @ViewState private var isVisible = false
    @ViewState private var wakeAnnouncement: String?
    @FocusState private var focus: Focus?

    private var target: ChannelTarget? { store.target }
    private var wake: Date? { ChannelAgent.Countdown.wake(for: presence, isAvailable: isAvailable) }
    private var wakeCommand: String? { isAvailable ? presence?.wakeCommand : nil }
    private var showsMenu: Bool { isHovering || focus != nil || voiceOver }
    private var spokenStatus: String {
        let status = OverviewAgentStatusLine.spoken(presence, isAvailable: isAvailable)
        if wakeCommand != nil { return "\(status), \(ChannelAgentWakeCommand.spoken)" }
        guard wake != nil, isVisible, let wakeAnnouncement else { return status }
        return "\(status), \(wakeAnnouncement)"
    }
    private var showingAbout: Binding<Bool> {
        Binding(get: { about[key] }, set: { about[key] = $0 })
    }

    var body: some View {
        HStack(spacing: 6) {
            Button { about[key].toggle() } label: {
                HStack(spacing: 10) {
                    AgentAvatarView(agent: agent, size: 24)
                        .popover(isPresented: showingAbout, arrowEdge: .leading) {
                            OverviewAgentAbout(agent: agent, isLead: isLead, model: model, status: presence,
                                               isAvailable: isAvailable, api: store.api, channelId: store.id)
                        }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(agent.name)
                            .font(.system(size: 13 * textScale))
                            .lineLimit(1)
                        OverviewAgentStatusLine(agent: agent, status: presence, isAvailable: isAvailable)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
                .frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focus, equals: .row)
            .help("About \(agent.name)")
            .accessibilityLabel(agent.name)
            .accessibilityValue(spokenStatus)
            .accessibilityHint("Shows details about \(agent.name)")
            .accessibilityActions { actions }

            ZStack(alignment: .trailing) {
                if wakeCommand != nil {
                    ChannelAgentWakeCommand()
                        .font(.system(size: 11 * textScale))
                        .opacity(showsMenu ? 0 : 1)
                        .accessibilityHidden(true)
                } else if let wake {
                    ChannelAgentWakeCountdown(wake: wake, isActive: isVisible) { wakeAnnouncement = $0 }
                        .font(.system(size: 11 * textScale))
                        .opacity(showsMenu ? 0 : 1)
                        .accessibilityHidden(true)
                }
                OverviewRowMenu(title: "Actions for \(agent.name)", isVisible: showsMenu) { actions }
                    .focused($focus, equals: .menu)
            }
            .frame(minWidth: 28, alignment: .trailing)
        }
        .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
        .onDisappear { isVisible = false }
        .onHover { isHovering = $0 }
        .contextMenu { actions }
    }

    @ViewBuilder
    private var actions: some View {
        Button("Reply to \(agent.name)") { interaction.reply(to: agent) }
            .disabled(agent.deleted == true)
        Button("About \(agent.name)") { about[key] = true }
        if !isLead {
            Divider()
            Button("Edit Agent…") {
                if let target { management.present(.editMember(target, agentId: agent.id)) }
            }
            .disabled(!isConnected)
            Button("Remove Agent…", role: .destructive) {
                if let target { management.present(.removeMember(target, agentId: agent.id)) }
            }
            .disabled(!isConnected)
        }
    }
}

/// One 11-point line: Messages' typing cue while working, the reason while waiting, otherwise Idle.
struct OverviewAgentStatusLine: View {
    @Environment(\.channelTextScale) private var textScale
    @Environment(\.colorScheme) private var colorScheme
    let agent: ChannelAgent
    let status: ChannelAgent.Status?
    let isAvailable: Bool

    static func spoken(_ status: ChannelAgent.Status?, isAvailable: Bool) -> String {
        ChannelAgent.StatusLine(presence: status, isAvailable: isAvailable).spoken
    }

    var body: some View {
        let presentation = ChannelAgent.StatusLine(presence: status, isAvailable: isAvailable)
        HStack(alignment: presentation.cue == .waiting ? .firstTextBaseline : .center, spacing: 4) {
            if presentation.cue == .working {
                OverviewWorkingEllipsis(color: agent.avatar.flatMap { Color(hex: $0.color) } ?? Color.accentColor)
            } else {
                if presentation.cue == .waiting {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 9 * textScale, weight: .heavy))
                        .foregroundStyle(ChannelAgent.StatusLine.waitingCue(in: colorScheme))
                        .frame(width: 12 * textScale)
                        .alignmentGuide(.firstTextBaseline) {
                            $0[VerticalAlignment.center] + NSFont.systemFont(ofSize: 11 * textScale).capHeight / 2
                        }
                        .accessibilityHidden(true)
                }
            }
            Text(presentation.text).foregroundStyle(presentation.textColor)
        }
        .font(.system(size: 11 * textScale))
        .lineLimit(1)
        .truncationMode(.tail)
        .help(presentation.text)
    }
}

/// Public facts about a member: name, full role, status and model, never private session contents.
struct OverviewAgentAbout: View {
    let agent: ChannelAgent
    let isLead: Bool
    let model: ModelConfiguration?
    let status: ChannelAgent.Status?
    let isAvailable: Bool
    let api: ChannelAPI
    let channelId: String
    /// The catalog Edit Agent's picker reads, which names the model. Nil while it loads or if it fails.
    @ViewState private var models: ModelCatalog?
    @ViewState private var isLoadingModels = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AgentAvatarView(agent: agent, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.name).font(.headline)
                    Text(isLead ? "Lead · @\(agent.handle)" : "@\(agent.handle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let role = agent.role, !role.isEmpty {
                ScrollView {
                    Text(role)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
            }
            // Without flexible values, Grid splits the width evenly and wraps them early.
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow {
                    Text("Status").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(OverviewAgentStatusLine.spoken(status, isAvailable: isAvailable))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if isAvailable, let command = status?.wakeCommand {
                    GridRow {
                        Text("Wake command").foregroundStyle(.secondary)
                        Text(command)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let wake = ChannelAgent.Countdown.wake(for: status, isAvailable: isAvailable) {
                    GridRow {
                        Text("Checks again").foregroundStyle(.secondary)
                        Text(wake.formatted(date: Calendar.current.isDateInToday(wake) ? .omitted : .abbreviated, time: .shortened))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                // An older server can send an agent without a model.
                if let model {
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            if isLoadingModels {
                                ProgressView().controlSize(.small).accessibilityLabel("Loading model")
                            } else {
                                Text(model.label(in: models)).textSelection(.enabled)
                            }
                            if let reasoning = model.reasoningLabel {
                                Text("\(reasoning) reasoning").foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .font(.callout)
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
        // A model that appears or moves to another provider is named from that provider's catalog.
        .task(id: model?.provider) {
            guard model != nil else { return }
            isLoadingModels = true
            models = try? await api.models(for: isLead ? nil : (channelId, agent.id))
            isLoadingModels = false
        }
    }
}

/// Ends the Team list: a dashed circle and secondary label that opens Add Agent.
private struct OverviewAddAgentRow: View {
    @Environment(\.channelTextScale) private var textScale
    let isConnected: Bool
    let isAvailable: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AddAgentMark(size: 24)
                Text("Add Agent…")
                    .font(.system(size: 13 * textScale))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isConnected)
        .help(isAvailable ? "Add a member to this channel" : "Available when the channel connects")
    }
}

/// A dashed circle with a plus, shared by Team's Add Agent row and the Add Agent sheet.
struct AddAgentMark: View {
    let size: CGFloat

    var body: some View {
        // The sheet's 40-point mark opens its dashes and lightens its glyph to keep the row's texture.
        let isLarge = size >= 32
        ZStack {
            Circle()
                .strokeBorder(style: StrokeStyle(lineWidth: isLarge ? 1.25 : 1,
                                                 dash: isLarge ? [3.5, 3.5] : [2.5, 2.5]))
                .foregroundStyle(.tertiary)
            Image(systemName: "plus")
                .font(.system(size: isLarge ? 17 : 11, weight: isLarge ? .regular : .medium))
                .foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
    }
}
