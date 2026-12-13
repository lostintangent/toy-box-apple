import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// Every channel's inbox on every server in one page, those waiting for a reply first, as the
/// list's cards, each open with its own reply going to that channel's draft. Showing the page reads
/// nothing. It waits for every server and its peers before it shows, so its order holds still, and
/// keeps a card you're reading in place as others above it grow.
struct InboxPage: View {
    @Environment(AppModel.self) private var model
    /// Kept by whoever shows the page until the person leaves it.
    let inbox: Inbox
    @ViewState private var cards: InboxCards
    @ViewState private var position: ChannelTarget?

    init(inbox: Inbox) {
        self.inbox = inbox
        _cards = .init(initialValue: InboxCards(checks: CardChecks(), draft: {
            .shared(serverURL: $0.api.baseURL, channelID: $0.id, imageIsReadable: ComposerSession.imageIsReadable)
        }))
    }

    var body: some View {
        Group {
            if let groups = inbox.groups(in: model.servers.shown, readingPeers: model.servers.isReadingPeers,
                                         open: model.openChannels) {
                page(groups)
            } else {
                Text("Connecting…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Inbox")
        .navigationBarTitleDisplayMode(.large)
        // A reply's words stay in its channel's draft, which the channel's own composer opens with.
        .onDisappear { cards.leave() }
    }

    private func page(_ groups: [Inbox.Group]) -> some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(model.servers.shown.filter(\.connection.isFailing), id: \.api.baseURL) { catalog in
                    InboxServerProblem(catalog: catalog)
                }
                ForEach(groups) { group in
                    InboxCard(channel: group.channel, catalog: group.catalog, cards: cards, showsServer: true)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollPosition(id: $position, anchor: .top)
        .overlay {
            if groups.isEmpty {
                ContentUnavailableView("You’re caught up", systemImage: "tray",
                                       description: Text("Requests and messages for you from every channel show up here."))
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
