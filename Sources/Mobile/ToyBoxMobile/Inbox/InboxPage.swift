import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// One channel's inbox at a time, across every server, starting at the first waiting for a reply.
/// Its name is the glass title button, as in a channel, whose menu switches to any other channel
/// with something for you. Choosing one reads nothing, and a typed reply goes to that channel's
/// draft. Once it empties, Next goes to the next channel with something for you.
struct InboxPage: View {
    @Environment(AppModel.self) private var model
    /// Kept by whoever shows the page until the person leaves it.
    let inbox: Inbox
    @ViewState private var cards: InboxCards
    @ViewState private var width: CGFloat = 0

    init(inbox: Inbox) {
        self.inbox = inbox
        _cards = .init(initialValue: InboxCards(draft: {
            .shared(serverURL: $0.api.baseURL, channelID: $0.id, imageIsReadable: ComposerSession.imageIsReadable)
        }))
    }

    /// The widest the title's name can be, beside Back and Open Channel.
    private var titleMaxWidth: CGFloat? {
        guard width > 0 else { return nil }
        return max(width - 80 - ChannelTitleMetrics.avatarSize - ChannelTitleMetrics.avatarGap - 2 * (44 + 8), 60)
    }

    var body: some View {
        let groups = inbox.groups(in: model.servers.shown, open: model.openChannels)
        let selected = groups.flatMap(inbox.selected(in:))
        Group {
            if let groups, let selected {
                page(selected, next: inbox.next(in: groups))
            } else if groups != nil {
                ContentUnavailableView("You’re caught up", systemImage: "tray",
                                       description: Text("Requests and messages for you from every channel show up here."))
            } else {
                Text("Connecting…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Names the page for Back and VoiceOver, while the title button draws it.
        .navigationTitle("Inbox")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: selected == nil ? nil : .title)
        .toolbar {
            if let groups, let selected {
                ToolbarItem(placement: .topBarLeading) {
                    ChannelTitleMenu(target: selected.target, api: selected.catalog.api, title: selected.channel.name,
                                     subtitle: "Inbox · \(selected.catalog.name)", maxWidth: titleMaxWidth,
                                     hint: "Shows the channels with something for you") {
                        channelPicker(groups, selected: selected)
                    }
                    .accessibilityIdentifier("inbox-channel")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Open Channel", systemImage: "arrow.up.forward.square") { open(selected) }
                }
            }
        }
    }

    private func page(_ group: Inbox.Group, next: Inbox.Group?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(model.servers.shown.filter(\.connection.isFailing), id: \.api.baseURL) { catalog in
                    InboxServerProblem(catalog: catalog)
                }
                if group.isCaughtUp, let next {
                    InboxNext(channel: next.channel.name) { inbox.selection = next.target }
                } else {
                    InboxCard(channel: group.channel, catalog: group.catalog, cards: cards)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        // The channel's reply, always there, on its own draft, so leaving keeps every word.
        .safeAreaInset(edge: .bottom) {
            InboxReplyField(inbox: .init(target: group.target, channel: group.channel, agents: group.agents),
                            catalog: group.catalog, cards: cards)
        }
        // Each channel starts at its top, with its own reply.
        .id(group.target)
    }

    /// Every channel with something for you, by server as the list shows them, with the system's
    /// labels for what waits in each.
    @ViewBuilder
    private func channelPicker(_ groups: [Inbox.Group], selected: Inbox.Group) -> some View {
        let servers = model.servers.shown.filter { catalog in groups.contains { $0.catalog === catalog } }
        Picker("Channel", selection: Binding(get: { selected.target }, set: { inbox.selection = $0 })) {
            if servers.count > 1 {
                ForEach(servers, id: \.api.baseURL) { catalog in
                    Section(catalog.name) { channelItems(groups.filter { $0.catalog === catalog }) }
                }
            } else {
                channelItems(groups)
            }
        }
    }

    private func channelItems(_ groups: [Inbox.Group]) -> some View {
        ForEach(groups) { group in
            Text(group.channel.name)
                .badge(group.isWaiting ? Text("Input Needed") : group.isCaughtUp ? nil : Text("Unread"))
                .tag(group.target)
        }
    }

    private func open(_ group: Inbox.Group) {
        let sequence = group.channel.inbox.first?.sequence
        Task { await model.openChannel(id: group.channel.id, sequence: sequence, on: group.target.serverURL) }
    }
}

/// What a channel you've emptied shows while another has something for you: the way to it.
private struct InboxNext: View {
    let channel: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Label("You’re caught up here", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
            Button(action: action) {
                HStack(spacing: 6) {
                    Text("Next: \(channel)")
                    Image(systemName: "arrow.right")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

/// A server the page can't reach, so its channels' inboxes may be missing or out of date.
private struct InboxServerProblem: View {
    let catalog: ChannelCatalogStore

    var body: some View {
        HStack(spacing: 8) {
            Label("\(catalog.connection.verb) \(catalog.name)", systemImage: "wifi.exclamationmark")
                .font(.subheadline)
            Spacer(minLength: 0)
            Button("Retry") { Task { await catalog.refresh() } }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}
