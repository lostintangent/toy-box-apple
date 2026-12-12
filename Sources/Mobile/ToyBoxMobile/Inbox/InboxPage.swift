import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// Every channel's inbox on every server in one page, those waiting for a reply first, as the
/// list's cards, each open with its own reply going to that channel's draft. Showing the page reads
/// nothing. It waits for every server, so its order is settled before it holds still, and keeps a
/// card you're reading in place as others above it grow.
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
        .navigationBarTitleDisplayMode(.large)
    }

    private func page(_ groups: [Inbox.Group]) -> some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(model.servers.shown.filter(\.connection.isFailing), id: \.api.baseURL) { catalog in
                    InboxServerProblem(catalog: catalog)
                }
                ForEach(groups) { group in
                    InboxGroupStandIn(group: group, open: open)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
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

/// Stands in for Composer's `InboxCard` until it lands.
private struct InboxGroupStandIn: View {
    let group: Inbox.Group
    let open: (ChannelTarget) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open(group.target) } label: {
                HStack(spacing: 8) {
                    ChannelMark(group.channel.avatar, api: group.catalog.api, size: 28)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(group.channel.name).font(.headline)
                        Text(group.catalog.name).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if group.isCaughtUp {
                Text("You're caught up").foregroundStyle(.secondary)
            }
            ForEach(group.channel.inbox, id: \.sequence) { message in
                Text(message.text)
                    .foregroundStyle(message.request == true ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.fill.tertiary))
    }
}
