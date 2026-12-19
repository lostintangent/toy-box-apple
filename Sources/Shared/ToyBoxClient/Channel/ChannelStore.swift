import ToyBoxKit
import Foundation
import Observation

/// A channel's connection, kept apart from its activity. Views change only on `isUnavailable`, so a
/// quick reconnect shows nothing, and actions wait for `isConnected`.
public enum ChannelConnectionPhase: Equatable, Sendable {
    /// Not connected yet and not failed: a first connect, a snapshot still arriving, a quiet retry
    /// within the grace, or a channel nobody holds.
    case connecting
    case connected
    /// The channel tried for a grace in which nothing arrived, without connecting. Retrying
    /// continues, and the phase stays until the stream connects.
    case failed(String)
    case deleted

    public var isConnected: Bool { self == .connected }
    /// Whether the channel failed or was deleted, the only phases that change what's on screen.
    public var isUnavailable: Bool {
        switch self {
        case .failed, .deleted: true
        case .connecting, .connected: false
        }
    }
    public var message: String? {
        guard case .failed(let message) = self else { return nil }
        return message
    }
}

/// One per channel, from its catalog store, shared by every window that shows the channel.
@MainActor @Observable
public final class ChannelStore {
    public let id: String
    public let api: ChannelAPI
    /// This channel on its server.
    public var target: ChannelTarget? { ChannelTarget(serverURL: api.baseURL.absoluteString, channelID: id) }
    /// The whole channel. Reading it re-evaluates a view on every event, so views read the narrow
    /// slices below instead, and keep `state` for one-off reads in actions and tasks.
    public private(set) var state: ChannelState? {
        didSet { if let state { syncSlices(state) } }
    }

    // Narrow projections of `state`, so an event invalidates only the views that read what it
    // changed. A new message moves `messages` and nothing else.
    /// Its name, purpose and model come from the channel's row in the catalog's list once
    /// there is one, edits on their way included, so the open channel and its row always agree.
    public private(set) var details: ChannelDetails?
    /// The channel's row in its catalog's list, which the catalog keeps current.
    @ObservationIgnored var row: Channel? {
        didSet {
            guard row != oldValue else { return }
            if let state { syncDetails(state) }
            syncRequests()
        }
    }
    /// The lead, then members, as identities. `status` is always nil here, so a status event doesn't
    /// invalidate views that only draw names and avatars. What statuses show is in `presence` and
    /// `statusReactions`.
    public private(set) var roster: [ChannelAgent] = []
    /// How each agent appears by agent ID, from its status and whether the catalog lists it as
    /// working. The channel's stream doesn't carry presence.
    public private(set) var presence: [String: ChannelAgent.Status] = [:]
    /// The looking and working reactions working agents put on messages, by sequence. None while
    /// the channel is unavailable, so a stale status never shows.
    public var statusReactions: [Int: [ChannelReaction]] { phase.isUnavailable ? [:] : reportedStatusReactions }
    private var reportedStatusReactions: [Int: [ChannelReaction]] = [:]
    /// The IDs of the agents running now, which the catalog store keeps current. It's empty while
    /// the catalog is unavailable, so nobody shows as working on a stale list.
    @ObservationIgnored var working: Set<String> = [] {
        didSet { if working != oldValue, let state { syncPresence(state) } }
    }
    public private(set) var messages: [ChannelMessage] = []
    /// The open requests as the server has them, oldest first: the channel list's, including ones
    /// outside the loaded messages, and any newer one this channel's stream already has. The user's
    /// next message answers them all.
    private var openRequests: [ChannelMessage] = []
    /// The newest request the user's latest message in the stream answers, or 0.
    private var answeredInStream = 0
    /// The open requests the user hasn't answered. A reply on its way answers them until it ends up
    /// Not sent, as the channel list's do. The newest is `requests.last`.
    public var requests: [ChannelMessage] { openRequests.filter { !answers($0.sequence) } }
    /// The newest request a reply on its way answers, Sending or confirmed before the stream has it, or 0.
    public var repliedThrough: Int { outbox?.answeredThrough(in: id, on: api.baseURL) ?? 0 }

    /// Whether the user answered the request at `sequence`, with a message the stream has or a reply on
    /// its way, as the transcript's rows read it.
    public func answers(_ sequence: Int) -> Bool { sequence <= max(answeredInStream, repliedThrough) }
    /// The newest request the server has open, including one the user answered that its snapshot
    /// hasn't caught up with. A reply's own request and Quick Send's check that its request still waits
    /// read this.
    public private(set) var openRequestSequence: Int?
    /// The newest open request the user hasn't answered.
    public var requestSequence: Int? { openRequestSequence.flatMap { answers($0) ? nil : $0 } }
    /// What its empty composer says.
    public var prompt: ComposerPrompt { ComposerPrompt(asking: requestSequence != nil, lead: roster.first?.name) }
    public private(set) var tasks: [ChannelTask] = []
    public private(set) var artifacts: [ChannelArtifact] = []
    /// Who shared each artifact and when, by file ID, from the loaded messages.
    public private(set) var artifactShares: [String: ChannelArtifact.Share] = [:]
    public private(set) var routines: [ChannelRoutine] = []
    /// The sequences of the messages the user bookmarked, oldest first, including any change still on
    /// its way to the server.
    public private(set) var bookmarks: [Int] = []
    /// The bookmarks list, newest first, each with its message once that page of history loads.
    /// Opening the list pages back with `loadOlder(until:)` through its last entry, the oldest.
    public private(set) var bookmarkList: [ChannelBookmark] = []

    /// Whether a tapped choice sends at once, counting every request the server still has open, as the
    /// inbox's choices do. See `SuggestedReplies.choiceSends(openRequests:)`.
    public var choiceSends: Bool { SuggestedReplies.choiceSends(openRequests: openRequests.count) }

    /// Whether a snapshot has arrived, without observing anything that changes after it.
    public var isLoaded: Bool { details != nil }

    public private(set) var phase: ChannelConnectionPhase = .connecting
    public private(set) var unreadAfter: Int?
    public private(set) var isLoadingOlder = false
    public private(set) var hasOlderMessages = true
    public private(set) var historyError: String?
    /// The app's outbox, which delivers every message sent through it. Set by the catalog store.
    @ObservationIgnored public internal(set) weak var outbox: ChannelOutbox?
    /// The messages the outbox still holds for this channel, Sending or Not sent, which the
    /// transcript shows below the server's.
    public var sending: [ChannelOutbox.Message] { outbox?.messages(in: id, on: api.baseURL) ?? [] }

    @ObservationIgnored private var observation: Task<Void, Never>?
    /// From `connect()` until `disconnect()`. Internal and unobserved, so tests check a disconnect
    /// here, since the phase it leaves is `.connecting` either way.
    var isTrying: Bool { observation != nil }
    /// The observation loop is waiting out a backoff with no request under way, so a prompt retry
    /// can start over without cancelling anything.
    @ObservationIgnored private var isBackingOff = false
    @ObservationIgnored private var generation = UUID()
    /// Ends a quiet `.connecting` period once it outlasts the reconnect policy's grace.
    @ObservationIgnored private var grace: Task<Void, Never>?
    /// The latest failure while connecting, which `phase` reports if the grace runs out.
    @ObservationIgnored private var lastFailure: String?
    /// The stream received bytes during the current grace, so the grace waits another round instead
    /// of failing. Internal and observed, so tests can wait for an arrival.
    private(set) var isArriving = false
    /// What a stream opened after the published revision has replayed so far, held until `resumed`
    /// so a channel that moved far ahead catches up in one change instead of replaying on screen.
    /// Nil unless a resume is under way. Internal and observed, so tests can wait for held events.
    private(set) var heldReplay: [ChannelSubscriptionEvent]?
    @ObservationIgnored private var arrivals: StreamArrivals?
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private var capturedUnread = false
    @ObservationIgnored private var historyGeneration = UUID()
    @ObservationIgnored private var olderPage: Task<Void, Never>?
    @ObservationIgnored private var readWrite: Task<Void, Never>?
    @ObservationIgnored private var pendingRead = 0
    @ObservationIgnored private var acknowledgedRead = 0
    /// Bookmark changes the server hasn't answered yet, by sequence, each with its write's ID.
    /// `bookmarks` shows them over `state`, so an older list from the stream can't hide one.
    @ObservationIgnored private var bookmarkChanges: [Int: (bookmarked: Bool, write: UUID)] = [:]
    @ObservationIgnored private let reconnectPolicy: ReconnectPolicy

    /// `sleep` waits out each grace. Tests pass one they end instead of waiting.
    public init(id: String, api: ChannelAPI, reconnectPolicy: ReconnectPolicy = .init(),
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.id = id
        self.api = api
        self.reconnectPolicy = reconnectPolicy
        self.sleep = sleep
    }

    deinit {
        observation?.cancel()
        grace?.cancel()
    }

    /// Starts the stream, then keeps retrying until `disconnect()`.
    /// Events are read off the main actor and each one is queued for it as soon as it decodes.
    /// Iterating the stream from the main actor would hop off and back even for a buffered event,
    /// which at launch held the first snapshot until after the window's first render.
    public func connect() {
        guard observation == nil, phase != .deleted else { return }
        generation = UUID()
        let token = generation
        arrivals = StreamArrivals { [weak self] in
            Task { @MainActor [weak self] in self?.streamArrived(token: token) }
        }
        // Retry keeps a failure on screen until the stream connects.
        if phase.message == nil { startGrace(token: token) }
        var first: AsyncThrowingStream<ChannelSubscriptionEvent, any Error>? = openStream()
        observation = Task.detached(priority: Task.currentPriority) { [weak self] in
            // Reading a stream opens its request, so only this loop ever connects, and each stream
            // lives only inside `do`, so leaving it for any reason closes the request.
            var next = first.take()
            var attempt = 0
            while true {
                do {
                    guard let events = next.take() else { return }
                    for try await event in events {
                        guard try await self?.receive(event, token: token) == true else { return }
                        if event.isCaughtUp { attempt = 0 }
                    }
                    throw ChannelAPIError.streamEnded
                } catch {
                    guard let delay = await self?.retry(after: error, attempt: attempt, token: token)
                    else { return }
                    attempt += 1
                    do { try await Task.sleep(for: .seconds(delay)) }
                    catch { return }
                    next = await self?.reopen(token: token)
                }
            }
        }
    }

    /// Applies an observed event. Returns whether observation continues.
    private func receive(_ event: ChannelSubscriptionEvent, token: UUID) throws -> Bool {
        guard !Task.isCancelled, generation == token else { return false }
        return try !apply(event)
    }

    /// Records a failed attempt and returns the backoff before the next one. A connected channel
    /// goes back to `.connecting` and a failed one reports the latest failure.
    private func retry(after error: any Error, attempt: Int, token: UUID) -> TimeInterval? {
        guard !Task.isCancelled, generation == token else { return nil }
        switch phase {
        case .connected: startGrace(token: token)
        case .failed: phase = .failed(error.localizedDescription)
        case .connecting, .deleted: break
        }
        lastFailure = error.localizedDescription
        isBackingOff = true
        // The next attempt replays everything after the published revision again.
        heldReplay = nil
        return reconnectPolicy.delay(attempt: attempt)
    }

    private func reopen(token: UUID) -> AsyncThrowingStream<ChannelSubscriptionEvent, any Error>? {
        guard !Task.isCancelled, generation == token else { return nil }
        isBackingOff = false
        return openStream()
    }

    /// Asks for everything after the published revision, or a snapshot when nothing is published.
    private func openStream() -> AsyncThrowingStream<ChannelSubscriptionEvent, any Error> {
        heldReplay = state == nil ? nil : []
        return api.subscribe(channelId: id, after: state?.revision, arrivals: arrivals)
    }

    private func streamArrived(token: UUID) {
        guard generation == token, phase == .connecting else { return }
        isArriving = true
    }

    /// Says `.connecting` until the stream connects, or until a grace passes in which the loop
    /// tried without connecting and nothing arrived, which reports the latest failure as `.failed`.
    /// Only time spent trying counts, and a grace with bytes in it waits another round, so a large
    /// snapshot on a slow link stays `.connecting` while it arrives.
    private func startGrace(token: UUID) {
        stopGrace()
        phase = .connecting
        let seconds = reconnectPolicy.grace
        let sleep = self.sleep
        grace = Task { [weak self] in
            while true {
                try? await sleep(seconds)
                guard !Task.isCancelled, let self, generation == token, phase == .connecting else { return }
                guard isArriving else {
                    phase = .failed(lastFailure ?? Self.unansweredConnect)
                    return
                }
                isArriving = false
                arrivals?.rearm()
            }
        }
    }

    private func stopGrace() {
        grace?.cancel()
        grace = nil
        lastFailure = nil
        isArriving = false
        arrivals?.rearm()
    }

    static let unansweredConnect = "The server hasn't responded yet. Still trying."

    /// Stops trying. Nothing waits on the phase this leaves, `.connecting` unless deleted.
    public func disconnect() {
        stopTrying()
        if phase != .deleted { phase = .connecting }
    }

    /// Disconnects and returns once the observation loop has ended. Only that loop opens stream
    /// requests, so afterward the store opens none on its own. Tests close a store this way before
    /// invalidating its session, since creating a request on an invalidated session crashes.
    func close() async {
        let loop = observation
        disconnect()
        await loop?.value
    }

    /// Tries again at once. A failed channel stays `.failed` until the stream connects.
    public func reconnect() {
        stopTrying()
        connect()
    }

    /// Ends a backoff early, as when the server or the app comes back. An attempt already under way
    /// keeps going, so a snapshot still arriving never starts over.
    func retryPromptly() {
        guard isBackingOff else { return }
        reconnect()
    }

    /// Starts a fresh attempt for a channel that's trying without being connected, because the
    /// network came back or moved, and an attempt under way may be stuck on the old path.
    func retryOnNewPath() {
        guard isTrying, phase != .connected, phase != .deleted else { return }
        reconnect()
    }

    private func stopTrying() {
        generation = UUID()
        isBackingOff = false
        observation?.cancel()
        observation = nil
        heldReplay = nil
        stopGrace()
    }

    /// Places the New divider for someone opening the channel. A store that disconnected kept its
    /// last state, so the divider matches those cached rows until the reconnect's snapshot or replay
    /// completes and places it for good.
    public func captureUnreadBoundary() {
        unreadAfter = state.flatMap { $0.channel.unreadAfter }
        capturedUnread = state != nil && phase.isConnected
    }

    /// Looking back after looking away moves New to the first message that arrived meanwhile, as the
    /// web does, and returns whether it moved. If none arrived, New stays, because a window loses key
    /// far more often than a browser tab hides. Each window tracks its own look-away, since windows
    /// share this store, and calls this at its next read, once a phone back from the background has
    /// reconnected and brought what arrived.
    public func lookBack() -> Bool {
        guard phase.isConnected, let channel = state?.channel else { return false }
        let read = max(channel.seenThrough, acknowledgedRead, pendingRead)
        guard channel.latestSequence > read, unreadAfter != read else { return false }
        unreadAfter = read
        return true
    }

    /// Returns once the page before the oldest loaded message lands or fails. The store owns the page,
    /// so cancelling a caller doesn't interrupt it, and a caller that arrives while it loads joins it.
    public func loadOlder() async {
        if olderPage == nil {
            guard hasOlderMessages, let first = state?.messages.first else { return }
            if first.sequence <= 1 { hasOlderMessages = false; return }
            isLoadingOlder = true
            historyError = nil
            let generation = historyGeneration
            olderPage = Task { await loadPage(before: first.sequence, generation: generation) }
        }
        await olderPage?.value
    }

    /// Whether history is loaded back through `sequence`, where Reveal and the bookmarks list stop paging.
    public func hasLoaded(through sequence: Int) -> Bool { (messages.first?.sequence ?? 0) <= sequence }

    /// The one paging loop behind Load Older, scrolling up and Reveal. Pages back until `isDone` holds,
    /// history ends, a page fails or adds nothing, or a snapshot replaces the history it started paging,
    /// so no caller can spin. Paging stops at a page that brings a row the view shows, so a filtered view
    /// carries on through pages it shows nothing from, and Reveal stops once its message loads. Returns
    /// the failure of the page that stopped it.
    @discardableResult
    public func loadOlder(until isDone: () -> Bool) async -> String? {
        let generation = historyGeneration
        while !isDone(), hasOlderMessages, !Task.isCancelled, let first = state?.messages.first?.sequence {
            await loadOlder()
            guard historyGeneration == generation else { return nil }
            if let historyError { return historyError }
            if state?.messages.first?.sequence == first { return nil }
        }
        return nil
    }

    private func loadPage(before sequence: Int, generation historyToken: UUID) async {
        defer {
            isLoadingOlder = false
            olderPage = nil
        }
        do {
            let page = try await api.history(channelId: id, before: sequence)
            guard historyGeneration == historyToken, phase != .deleted else { return }
            if var current = self.state {
                current.messages = current.messages.merging(page.messages)
                self.state = current
            }
            hasOlderMessages = !page.messages.isEmpty && page.messages.first?.sequence != 1
        } catch {
            if historyGeneration == historyToken { historyError = error.localizedDescription }
        }
    }

    /// Returns once the read through `sequence`, and any later read raised meanwhile, is written or a
    /// write fails. The store owns the write, so cancelling a caller doesn't interrupt it, and a later
    /// caller, like an arrival's read, joins it rather than waiting for the next change. A failed write
    /// shows nothing and stays pending, so the next call sends it again.
    public func markRead(through sequence: Int) async {
        guard phase.isConnected, let channel = state?.channel else { return }
        pendingRead = max(pendingRead, min(sequence, channel.latestSequence))
        if readWrite == nil {
            guard pendingRead > max(channel.seenThrough, acknowledgedRead) else { return }
            readWrite = Task { await writeReads() }
        }
        await readWrite?.value
    }

    private func writeReads() async {
        defer { readWrite = nil }
        while let current = state?.channel, pendingRead > max(current.seenThrough, acknowledgedRead), phase.isConnected {
            let target = pendingRead
            guard let seen = try? await api.markRead(channelId: id, sequence: target) else { break }
            acknowledgedRead = max(acknowledgedRead, seen)
            if seen < target { break }
        }
    }

    /// Shows the change at once, until its one write answers. Then it's written into `state`, so its
    /// echo changes nothing, or after a failure the server's bookmarks show again, and changing it
    /// again is the retry. A later change to the message shows until its own answer.
    public func setBookmarked(_ bookmarked: Bool, sequence: Int) async {
        let write = UUID()
        bookmarkChanges[sequence] = (bookmarked, write)
        syncBookmarks()
        let landed = (try? await api.bookmark(channelId: id, sequence: sequence, bookmarked: bookmarked)) != nil
        guard bookmarkChanges[sequence]?.write == write else { return }
        bookmarkChanges[sequence] = nil
        // Writing `state` shows the bookmarks again through its slices.
        if landed, state != nil { state?.setBookmarked(bookmarked, sequence: sequence) } else { syncBookmarks() }
    }

    private func syncBookmarks() {
        var shown = state
        for (sequence, change) in bookmarkChanges { shown?.setBookmarked(change.bookmarked, sequence: sequence) }
        bookmarks = shown?.bookmarks ?? []
        bookmarkList = ChannelBookmark.list(bookmarks, in: messages)
    }

    func apply(_ event: ChannelSubscriptionEvent) throws -> Bool {
        switch event {
        case .unknown:
            // Presence comes from the catalog. A server that still streams it changes nothing here.
            return false
        case .deleted:
            heldReplay = nil
            stopGrace()
            phase = .deleted
            observation = nil
            return true
        case .snapshot(let snapshot):
            heldReplay = nil
            state = snapshot
            outbox?.received(snapshot.messages, in: id, api: api)
            historyGeneration = UUID()
            acknowledgedRead = snapshot.channel.seenThrough
            hasOlderMessages = (snapshot.messages.first?.sequence ?? 1) > 1
        case .change where heldReplay != nil:
            heldReplay?.append(event)
            return false
        case .change, .resumed:
            guard let previous = state else { throw ChannelAPIError.invalidEvent("pre-snapshot") }
            // `resumed` publishes the held replay with it, so each slice changes once.
            let events = (heldReplay ?? []) + [event]
            heldReplay = nil
            state = events.reduce(previous) { $0.applying($1) }
            let messages = events.compactMap { event -> ChannelMessage? in
                if case .change(.message(let message), _) = event { message } else { nil }
            }
            outbox?.received(messages, in: id, api: api)
        }
        if event.isCaughtUp {
            if !capturedUnread, let state {
                unreadAfter = state.channel.unreadAfter
                capturedUnread = true
            }
            stopGrace()
            phase = .connected
        }
        return false
    }

    /// Shows a message the outbox sent before its event arrives.
    func mergeSent(_ message: ChannelMessage) {
        guard var current = state, phase != .deleted else { return }
        current.messages.removeAll { $0.id == message.id }
        current.messages = current.messages.merging([message])
        state = current
    }

    private func syncDetails(_ state: ChannelState) {
        var details = ChannelDetails(state.channel)
        if let row {
            details.name = row.name
            details.purpose = row.purpose
            details.model = row.model
        }
        self.details = details
    }

    /// Observation skips assignments of an equal value, so each slice notifies only when it changes.
    private func syncSlices(_ state: ChannelState) {
        syncDetails(state)
        roster = state.agents.map { agent in
            var identity = agent
            identity.status = nil
            return identity
        }
        syncPresence(state)
        if messages != state.messages {
            messages = state.messages
            artifactShares = ChannelArtifact.Share.shares(in: state.messages)
        }
        syncRequests()
        openRequestSequence = state.channel.requestSequence
        tasks = state.channel.tasks
        artifacts = state.artifacts
        routines = state.routines
        syncBookmarks()
    }

    /// A request from before the user's latest loaded message is answered, whichever list still has it.
    private func syncRequests() {
        let answered = messages.last { $0.sender.type == "user" }?.sequence ?? 0
        answeredInStream = answered
        var open = Dictionary((row?.requests ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The stream's copy carries reactions, which the list leaves out.
        for message in messages where message.request == true && !message.isSystem { open[message.id] = message }
        openRequests = open.values.filter { $0.sequence > answered }.sorted { $0.sequence < $1.sequence }
    }

    private func syncPresence(_ state: ChannelState) {
        var presence: [String: ChannelAgent.Status] = [:]
        for agent in state.agents { presence[agent.id] = agent.presence(isRunning: working.contains(agent.id)) }
        self.presence = presence
        reportedStatusReactions = state.agents.statusReactions(presence: presence)
    }
}

private extension ChannelSubscriptionEvent {
    /// Whether the stream has caught up with the server, with a snapshot or the end of a replay.
    var isCaughtUp: Bool {
        switch self {
        case .snapshot, .resumed: true
        case .change, .deleted, .unknown: false
        }
    }
}
