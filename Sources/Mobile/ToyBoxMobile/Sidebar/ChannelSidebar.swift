import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI
import UIKit

struct ChannelSidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(ManagementPresenter.self) private var management
    var searchFocused: FocusState<Bool>.Binding
    /// The split view shows one column at a time, as on a folded Duo.
    let isCollapsed: Bool
    @ViewState private var query = ""
    @ViewState private var pull = PullGesture()
    /// True while a finger or a fling still moves the list.
    @ViewState private var isScrolling = false
    @ViewState private var checks: CardChecks
    @ViewState private var talk: TalkRecorder
    @ViewState private var cards: InboxCards
    /// The list's visible area in global space.
    @ViewState private var listBounds: CGRect = .zero
    /// The list's visible area with its bars showing, which the open card fits inside.
    @ViewState private var viewport = ChannelListViewport()
    /// The open card's row in global space, from its first layout at each width, since a swipe or a
    /// push only slides it and an open or fold only changes its height.
    @ViewState private var cardFrame: CGRect?
    /// The open card's row in the list's own space, kept from its first layout at each width, since a
    /// swipe slides it sideways. A push slides the whole list, so a card that first lays out mid-push
    /// still finds the list's edge.
    @ViewState private var cardRow: CGRect?
    /// The card opening now at its full height, from its first layout, which scrolls it into view.
    @ViewState private var revealed: InboxCardReveal?
    /// Whether the list is scrolling the opening card into view, so its growth lifts the rows above.
    @ViewState private var isRevealing = false
    /// The servers whose sections are collapsed, by address.
    @ViewState private var collapsed: Set<URL> = []
    /// The servers whose Archived rows the person opened, by address.
    @ViewState private var openArchives: Set<URL> = []
    @AppStorage(ShowArchivedChannels.key) private var showsArchived = false

    init(searchFocused: FocusState<Bool>.Binding, isCollapsed: Bool) {
        self.searchFocused = searchFocused
        self.isCollapsed = isCollapsed
        // Both cards share the list's done checks, so a row wears one check whichever card sent.
        let checks = CardChecks()
        let draft: @MainActor (ChannelStore) -> ComposerDraft = {
            .shared(serverURL: $0.api.baseURL, channelID: $0.id, imageIsReadable: ComposerSession.imageIsReadable)
        }
        _checks = .init(initialValue: checks)
        _talk = .init(initialValue: TalkRecorder(system: .live, checks: checks, draft: draft))
        _cards = .init(initialValue: InboxCards(checks: checks, draft: draft))
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A listed channel on its server.
    private struct Listed {
        var channel: Channel
        var target: ChannelTarget
        var catalog: ChannelCatalogStore
        var listing: ChannelListing
    }

    private func isExpanded(_ catalog: ChannelCatalogStore) -> Bool {
        !collapsed.contains(catalog.api.baseURL)
    }

    private func expansion(of catalog: ChannelCatalogStore) -> Binding<Bool> {
        let server = catalog.api.baseURL
        return Binding(get: { !collapsed.contains(server) }, set: { expanded in
            if expanded { collapsed.remove(server) } else { collapsed.insert(server) }
        })
    }

    /// A server's channels that match the search, pinned first.
    private func listed(in catalog: ChannelCatalogStore) -> [Listed] {
        listed(catalog.channels.listOrder, in: catalog)
    }

    /// A server's archived channels that match the search, which its Archived row holds while
    /// they're shown.
    private func archived(in catalog: ChannelCatalogStore) -> [Listed] {
        showsArchived ? listed(catalog.channels.archived, in: catalog) : []
    }

    private func listed(_ channels: [Channel], in catalog: ChannelCatalogStore) -> [Listed] {
        let listing = model.listing(for: catalog)
        let server = catalog.api.baseURL
        return talk.ordered(cards.ordered(channels.filter { $0.matches(trimmedQuery) }, on: server), on: server).compactMap { channel in
            catalog.target(channel.id).map { Listed(channel: channel, target: $0, catalog: catalog, listing: listing) }
        }
    }

    /// The Archived row shows its channels once opened, and while a search matches one.
    private func isArchiveOpen(_ catalog: ChannelCatalogStore) -> Bool {
        openArchives.contains(catalog.api.baseURL) || !trimmedQuery.isEmpty
    }

    /// How far a card reaches past its row's trailing side. A folded list ends where its rows do, so
    /// the card's content steps in there instead.
    private var reach: CGFloat {
        min(max(listBounds.width - (cardRow?.maxX ?? listBounds.width), 0), InboxCard.margin)
    }

    /// Whether a row opens its inbox card rather than its channel: it has something for you, and the
    /// unfolded detail column isn't already showing it.
    private func isMarked(_ target: ChannelTarget, inbox: [ChannelMessage]) -> Bool {
        !model.openChannels.contains(target) && !inbox.isEmpty
    }

    /// Every row the list shows, through each expanded server in order.
    private var listed: [Listed] {
        model.servers.shown.filter(isExpanded).flatMap { catalog in
            listed(in: catalog) + (isArchiveOpen(catalog) ? archived(in: catalog) : [])
        }
    }

    private func channelList(now: Date) -> some View {
        @Bindable var model = model
        let listed = listed
        let targets = listed.map(\.target)
        let rows = Rows(hiddenLines: cards.hiddenLines(order: targets), now: now)
        // Opening a channel, Settings or Screens, a management flow or Search ends a card held over the list.
        let listContext: [AnyHashable?] = [model.selection, model.cover, management.flow?.id,
                                           searchFocused.wrappedValue]
        return ScrollViewReader { proxy in
            // Every server has its section, even one, so the list always says whose channels it
            // shows and adding a second never reshapes it.
            List(selection: $model.selection) {
                ForEach(model.servers.shown, id: \.api.baseURL) { catalog in
                    Section(isExpanded: expansion(of: catalog)) {
                        section(catalog, rows: rows)
                    } header: {
                        let expansion = expansion(of: catalog)
                        ChannelSidebarServerHeader(catalog: catalog, isExpanded: expansion,
                                                   attention: expansion.wrappedValue ? nil
                                                       : model.listing(for: catalog).collapsedAttention) {
                            model.cover = .settings
                        }
                    }
                    .listSectionSeparator(.hidden)
                }
            }
            .accessibilityIdentifier("channel-list")
            .defaultScrollAnchor(isRevealing ? .bottom : nil, for: .sizeChanges)
            // Runs once the list has reported its own frame from the same layout, so the two agree
            // even while a push slides them.
            .onChange(of: cardFrame) { _, frame in
                if let frame { cardRow = frame.offsetBy(dx: -listBounds.minX, dy: -listBounds.minY) }
            }
            .onChange(of: cards.opening) { _, opening in
                if opening == nil { revealed = nil; isRevealing = false }
            }
            // A card the person opens comes fully into view once, as it starts to open, aimed at its
            // full height since the list grows its row with it. Scrolling it again as it grows would
            // chase the list's bars, and a finger on either list.
            .onChange(of: revealed) { _, card in
                if let card { reveal(card, in: proxy) }
            }
        }
        .onScrollPhaseChange { _, phase in
            pull.isTouching = phase == .tracking || phase == .interacting
            isScrolling = pull.isTouching || phase == .decelerating
        }
        .talkList(talk, targets: targets, onGlass: !isCollapsed, endsWhenChanging: listContext) { target in
            if let item = listed.first(where: { $0.target == target }) {
                row(item, now: now)
            }
        }
        .dictationAccessSheet(talk.dictation)
        .inboxCardList(cards, targets: targets, bounds: $listBounds,
                       endsWhenChanging: listContext) { target, maxHeight in
            if let item = listed.first(where: { $0.target == target }) {
                card(item, now: now, isLifted: true, maxHeight: maxHeight)
            }
        } row: { target in
            if let item = listed.first(where: { $0.target == target }) {
                row(item, now: now)
                    .padding(.leading, InboxCard.margin)
                    .padding(.trailing, reach)
            }
        }
        .onChange(of: listBounds) { _, bounds in viewport = viewport.applying(bounds) }
    }

    /// What every row reads from the list as a whole.
    private struct Rows {
        var hiddenLines: Set<ChannelTarget>
        var now: Date
    }

    private func reveal(_ card: InboxCardReveal, in proxy: ScrollViewProxy) {
        // A card opened while another was still opening replaces that one's reveal.
        isRevealing = false
        guard cards.opened == card.target, !cards.isLifted, !isScrolling else { return }
        if card.frame.minY < listBounds.minY {
            withAnimation(CardMotion.open.animation) { proxy.scrollTo(card.target, anchor: .top) }
        } else if card.frame.maxY > listBounds.maxY {
            // The row is still its own height, so it lands at the bottom, then grows upward into view.
            isRevealing = true
            withAnimation(CardMotion.open.animation) { proxy.scrollTo(card.target, anchor: .bottom) }
        }
    }

    private func card(_ item: Listed, now: Date, isLifted: Bool = false, maxHeight: CGFloat) -> InboxCard {
        let inbox = InboxCards.Inbox(target: item.target, channel: item.listing.channel(item.channel),
                                     agents: item.listing.agents(item.channel))
        return InboxCard(inbox: inbox, catalog: item.catalog, cards: cards, now: now, isLifted: isLifted,
                         maxHeight: maxHeight)
    }

    /// A server's placeholders while it first connects, then its channels, then its Archived row
    /// and, while it's open, the archived channels.
    @ViewBuilder private func section(_ catalog: ChannelCatalogStore, rows: Rows) -> some View {
        if catalog.phase == .connecting {
            ForEach(0..<3) { _ in
                ChannelSidebarPlaceholder(isCollapsed: isCollapsed)
                    .listRowInsets(.vertical, 0)
                    .listRowSeparator(.hidden)
            }
        } else {
            let archived = archived(in: catalog)
            section(listed(in: catalog), rows: rows)
            if !archived.isEmpty {
                let isOpen = isArchiveOpen(catalog)
                SidebarArchivedRow(count: archived.count, isOpen: isOpen) {
                    let server = catalog.api.baseURL
                    withAnimation {
                        if openArchives.contains(server) { openArchives.remove(server) } else { openArchives.insert(server) }
                    }
                }
                .listRowInsets(.vertical, 0)
                if isOpen { section(archived, rows: rows) }
            }
        }
    }

    private func section(_ items: [Listed], rows: Rows) -> some View {
        ForEach(items, id: \.target) { item in
            listRow(item, rows: rows)
        }
        // Gives Edit its red minus, which reveals the row's own Delete.
        .onDelete { offsets in offsets.forEach { delete(items[$0]) } }
    }

    private func listRow(_ item: Listed, rows: Rows) -> some View {
        let target = item.target
        let channel = item.listing.channel(item.channel)
        let marked = isMarked(target, inbox: channel.inbox)
        let isOpen = cards.opened == target
        // A card folds back into the button that opened it, even once read through, so its row
        // returns where it rests, and only then becomes a link.
        let isButton = marked || cards.folding == target
        let isCard = isOpen || cards.landing == target || checks[target] != nil
        // UIKit lifts a menu over whatever's out, and Delete here has no confirmation, so a row
        // offers neither while a note or card is out, nor as the open card itself.
        let offersActions = !talk.isLifted && !cards.isLifted && !isOpen
        // A card opens and shrinks from its row's top, inside the row and in the card's shape, which
        // reaches past the row's sides, and the row grows and shrinks with it, moving the rows below.
        // A card's row ends at the card's own edge, so its corners stay round as it shrinks.
        let isCardOut = isOpen && !cards.isMessaging
        return InboxCardResizingRow(isCardOut: isCardOut, tally: InboxCardRowStack.tally(of: channel)) {
            rowContent(item, marked: marked, isButton: isButton, isOpen: isOpen, now: rows.now)
        }
            // The open row, with its card in place or lifted from it by Message.
            .background {
                if isOpen { Color.clear.onResize { if $0.width != cardFrame?.width { cardFrame = $0 } } }
            }
            .inboxCardRow(target, cards: cards, leading: InboxCard.margin, trailing: reach)
            .clipShape(CardShape(overflow: InboxCard.margin + (isCard ? reach : InboxCard.margin),
                                 animatesOverflow: false)
                .offset(x: -InboxCard.margin))
            // A marked row opens its card rather than its channel.
            .selectionDisabled(marked || isOpen)
            .opacity(cards.isLifted && !isOpen ? 0.4 : 1)
            .animation(.easeInOut(duration: 0.25), value: cards.isLifted)
            .listRowInsets(.vertical, 0)
            .contextMenu {
                if offersActions { contextMenu(item) }
            } preview: {
                ChannelSidebarPreview(channel: item.listing.channel(item.channel),
                                      agents: item.listing.agents(item.channel))
            }
            // Revealing Delete is its confirmation, so it deletes with no alert.
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if offersActions {
                    Button(role: .destructive) {
                        delete(item)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .labelStyle(.iconOnly)
                    .disabled(!model.canManageChannels(on: item.catalog))
                }
            }
            .deleteDisabled(!model.canManageChannels(on: item.catalog))
            // UIKit hides the line under a selected row until its highlight fades, which
            // lingers after Back on the folded phone.
            .talkRow(target, recorder: talk, offered: !searchFocused.wrappedValue && !cards.isLifted && !isOpen,
                     line: rows.hiddenLines.contains(target) ? .hidden : isCollapsed ? .visible : .automatic,
                     message: { cards.message(target, order: listed.map(\.target)) }) {
                talk(to: item)
            }
            .background { TalkRowLine(isHidden: talk.hiddenLines.contains(target) || rows.hiddenLines.contains(target)) }
    }

    /// A channel's row: its open card, a marked row, which opens the card, or a quiet row, which opens
    /// the channel. A card from Message lifts straight from its row, which stays a row beneath it.
    @ViewBuilder private func rowContent(_ item: Listed, marked: Bool, isButton: Bool, isOpen: Bool,
                                         now: Date) -> some View {
        if isOpen && !cards.isMessaging {
            card(item, now: now, maxHeight: viewport.frame.height - 16)
                .padding(.leading, -InboxCard.margin)
                .padding(.trailing, -reach)
                // The card lays out at its full height from the start of its open, as its row grows.
                .onResize { frame in
                    if cards.opening == item.target, revealed?.target != item.target {
                        revealed = InboxCardReveal(target: item.target, frame: frame)
                    }
                }
                .layoutValue(key: InboxCardRowStack.IsCard.self, value: true)
        } else if isButton {
            // A plain button answers only on what it draws, so the whole row takes the tap. A row read
            // through while its card folds opens the channel, as the link it becomes does.
            Button {
                if marked {
                    cards.open(item.target, order: listed.map(\.target))
                } else {
                    model.selection = item.target
                }
            } label: {
                row(item, now: now).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(marked ? "Shows the inbox" : "")
        } else {
            NavigationLink(value: item.target) { row(item, now: now) }
                .navigationLinkIndicatorVisibility(.hidden)
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            channelList(now: context.date)
        }
        .listStyle(.plain)
        // The scroll view spans the side safe areas, so a swiped row would slide under the folded
        // Duo's rail. Clipping sideways keeps it in the content area while rows still scroll under
        // the title and bottom bar. The unfolded sidebar stays unclipped.
        .mask { Rectangle().ignoresSafeArea(edges: isCollapsed ? .vertical : .all) }
        .overlay {
            emptyState
        }
        .navigationTitle("Toy Box")
        .navigationBarTitleDisplayMode(.inline)
        // The unfolded sidebar's column has room for its controls, not a title, as on the Mac.
        .toolbar(removing: isCollapsed ? nil : .title)
        .searchable(text: $query, placement: .toolbar, prompt: "Search")
        // A full search field makes UIKit cancel the first pull to refresh after Back, so the
        // collapsed list minimizes it. The overlay sidebar keeps the field, since UIKit places
        // the minimized button beyond its trailing edge.
        .searchToolbarBehavior(isCollapsed ? .minimize : .automatic)
        .searchFocused(searchFocused)
        .focusedValue(\.channelListFocused, true)
        .refreshable {
            await model.refreshCatalog()
            await pull.released()
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { ChannelSidebarEditMenu() }
            ToolbarItem(placement: .primaryAction) {
                Button("New Channel", systemImage: "plus") { management.present(.newChannel(server: model.selectedServer)) }
                    .disabled(!model.canCreateChannel)
            }
            // Screens and Terminal look into the server's Mac, so they share a group apart from New
            // Channel. The unfolded sidebar keeps all three in one, which UIKit folds into ••• when narrow.
            if isCollapsed {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                // A toolbar ignores SwiftUI's rendering mode, and the symbol's own mode shades its screen.
                let outline = UIImage(systemName: "display",
                                      withConfiguration: UIImage.SymbolConfiguration.preferringMonochrome())
                Button { model.cover = .screens } label: {
                    Label { Text("Screens") } icon: { Image(uiImage: outline ?? UIImage()) }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Terminal", systemImage: "apple.terminal") { model.cover = .terminal }
            }
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button("Settings", systemImage: "gearshape") { model.cover = .settings }
            }
        }
        // The folded rail is the bottom bar stood on end, so a lifted card's keyboard would squeeze it.
        .toolbarVisibility(isCollapsed && cards.isLifted ? .hidden : .automatic, for: .bottomBar)
    }

    private func row(_ item: Listed, now: Date) -> some View {
        let (channel, listing) = (item.channel, item.listing)
        let agents = listing.agents(channel)
        let current = listing.channel(channel)
        return ChannelSidebarRow(
            channel: current, agents: agents,
            working: listing.working(channel, agents: agents),
            attention: listing.attention(channel), now: now, api: item.catalog.api, isCollapsed: isCollapsed,
            talk: talk.target == item.target ? talk : nil,
            check: checks[item.target], cardInset: InboxCard.margin - reach,
            opensChannel: !isMarked(item.target, inbox: current.inbox)
        )
    }

    private func talk(to item: Listed) {
        talk.start(item.catalog.channel(id: item.channel.id), name: item.channel.name,
                   contextualNames: item.listing.agents(item.channel).map(\.name), catalog: item.catalog,
                   order: listed.map(\.target))
    }

    /// A revealed Delete skips the deletion's question, so its alert appears only if it fails.
    private func delete(_ item: Listed) {
        let flow = ManagementFlow.deleteChannel(item.target)
        management.present(flow)
        Task.immediate { await management.delete(flow, on: item.catalog) }
    }

    /// The empty state waits until every server has answered with nothing.
    private var isEmpty: Bool {
        model.servers.shown.allSatisfy { $0.phase == .connected && listed(in: $0).isEmpty && archived(in: $0).isEmpty }
    }

    @ViewBuilder private var emptyState: some View {
        if isEmpty {
            if trimmedQuery.isEmpty {
                ContentUnavailableView {
                    Label("Your channels live here", systemImage: "bubble.left.and.bubble.right")
                } actions: {
                    Button("New Channel") { management.present(.newChannel(server: model.selectedServer)) }
                        .frame(minHeight: 44)
                        .disabled(!model.canCreateChannel)
                }
            } else {
                ContentUnavailableView {
                    Label("No channels match \"\(trimmedQuery)\"", systemImage: "magnifyingglass")
                } actions: {
                    Button("Clear Search") { query = "" }
                        .frame(minHeight: 44)
                }
            }
        }
    }

    @ViewBuilder private func contextMenu(_ item: Listed) -> some View {
        let channel = item.channel
        Button("Open Channel", systemImage: "bubble.left.and.bubble.right") {
            model.selection = item.target
        }
        if channel.canMarkRead {
            Button("Mark as Read", systemImage: "checkmark.message") {
                Task { await item.catalog.markRead(channel.id) }
            }
        }
        Button("Open in Toy Box", systemImage: "arrow.up.forward.square") {
            model.openInToyBox(item.target)
        }
        .disabled(model.channelURL(item.target) == nil)
        if let path = channel.directory, !path.isEmpty {
            Button("Copy Folder Path", systemImage: "doc.on.doc") { UIPasteboard.general.string = path }
        }
        Divider()
        Group {
            ChannelGroupMenuItems(channel.id, in: item.catalog)
            Button("Edit Channel", systemImage: "pencil") {
                management.present(.editChannel(item.target))
            }
        }
        .disabled(!model.canManageChannels(on: item.catalog))
        Divider()
        Button("Delete Channel", systemImage: "trash", role: .destructive) {
            management.present(.deleteChannel(item.target))
        }
        .disabled(!model.canManageChannels(on: item.catalog))
    }
}

/// UIKit ends a pull to refresh in place when its action returns while the finger is still down,
/// dropping the spinner and jolting the list mid-pull. Holding the action until the finger lifts
/// lets the control settle and collapse as it does after a slower load.
@MainActor @Observable private final class PullGesture {
    var isTouching = false

    func released() async {
        for await touching in Observations({ self.isTouching }) where !touching { return }
    }
}

private struct ChannelSidebarPreview: View {
    let channel: Channel
    let agents: [ChannelAgent]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(channel.name).font(.headline)
            if let path = channel.directory, !path.isEmpty {
                Label(path, systemImage: "folder").font(.footnote)
            }
            if let purpose = channel.purpose, !purpose.isEmpty {
                Text(purpose).font(.footnote)
            }
            Text("Team: " + agents.map(\.name).formatted(.list(type: .and)))
                .font(.footnote)
                .foregroundStyle(ChannelInk.secondary)
        }
        .padding(16)
    }
}

private struct ChannelSidebarPlaceholder: View {
    let isCollapsed: Bool

    var body: some View {
        HStack(spacing: 12) {
            ChannelMark.shape(size: 28).fill(.quaternary).frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 4).fill(.quaternary).frame(width: 128, height: 12)
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 4).fill(.quaternary).frame(width: 32, height: 8)
                        // Real rows' times sit before the collapsed list's chevron.
                        if isCollapsed {
                            Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).hidden()
                        }
                    }
                }
                RoundedRectangle(cornerRadius: 4).fill(.quaternary).frame(width: 96, height: 8)
            }
        }
        .padding(.vertical, 12)
        .frame(minHeight: 72)
        .accessibilityHidden(true)
    }
}

/// The list's Edit menu, like Messages, which holds Show Archived Channels folded and unfolded and
/// enters edit mode, where it's the system's Done.
private struct ChannelSidebarEditMenu: View {
    @Environment(\.editMode) private var editMode

    var body: some View {
        if editMode?.wrappedValue.isEditing == true {
            EditButton()
        } else {
            Menu("Edit") {
                ShowArchivedChannels()
                Button("Delete Channels", systemImage: "minus.circle") {
                    withAnimation { editMode?.wrappedValue = .active }
                }
            }
        }
    }
}

/// A server's section header: its name, led by its dot only while it's
/// failing, then its channel count once its catalog has loaded, which collapse and expand its
/// channels. A collapsed one trails what its hidden rows would show, the waiting symbol or else the
/// unread dot, in their mark's slot, since the list is where its answers arrive. A failing
/// server's dot is its own button, over the header's, which opens the failure. There's no banner,
/// pill or Retry, since pull to refresh already retries.
private struct ChannelSidebarServerHeader: View {
    let catalog: ChannelCatalogStore
    @Binding var isExpanded: Bool
    /// What it marks while collapsed: waiting or unread, and nil while expanded.
    let attention: Channel.Attention?
    let openSettings: () -> Void

    var body: some View {
        let connection = catalog.connection
        let failure = catalog.phase.message
        let host = ChannelCatalogStore.name(of: catalog.api.baseURL.absoluteString)
        // Archived channels wait in the Archived row, so the count leaves them out.
        let channels = catalog.state.map { _ in catalog.channels.count { $0.group != .archived } }
        let value = [channels.map { "\($0) \($0 == 1 ? "channel" : "channels")" },
                     catalog.name == host ? nil : host,
                     connection.accessibilityValue,
                     attention == .waiting ? "waiting for you" : attention == .unread ? "unread" : nil]
            .compactMap(\.self)
        Button {
            withAnimation { isExpanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                // A healthy server's name starts at the header's edge.
                if connection.isFailing {
                    Color.clear.frame(width: SidebarFailureDot.size, height: SidebarFailureDot.size)
                }
                Text(catalog.name).lineLimit(1).truncationMode(.middle)
                if let channels {
                    Text(channels, format: .number)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Spacer(minLength: 0)
                ChannelAttentionMark(attention, font: .subheadline.weight(.semibold))
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .font(.title3.bold())
            // A section header draws in its own secondary style, which `.primary` would follow.
            .foregroundStyle(Color.primary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(catalog.name)
        .accessibilityValue(value.joined(separator: ", "))
        .accessibilityHint(isExpanded ? "Hides this server's channels" : "Shows this server's channels")
        .accessibilityAddTraits(.isHeader)
        .overlay(alignment: .leading) {
            if let failure {
                SidebarFailureDot(connection: connection, server: host, failure: failure, openSettings: openSettings)
            }
        }
    }
}

/// A card the person just opened, at its full height.
private struct InboxCardReveal: Equatable {
    var target: ChannelTarget
    var frame: CGRect
}
