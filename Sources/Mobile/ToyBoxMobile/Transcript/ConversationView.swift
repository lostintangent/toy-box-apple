import ToyBoxClient
import ToyBoxIntelligence
import ToyBoxKit
import SwiftUI
import ToyBoxUI

struct ConversationView: View {
    let store: ChannelStore
    @Environment(AppModel.self) private var model
    @Environment(ChannelInteraction.self) private var interaction
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.channelIntelligence) private var intelligence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var rowBuilder = TranscriptRowBuilder()
    @ViewState private var list = TranscriptListLink()
    @ViewState private var visit = TranscriptVisit()
    @ViewState private var showsJumpToLatest = false
    @ViewState private var showsWorkingNow = false
    @ViewState private var showsBookmarks = false
    @ViewState private var revealer = TranscriptReveal()
    /// A reveal requested before landing, such as a request alert's, opens on its message. The
    /// rows stay hidden while it pages, so the reader never sees New first.
    @ViewState private var landsOnReveal = false
    /// The request whose reveal is running, which a repeated change mustn't start twice.
    @ViewState private var startedReveal: UUID?
    @ViewState private var expanded: Set<String> = []
    @ViewState private var catchUp: TranscriptCatchUpSession?
    @ViewState private var find: TranscriptFind = {
        let find = TranscriptFind()
        find.revealsWhileTyping = false
        return find
    }()

    private var rows: [TranscriptRow] {
        guard let lead = store.roster.first else { return [] }
        return rowBuilder.rows(store.messages,
                               lead: lead, members: Array(store.roster.dropFirst()),
                               unreadAfter: visit.unreadAfter(in: store),
                               filter: interaction.messageView, bookmarks: store.bookmarks,
                               answered: store.repliedThrough)
    }

    private var items: [TranscriptItem] { TranscriptItem.items(rows) }

    var body: some View {
        let items = items
        let channel = TranscriptRowChannel(id: store.id, agents: store.roster, api: store.api)
        let statusReactions = store.statusReactions
        let card = interaction.messageView == .all ? catchUp.map { (session: $0, store: store) } : nil
        let requestChoices = TranscriptRequestChoices(store: store,
                                                      isConnected: store.phase.isConnected)
        let bookmarks = Set(store.bookmarks)
        let isConnected = store.phase.isConnected
        let findHighlights = find.highlights(TranscriptFindHighlight.phone)
        let sending = store.sending
        let sendingDividers = TranscriptRowBuilder.pendingDividers(sending.map(\.message),
                                                                   after: items.last?.messages.last, roster: store.roster)
        let attempts = Dictionary(sending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listRows = TranscriptListRow.rows(items, sending: sending.map { ($0.id, sendingDividers[$0.id.uuidString]) },
                                              showsOlderHistory: store.hasOlderMessages)
        // The whole column, like the Mac. Each message caps its own line length instead.
        let edge = transcriptEdgeInset(sizeClass)
        GeometryReader { proxy in
            // The bars' insets reach the list in the layout pass that changes them, so the rows never
            // settle under a bar that grew, or move once it has.
            TranscriptList(rows: listRows.map { row in
                let content: TranscriptListRowView.Content = switch row.content {
                case .olderHistory:
                    .olderHistory(TranscriptPagingAccessory(isLoading: store.isLoadingOlder, error: store.historyError) {
                        Task { await loadOlder(retrying: true) }
                    })
                case .divider(let divider):
                    .divider(TranscriptDividerRow(divider: divider, catchUp: divider.unread ? card : nil))
                case .item(let item):
                    .item(TranscriptItemView(item: item, channel: channel,
                                             statusReactions: item.statusReactions(statusReactions),
                                             isHighlighted: item.messages.contains { $0.sequence == revealer.highlightedSequence },
                                             isExpanded: expanded.contains(item.id),
                                             findHighlight: item.messages.lazy.compactMap { findHighlights[$0.sequence] }.first,
                                             choices: requestChoices?.offersChoices(in: item.messages) == true ? requestChoices : nil,
                                             bookmark: item.bookmarkable
                                                 ? TranscriptBookmark(sequence: item.sequence, bookmarks: bookmarks,
                                                                      isConnected: isConnected, store: store)
                                                 : nil,
                                             onChoose: { interaction.choose($0, store: store) }) { expands in
                        // Keep the tapped message's top where it is, or bring it back when it collapses.
                        list.setExpanded(expands, forRow: item.id)
                        if expands { expanded.insert(item.id) } else { expanded.remove(item.id) }
                    })
                case .sending(let id):
                    attempts[id].map {
                        .sending(TranscriptSending(message: $0, outbox: store.outbox, isConnected: isConnected,
                                                   channel: channel))
                    } ?? .empty
                case .empty:
                    .empty
                }
                return TranscriptListRowView(row: row, content: content, edge: edge, dismissKeyboard: dismissKeyboard)
            }, kind: \.kind, item: \.row.transcriptItem, viewID: interaction.messageView, insets: proxy.safeAreaInsets,
                           isFinding: find.isPresented, link: list)
            // The rows scroll under the bars and keyboard, which reach them as the list's insets.
            .ignoresSafeArea()
            .opacity(landsOnReveal ? 0 : 1)
        }
        // The conversation owns the generation, so a card that leaves the list never cancels it.
        .task(id: catchUp?.generation) { await catchUp?.run() }
        // A bar rather than an overlay, so the end of the conversation settles clear of them, a
        // revealed match lands above Find, and the scroll edge effect reaches up behind them. Their glass
        // stays plain, like the toolbar's, at the accepted cost of a faint placeholder over bright images.
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if find.isPresented {
                TranscriptFindAccessory(find: find, channelName: store.state?.channel.name ?? store.id,
                                        focusRequest: interaction.findRequest,
                                        navigate: navigateFind, close: { swapFind(presented: false) })
                    .findSwapTransition()
            } else {
                TranscriptFloatingAccessories(store: store, showsJumpToLatest: showsJumpToLatest,
                                              showsWorkingNow: $showsWorkingNow, showsBookmarks: $showsBookmarks) {
                    jumpToLatest()
                }
                .findSwapTransition()
            }
        }
        .onChange(of: find.isPresented, initial: true) { interaction.isFinding = find.isPresented }
        .overlay(alignment: .top) {
            if store.isLoaded, let message = store.phase.message {
                // It has no Retry, since the channel is already reconnecting.
                ReconnectingNotice(failure: message)
                    .padding(.top, 8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            } else if landsOnReveal {
                // The paging row is hidden with the rows, so its progress shows here instead, without
                // the accessory's delay, since it follows Connecting's spinner.
                ProgressView().frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .overlay {
            if store.phase != .deleted {
                TranscriptPlaceholder(store: store, isEmpty: items.isEmpty && store.sending.isEmpty)
            }
        }
        .onChange(of: items.map(\.id), initial: true) { land(items) }
        // An empty channel or Message View lands too, on its empty row, so it can page for earlier rows.
        .onChange(of: store.isLoaded && store.phase.isConnected) { land(items) }
        .onChange(of: store.sending.map(\.id)) { old, _ in
            if ChannelOutbox.Message.startsPost(in: store.sending, after: old) { jumpToLatest() }
        }
        .onChange(of: interaction.findRequest) { openFind() }
        .onChange(of: interaction.findNavigation?.token) {
            openFind()
            navigateFind(interaction.findNavigation?.direction ?? 1)
        }
        .onChange(of: store.messages) { if find.isPresented { prepareFind() } }
        .task(id: find.work) {
            guard find.isPresented else { return }
            prepareFind()
            await find.searchOlder { try await store.api.history(channelId: store.id, before: $0).messages }
        }
        .onDisappear {
            find.close()
            interaction.isFinding = false
        }
        .onChange(of: interaction.jumpToLatestRequest) { jumpToLatest() }
        // A request routed before the conversation appears waits here for the channel to load and
        // for its first layout. A store that's already loaded would otherwise reveal before either.
        // SwiftUI can end the conversation's tasks as it opens without starting them again, so a
        // reveal belongs to its request and runs to its end, where it lands if it didn't reveal.
        .onChange(of: store.isLoaded ? interaction.revealRequestToken : nil, initial: true) {
            guard store.isLoaded, let request = interaction.revealRequest,
                  request.token != startedReveal else { return }
            startedReveal = request.token
            Task { await reveal(sequence: request.sequence, token: request.token) }
        }
        .onChange(of: read.isLooking) { _, looking in visit.look(looking, hasLanded: list.hasLanded) }
        // Jump to Latest shows once the reader is away from the end.
        .onChange(of: list.isAtEnd) { _, isAtEnd in
            withAnimation(.easeOut(duration: 0.2)) { showsJumpToLatest = !isAtEnd }
        }
        // Older history loads while the reader is near the top, a page at a time.
        .task(id: olderPage) { await loadOlder() }
        .onChange(of: read.sequence, initial: true) { _, sequence in
            if let sequence, visit.read(through: sequence, in: store) { catchUp = nil }
        }
    }

    private func openFind() {
        prepareFind()
        swapFind(presented: true)
    }

    /// A tap on empty space lowers the keyboard, while rows, links and controls take their own taps.
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Find and the composer trade places in one transaction, so no frame shows both bars or neither.
    /// The leaving field keeps focus until its transition settles, so closing lowers the keyboard
    /// first, together with the swap.
    private func swapFind(presented: Bool) {
        guard find.isPresented != presented else {
            if presented { find.present() }
            return
        }
        if !presented {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(TranscriptFindSwap.animation(reduceMotion: reduceMotion)) {
            if presented { find.present() } else { find.close() }
            interaction.isFinding = presented
        }
    }

    private func prepareFind() {
        find.prepare(messages: store.messages,
                     agents: store.roster, hasOlder: store.hasOlderMessages)
    }

    /// Only Next and Previous reveal. Typing, progress and closing leave the reader where they are.
    private func navigateFind(_ direction: Int) {
        find.move(direction)
        if let request = find.revealRequest { interaction.reveal(sequence: request.sequence) }
        if !find.matches.isEmpty { AccessibilityNotification.Announcement(find.navigationAnnouncement).post() }
    }

    private func jumpToLatest() {
        swapFind(presented: false)
        list.scrollToEnd()
    }

    private func land(_ items: [TranscriptItem]) {
        // Lands once connected, like the Mac. A reopened store's cached messages predate its new
        // unread boundary, which the next snapshot or resume captures.
        guard !list.hasLanded, store.isLoaded, store.phase.isConnected else { return }
        visit.capture(store.unreadAfter)
        let opening = TranscriptLanding.opening(unreadAfter: visit.unreadAfter(in: store), rows: rows)
        let divider = opening.flatMap { opening in items.first { $0.id == opening.rowID } }
        // The summary sits in New's divider row.
        if divider != nil, catchUp == nil, let state = store.state {
            catchUp = TranscriptCatchUpSession.make(
                server: store.api.baseURL, state: state, openRequests: store.requests,
                unreadAfter: visit.unreadAfter(in: store), filter: interaction.messageView,
                boundaryIsLoaded: true, isOn: IntelligenceSettings.isOn(IntelligenceSettings.summarizesNewMessages),
                using: intelligence)
        }
        guard interaction.revealRequest == nil else {
            landsOnReveal = true
            return
        }
        // New's divider is its own row, and a catch-up card in it holds its top while its summary grows.
        list.open(at: divider.map { "divider-\($0.id)" }, pinned: card(for: divider) != nil)
    }

    private func card(for divider: TranscriptItem?) -> TranscriptCatchUpSession? {
        divider != nil && interaction.messageView == .all ? catchUp : nil
    }

    private var read: TranscriptRead {
        .init(latestSequence: store.state?.channel.latestSequence,
              isLooking: scenePhase == .active && model.visibleChannel == store.target,
              isConnected: store.phase.isConnected)
    }

    /// The page scrolling back loads next, named by the oldest loaded message, while the reader is near
    /// the top and no page loads or failed. It reads everything the load waits on, so the load runs
    /// again whenever any of it changes, in whatever order the store and the list report.
    private var olderPage: Int? {
        guard list.wantsEarlierRows, !store.isLoadingOlder, store.hasOlderMessages, store.historyError == nil
        else { return nil }
        return store.messages.first?.sequence
    }

    /// Loads pages until one shows a row, since a Message View can filter out a whole page. Retry
    /// asks again after an error, and otherwise it loads only the page the reader wants.
    private func loadOlder(retrying: Bool = false) async {
        guard retrying ? !store.isLoadingOlder && store.hasOlderMessages : olderPage != nil else { return }
        let first = items.first?.id
        await store.loadOlder(until: { items.first?.id != first })
    }

    private func reveal(sequence: Int, token: UUID) async {
        // A reveal that couldn't open the conversation falls back to the usual landing.
        func landUnlessRevealed() {
            guard !list.hasLanded else { return }
            landsOnReveal = false
            land(items)
        }
        defer {
            interaction.consumeRevealRequest(token)
            landUnlessRevealed()
        }
        await revealer.run(sequence, token: token, store: store, interaction: interaction,
                           isCurrent: { interaction.revealRequestToken == token },
                           shows: { message in items.contains { $0.messages.contains { $0.id == message.id } } },
                           place: { message in
            guard let item = items.first(where: { $0.messages.contains { $0.id == message.id } }) else { return }
            // A match below a collapsed message's fold would otherwise stay hidden.
            if find.isPresented { expanded.insert(item.id) }
            list.scrollTo(item.id, padding: TranscriptReveal.margin)
            // A reveal that opened the conversation shows its rows once they're in place.
            landsOnReveal = false
        })
    }
}

/// One row of the list, as the values it draws, so the list redraws a row only when they change.
/// Its actions stay out of the comparison, since they only call back into the channel.
private struct TranscriptListRowView: View, @MainActor Equatable {
    enum Content {
        case olderHistory(TranscriptPagingAccessory)
        case divider(TranscriptDividerRow)
        case item(TranscriptItemView)
        case sending(TranscriptSending)
        case empty
    }

    /// Each kind draws its own views, so a cell reused for a row of its kind updates them in place.
    enum Kind: CaseIterable {
        case olderHistory, divider, catchUp, user, agent, system, empty
    }

    var kind: Kind {
        switch content {
        case .olderHistory: .olderHistory
        case .divider(let divider): divider.catchUp == nil ? .divider : .catchUp
        case .item(let item):
            switch item.item.content {
            case .user: .user
            case .agent: .agent
            case .system: .system
            }
        // A sent message keeps its cell when its echo lands.
        case .sending: .user
        case .empty: .empty
        }
    }

    let row: TranscriptListRow
    let content: Content
    let edge: CGFloat
    let dismissKeyboard: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.row.gapBelow == rhs.row.gapBelow, lhs.edge == rhs.edge else { return false }
        return switch (lhs.content, rhs.content) {
        case let (.olderHistory(lhs), .olderHistory(rhs)): lhs == rhs
        case let (.divider(lhs), .divider(rhs)): lhs == rhs
        case let (.item(lhs), .item(rhs)): lhs == rhs
        case let (.sending(lhs), .sending(rhs)): lhs == rhs
        case (.empty, .empty): true
        default: false
        }
    }

    var body: some View {
        Group {
            switch content {
            case .olderHistory(let accessory):
                accessory
            case .divider(let divider):
                divider.padding(.horizontal, edge)
            case .item(let item):
                item.padding(.horizontal, edge)
            case .sending(let sending):
                // Its own send's slow timer, rather than the last send its cell showed.
                sending.padding(.horizontal, edge).id(sending.message.id)
            case .empty:
                Color.clear.frame(height: 0)
            }
        }
        .padding(.bottom, row.gapBelow)
        .background { Color.clear.contentShape(.rect).onTapGesture(perform: dismissKeyboard) }
    }
}

/// The top accessory that shows paging progress or a retry.
private struct TranscriptPagingAccessory: View, @MainActor Equatable {
    let isLoading: Bool
    let error: String?
    let load: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.isLoading == rhs.isLoading && lhs.error == rhs.error }

    var body: some View {
        Group {
            if let error {
                VStack(spacing: 4) {
                    Text("Couldn't load older messages").font(.footnote.weight(.semibold))
                    Text(error).font(.caption).foregroundStyle(ChannelInk.secondary).multilineTextAlignment(.center)
                    Button("Retry", action: load).font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }
                .padding(.top, 8)
            } else if isLoading {
                DelayedProgressView()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}

/// A message on its way, drawn exactly as it will be once sent, so confirming it changes nothing on
/// screen. A failed one adds only its red wash and Retry, with Delete in the bubble's menu.
private struct TranscriptSending: View, @MainActor Equatable {
    let message: ChannelOutbox.Message
    let outbox: ChannelOutbox?
    let isConnected: Bool
    let channel: TranscriptRowChannel

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.isConnected == rhs.isConnected && lhs.channel == rhs.channel
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TranscriptDeliveryLabel(state: message.state) { label in
                TranscriptUserMessage(message: message.message, channel: channel, deliveryLabel: label,
                                      identifier: "send-\(message.id)",
                                      deleteNotSent: delete)
            }
            if message.state == .notSent {
                Button("Retry") { outbox?.sendAgain(message.id) }
                .disabled(!isConnected)
                .buttonStyle(.bordered)
                .tint(.primary)
                .controlSize(.small)
                .font(.footnote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// Delete, offered only once the send has failed.
    private var delete: (() -> Void)? {
        guard message.state == .notSent else { return nil }
        let outbox = outbox, id = message.id
        return { outbox?.withdraw(id) }
    }
}

private extension TranscriptItem {
    /// The status reactions on this item's own messages, so a reaction elsewhere leaves its row as it was.
    func statusReactions(_ all: [Int: [ChannelReaction]]) -> [Int: [ChannelReaction]] {
        guard !all.isEmpty else { return [:] }
        return messages.reduce(into: [:]) { own, message in own[message.sequence] = all[message.sequence] }
    }
}

/// The transcript's inset from the column's edges.
func transcriptEdgeInset(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat { sizeClass == .regular ? 20 : 16 }

/// The working summary and one trailing button, floating in glass just above the composer. The
/// trailing button is Jump to Latest once the reader has scrolled up, and Bookmarks otherwise.
private struct TranscriptFloatingAccessories: View {
    let store: ChannelStore
    let showsJumpToLatest: Bool
    @Binding var showsWorkingNow: Bool
    @Binding var showsBookmarks: Bool
    let jumpToLatest: () -> Void
    @Environment(ChannelInteraction.self) private var interaction
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var rises: AnyTransition { reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 4)) }

    private var working: [ChannelAgent] { store.team.working }

    var body: some View {
        let working = working
        // One row, with the working summary down to its avatars when Jump to Latest needs the room. Stacked only
        // when even its avatars don't fit, at the largest text sizes.
        ViewThatFits(in: .horizontal) {
            ForEach(WorkingForm.allCases, id: \.self) { form in
                HStack(spacing: 8) {
                    status(working, form: form).fixedSize()
                    Spacer(minLength: 0)
                    trailingButton.fixedSize()
                }
            }
            VStack(alignment: .trailing, spacing: 8) {
                trailingButton
                status(working, form: .sentence).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // On the composer's edges, like the @ list and Find, rather than the messages'.
        .padding(.horizontal, ComposerSurface.edgeInset(sizeClass))
        .padding(.bottom, 8)
        .animation(.easeOut(duration: 0.2), value: working.map(\.id))
        .animation(.easeOut(duration: 0.2), value: trailing)
        // The popover's anchor leaves with the last working agent, so it can't stay presented.
        .onChange(of: working.isEmpty) { _, isEmpty in if isEmpty { showsWorkingNow = false } }
    }

    private enum WorkingForm: CaseIterable { case sentence, avatars }

    @ViewBuilder private func status(_ working: [ChannelAgent], form: WorkingForm) -> some View {
        if !working.isEmpty {
            Button { showsWorkingNow.toggle() } label: {
                HStack(spacing: 8) {
                    AgentAvatarStack(agents: working, size: 20, showsOverflow: false).accessibilityHidden(true)
                    switch form {
                    case .sentence: Text(summary(working)).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    case .avatars: EmptyView()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .contentShape(.rect(cornerRadius: 22))
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
            .accessibilityLabel(summary(working))
            .accessibilityHint("Shows current work details")
            .popover(isPresented: $showsWorkingNow) {
                TranscriptWorkingNow(store: store)
                    .presentationDetents([.medium, .large])
            }
            .transition(rises)
        }
    }

    private enum Trailing { case jumpToLatest, bookmarks }

    /// Bookmarks stays while its list is open, even after the last bookmark goes or the reader scrolls
    /// up, so the list keeps its anchor.
    private var trailing: Trailing? {
        if showsBookmarks { return .bookmarks }
        if showsJumpToLatest { return .jumpToLatest }
        if !store.bookmarkList.isEmpty { return .bookmarks }
        return nil
    }

    @ViewBuilder private var trailingButton: some View {
        switch trailing {
        case .jumpToLatest: jump
        case .bookmarks: bookmarks
        case nil: EmptyView()
        }
    }

    private var bookmarks: some View {
        Button { showsBookmarks.toggle() } label: {
            Image(systemName: "bookmark.fill")
                .font(.body)
                .foregroundStyle(TranscriptBookmark.ink)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Bookmarks")
        .accessibilityValue("\(store.bookmarkList.count)")
        .accessibilityShowsLargeContentViewer {
            Label("Bookmarks", systemImage: "bookmark.fill")
        }
        .popover(isPresented: $showsBookmarks) {
            TranscriptBookmarks(store: store) { sequence in
                showsBookmarks = false
                _ = interaction.reveal(sequence: sequence)
            }
            .presentationDetents([.medium, .large])
        }
        .transition(rises)
    }

    private var jump: some View {
        Button(action: jumpToLatest) {
            Label("Jump to Latest", systemImage: "arrow.down")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .transition(rises)
    }

    private func summary(_ agents: [ChannelAgent]) -> String {
        switch agents.count {
        case 1: "\(agents[0].name) is working"
        case 2: "\(agents[0].name) and \(agents[1].name) are working"
        default: "\(agents[0].name) and \(agents.count - 1) others are working"
        }
    }
}

/// The agents working now and what each is doing, then those waiting under a rule. Rows are
/// information only.
private struct TranscriptWorkingNow: View {
    let store: ChannelStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                let team = store.team
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(team.working, content: row)
                    if !team.waiting.isEmpty {
                        Divider()
                        ForEach(team.waiting, content: row)
                    }
                }
                .padding(16)
            }
            .navigationTitle("Working Now")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                        .accessibilityLabel("Close Working Now")
                }
            }
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 240, idealHeight: 360)
    }

    private func row(_ agent: ChannelAgent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            AgentAvatarView(agent: agent, size: 24)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name).font(.body)
                Text(TranscriptWorkingNowAgents.status(store.presence[agent.id]))
                    .font(.subheadline)
                    .foregroundStyle(ChannelInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// What the conversation shows in place of its messages while it loads, can't connect or is empty.
/// It never covers loaded history.
private struct TranscriptPlaceholder: View {
    let store: ChannelStore
    let isEmpty: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        if !store.isLoaded {
            if let failure = store.phase.message {
                ContentUnavailableView {
                    Label("Can't Connect to Toy Box", systemImage: "wifi.exclamationmark")
                } description: {
                    Text([store.api.baseURL.host(), failure].compactMap(\.self).joined(separator: "\n"))
                } actions: {
                    Button("Retry") { store.reconnect() }
                    Button("Settings") { model.cover = .settings }
                }
            } else {
                VStack(spacing: 12) {
                    DelayedProgressView()
                    Text("Connecting").font(.footnote).foregroundStyle(ChannelInk.secondary)
                }
            }
        } else if isEmpty && !store.hasOlderMessages {
            TranscriptEmptyChannel()
        }
    }
}

private extension ChannelStore {
    /// Who's working and waiting. Presence outlives a dropped stream, so it reads as nobody while unavailable.
    var team: TranscriptWorkingNowAgents {
        .init(roster: roster, presence: phase.isUnavailable ? [:] : presence)
    }
}
