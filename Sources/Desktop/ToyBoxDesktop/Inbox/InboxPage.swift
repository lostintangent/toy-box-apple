import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// Every channel's inbox on every server in one page, those waiting for a reply first. Each group is
/// that channel's own inbox, with its own reply going to that channel's draft, under a header that
/// names its server and opens it. Showing the page reads nothing. It waits for every server, so
/// its order is settled before it holds still, and keeps a group you're reading in place as others
/// above it grow.
struct InboxPage: View {
    @Environment(AppModel.self) private var model
    /// Kept by whoever shows the page until the person leaves it.
    let inbox: Inbox
    let open: (ChannelTarget) -> Void
    @ViewState private var position: ChannelTarget?

    /// Every server in the list has answered or given up, so the page's order won't move once it
    /// shows. A peer that joins the list later is something new, so its channels join below.
    private var isSettled: Bool {
        model.servers.shown.allSatisfy { $0.isLoaded || $0.connection == .cannotConnect }
    }

    var body: some View {
        Group {
            if isSettled {
                page(inbox.groups(in: model.servers.shown, open: model.openChannels))
            } else {
                Text("Connecting…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Inbox")
    }

    private func page(_ groups: [Inbox.Group]) -> some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ForEach(model.servers.shown.filter(\.connection.isFailing), id: \.api.baseURL) { catalog in
                    InboxServerProblem(catalog: catalog)
                }
                ForEach(groups) { group in
                    InboxGroup(group: group, open: open)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: 720)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $position, anchor: .top)
        .overlay {
            if groups.isEmpty {
                ContentUnavailableView("You're caught up", systemImage: "tray",
                                       description: Text("Requests and news for you from every channel show up here."))
            }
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

/// One channel's inbox, under a header with its mark, its name and its server, which opens it.
private struct InboxGroup: View {
    let group: Inbox.Group
    let open: (ChannelTarget) -> Void
    @Environment(\.channelTextScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { open(group.target) } label: {
                    HStack(spacing: 8) {
                        ChannelMark(group.channel.avatar, api: group.catalog.api, size: 24 * scale)
                        Text(group.channel.name)
                            .font(.system(size: 15 * scale, weight: .semibold))
                            .lineLimit(1)
                        Text(group.catalog.name)
                            .font(.system(size: 12 * scale))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(group.channel.name), \(group.catalog.name)")
                .accessibilityHint("Opens the channel")
                Spacer(minLength: 8)
                Button("Open", systemImage: "arrow.up.forward.square") { open(group.target) }
                    .controlSize(.small)
                    .help("Open \(group.channel.name)")
            }
            InboxGroupStandIn(group: group)
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.fill.quaternary)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator, lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
    }
}

/// Stands in for Shell's `ChannelInbox` until it lands.
private struct InboxGroupStandIn: View {
    let group: Inbox.Group
    @Environment(\.channelTextScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if group.isCaughtUp {
                Text("You're caught up").foregroundStyle(.secondary)
            }
            ForEach(group.channel.inbox, id: \.sequence) { message in
                Text(message.text)
                    .font(.system(size: 13 * scale))
                    .foregroundStyle(message.request == true ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
