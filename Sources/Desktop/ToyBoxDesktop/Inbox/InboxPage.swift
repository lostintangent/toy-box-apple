import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// One channel's inbox at a time, across every server, starting at the first waiting for a reply.
/// Its name is the toolbar's glass title menu, as in a channel window, which switches to any other
/// channel with something for you. Choosing one reads nothing, and the reply goes to that channel's
/// draft. Once it empties, Next goes to the next channel with something for you. A channel with a
/// widget has a switch to it at the end of the toolbar, as the menu bar has at the end of its heading.
struct InboxPage: View {
    @Environment(AppModel.self) private var model
    /// Kept by whoever shows the page until the person leaves it.
    let inbox: Inbox
    let titleFit: ChannelTitleFit
    let open: (ChannelTarget) -> Void
    /// The channel whose widget you switched to, so any other opens on its inbox.
    @ViewState private var onWidget: ChannelTarget?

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
                let pages = pages(of: selected)
                if pages.switches(on: page(of: selected).wrappedValue) {
                    ToolbarItem(placement: .primaryAction) {
                        InboxPagePicker(inbox: pages, page: page(of: selected))
                    }
                    ToolbarSpacer(.fixed)
                }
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
                let pages = pages(of: group)
                ChannelInbox(inbox: pages, catalog: group.catalog, page: pages.shown(page(of: group).wrappedValue),
                             select: { open(group.target) },
                             next: next.map { next in .init(channel: next.channel.name) { inbox.selection = next.target } })
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        // Each channel starts at its top.
        .id(group.target)
    }

    /// The channel's inbox with its widget, which is a page of its own.
    private func pages(of group: Inbox.Group) -> InboxCards.Inbox {
        var inbox = group.inbox
        inbox.widget = model.widgets.file(for: group.target)
        return inbox
    }

    private func page(of group: Inbox.Group) -> Binding<InboxCards.Inbox.Page> {
        Binding(get: { onWidget == group.target ? .widget : .inbox },
                set: { onWidget = $0 == .widget ? group.target : nil })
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
                .badge(group.channel.attention == .waiting ? Text("Input Needed") : group.channel.inbox.isEmpty ? nil : Text("Unread"))
                .tag(group.target)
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
