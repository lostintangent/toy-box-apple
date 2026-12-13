import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// One channel's inbox at a time, across every server, starting at the first waiting for a reply.
/// Its name is the toolbar's glass title menu, as in a channel window, which switches to any other
/// channel with something for you. Choosing one reads nothing, and the reply goes to that channel's
/// draft. Once it empties, Next goes to the next channel with something for you.
struct InboxPage: View {
    @Environment(AppModel.self) private var model
    /// Kept by whoever shows the page until the person leaves it.
    let inbox: Inbox
    let titleFit: ChannelTitleFit
    let open: (ChannelTarget) -> Void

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
        .onGeometryChange(for: ChannelTitleFit.Span.self) { geometry in
            let frame = geometry.frame(in: .global)
            return ChannelTitleFit.Span(minX: frame.minX, maxX: frame.maxX)
        } action: { titleFit.update(detail: $0) }
        .onChange(of: selected.map { [$0.channel.name, Self.subtitle($0)] }, initial: true) { _, title in
            titleFit.update(title: title?.first ?? "", subtitle: title?.last)
        }
        // The title menu stands in for the system title, which the window keeps for the Window menu.
        .navigationTitle(selected?.channel.name ?? "Inbox")
        .navigationSubtitle(selected.map(Self.subtitle) ?? "")
        .toolbar(removing: selected == nil ? nil : .title)
        .toolbar {
            if let groups, let selected {
                ToolbarItem(placement: .navigation) {
                    ChannelTitleMenu(target: selected.target, api: selected.catalog.api, title: selected.channel.name,
                                     subtitle: Self.subtitle(selected), fit: titleFit) {
                        channelPicker(groups, selected: selected)
                    }
                }
                .visibilityPriority(.high)
                ToolbarSpacer(.flexible)
                ToolbarItem(placement: .primaryAction) {
                    Button("Open Channel", systemImage: "arrow.up.forward.square") { open(selected.target) }
                        .help("Open \(selected.channel.name)")
                }
            }
        }
    }

    private func page(_ group: Inbox.Group, next: Inbox.Group?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(model.servers.shown.filter(\.connection.isFailing), id: \.api.baseURL) { catalog in
                    InboxServerProblem(catalog: catalog)
                }
                if group.isCaughtUp, let next {
                    InboxNext(channel: next.channel.name) { inbox.selection = next.target }
                } else {
                    ChannelInbox(channel: group.channel, catalog: group.catalog, select: { open(group.target) })
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        // Each channel starts at its top.
        .id(group.target)
    }

    /// The title's second line, naming the page and the channel's server.
    private static func subtitle(_ group: Inbox.Group) -> String {
        "Inbox · \(group.catalog.name)"
    }

    /// Every channel with something for you, by server as the sidebar lists them, with the system's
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
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private func channelItems(_ groups: [Inbox.Group]) -> some View {
        ForEach(groups) { group in
            Text(group.channel.name)
                .badge(group.isWaiting ? Text("Input Needed") : group.isCaughtUp ? nil : Text("Unread"))
                .tag(group.target)
        }
    }
}

/// What a channel you've emptied shows while another has something for you: the way to it.
private struct InboxNext: View {
    let channel: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Label("You’re caught up here", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
            Button(action: action) {
                Label("Next: \(channel)", systemImage: "arrow.right")
                    .labelStyle(TrailingIconLabelStyle())
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

/// A label whose symbol follows its title, as Next's arrow points onward.
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.title
            configuration.icon
        }
    }
}

/// A server the page can't reach, so its channels' inboxes may be missing or out of date.
private struct InboxServerProblem: View {
    let catalog: ChannelCatalogStore
    @Environment(\.channelTextScale) private var scale

    var body: some View {
        HStack(spacing: 8) {
            Label("\(catalog.connection.verb) \(catalog.name)", systemImage: "wifi.exclamationmark")
                .font(.system(size: 13 * scale))
                .help(catalog.phase.message ?? "")
            Spacer(minLength: 0)
            Button("Retry") { Task { await catalog.refresh() } }
                .controlSize(.small)
        }
        .padding(.horizontal, 4)
    }
}
