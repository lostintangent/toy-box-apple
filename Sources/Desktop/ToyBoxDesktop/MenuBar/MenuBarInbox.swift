import AppKit
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

struct MenuBarInbox: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @ViewState private var inbox = MenuBarInboxRequests()
    @ViewState private var isPresented = false
    @ViewState private var presentationID = UUID()
    @ViewState private var expandedChannel: ChannelTarget?
    @ViewState private var replySession: AuxiliaryComposerSession?
    @ViewState private var holdsReplyConnection = false
    @ViewState private var replyError: String?
    @ViewState private var bodyHeight: CGFloat = 160
    @ViewState private var maximumHeight: CGFloat = 640
    @ViewState private var window = MenuBarInboxWindowReference()

    var body: some View {
        let status = model.menuBarStatus
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    contents(status)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
                }
                .frame(height: min(bodyHeight, max(maximumHeight - 81, 0)))
                .onChange(of: expandedChannel) { _, target in
                    if let target { proxy.scrollTo("reply-\(target.identifier)", anchor: .bottom) }
                }
            }
            Divider()
            footer
        }
        .frame(width: 380)
        .background {
            MenuBarInboxWindowObserver { attached in
                window.value = attached
                maximumHeight = min(640, (attached.screen?.visibleFrame.height ?? 664) - 24)
            } onVisibility: { visible in
                presentationChanged(visible)
            }
        }
        .onChange(of: status) { _, status in
            guard isPresented else { return }
            inbox.update(status)
            if let session = replySession,
               let request = inbox.requests.first(where: { $0.id == session.store.target }),
               request.state == .answered || request.state == .newerRequest {
                session.invalidateRequest(replacementSequence: status.waiting.first { $0.target == request.id }?.sequence)
            }
        }
        .onChange(of: model.catalogs.map(\.api.baseURL)) { _, _ in
            close()
            collapseReply()
        }
        .onAppear { presentationChanged(true) }
        .onDisappear { presentationChanged(false) }
        .onExitCommand {
            if expandedChannel != nil { collapseReply() }
            else { close() }
        }
        .accessibilityLabel("Toy Box inbox")
    }

    @ViewBuilder
    private func contents(_ status: MenuBarStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.configurationError != nil || model.catalogs.isEmpty {
                empty(title: "Connect to Toy Box", detail: "Set a server in Settings to send a message.")
                Button("Open Settings") { closeThen { openSettingsWindow() } }
            } else {
                if let host = status.unreachableHost {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Offline. Requests may be out of date.")
                            .font(.system(size: 12))
                            .help(failureMessage ?? "Can't connect to \(host)")
                        Button("Retry") { model.refreshCatalog() }
                            .controlSize(.small)
                    }
                }
                if let replyError {
                    Label(replyError, systemImage: "exclamationmark.circle")
                        .font(.system(size: 12))
                }
                if !inbox.requests.isEmpty {
                    waiting
                }
                if !status.working.isEmpty {
                    if !inbox.requests.isEmpty { Divider() }
                    working(status.workingSection)
                }
                if inbox.requests.isEmpty && status.working.isEmpty {
                    if model.catalogs.contains(where: { !$0.isLoaded }) && status.unreachableHost == nil {
                        Text("Connecting…").font(.system(size: 13)).foregroundStyle(.secondary)
                    } else if model.catalogs.allSatisfy(\.channels.isEmpty) && status.unreachableHost == nil {
                        empty(title: "No channels yet", detail: "Open Toy Box to create one.")
                    } else if status.unreachableHost == nil {
                        Text("Your Team").font(.system(size: 15, weight: .semibold))
                        empty(title: "All caught up", detail: "No requests waiting. No agents are working.")
                    }
                }
            }
        }
    }

    /// Why the one server that can't be reached failed. Several name themselves in the status.
    private var failureMessage: String? {
        let messages = model.catalogs.compactMap(\.phase.message)
        return messages.count == 1 ? messages[0] : nil
    }

    /// The channel's server, while it still lists the channel.
    private func catalog(listing target: ChannelTarget) -> ChannelCatalogStore? {
        guard let catalog = model.catalogs.first(at: target.serverURL),
              catalog.channels.contains(where: { $0.id == target.channelID }) else { return nil }
        return catalog
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("Needs Your Reply").font(.system(size: 15, weight: .semibold))
                Text("\(model.menuBarStatus.waiting.count)")
                    .font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
            }
            ForEach(Array(inbox.requests.enumerated()), id: \.element.id) { index, request in
                if index > 0 { Divider() }
                requestRow(request)
            }
        }
    }

    private func requestRow(_ row: MenuBarInboxRequests.Request) -> some View {
        let request = row.request, name = request.channel.name
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                icon(request.channel, on: request.target)
                Button(name) { open(request) }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .help("Open \(name)")
                Spacer(minLength: 0)
                Button { open(request) } label: {
                    Image(systemName: "arrow.up.forward.app").frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Open \(name)")
                .help("Open \(name)")
            }
            VStack(alignment: .leading, spacing: 8) {
                if let quote = request.request?.quote {
                    MenuBarInboxRequestText(quote: quote, presentationID: presentationID)
                } else {
                    Text("Request preview unavailable")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                if let notice = row.state.notice {
                    Label(notice, systemImage: row.state.symbol)
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    if row.state != .replied {
                        Button("Open Channel") { open(request) }.controlSize(.small)
                    }
                }
                if expandedChannel == request.target {
                    if let replySession {
                        AuxiliaryComposer(
                            session: replySession, style: .reply, isPresented: isPresented,
                            presentationID: presentationID,
                            onConfirmed: { confirmation in confirmedReply(confirmation, to: request.target) },
                            onOpenChannel: { open(request) },
                            onDismiss: collapseReply
                        )
                        .id("reply-\(request.target.identifier)")
                    }
                } else if row.canReply {
                    if let choices = row.choices(
                        isConnected: model.catalogs.first(at: request.target.serverURL).map { $0.phase.failure == nil } ?? false
                    ) {
                        self.choices(request, choices)
                    }
                    Button {
                        expandReply(to: request)
                    } label: {
                        Label("Reply", systemImage: "arrowshape.turn.up.left")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .frame(minHeight: 28)
                    .accessibilityLabel("Reply in \(name)")
                }
            }
            // The request lines up with the channel name, past the icon and its gap.
            .padding(.leading, 32)
        }
    }

    private func icon(_ channel: Channel, on target: ChannelTarget) -> some View {
        ChannelMark(channel.avatar, api: model.catalogs.first(at: target.serverURL)?.api, size: 24)
    }

    /// A request's suggested replies as small bordered choices above Reply. With several requests
    /// open, a choice adds to the reply instead of sending, so it waits for no connection.
    private func choices(_ request: ChannelWaitingRequest, _ choices: TranscriptRequestChoices) -> some View {
        ChoiceFlowLayout(spacing: 6) {
            ForEach(Array(choices.labels.enumerated()), id: \.offset) { _, choice in
                Button { choose(choice, for: request) } label: {
                    Text(choice).lineLimit(nil).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(request.choiceSends ? "Send \(choice)" : "Add “\(choice)” to Your Reply")
                .accessibilityLabel(request.choiceSends ? "Send \(choice) in \(request.channel.name)"
                    : "Add \(choice) to your reply in \(request.channel.name)")
            }
        }
        .disabled(request.choiceSends && !choices.canSend)
    }

    private func working(_ section: MenuBarStatus.Section) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(section.items) { input in
                Button {
                    closeThen { model.activate(input.target) }
                } label: {
                    HStack(spacing: 8) {
                        icon(input.channel, on: input.target)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(input.channel.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text(input.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        AgentAvatarStack(agents: input.working, size: 20, showsOverflow: false)
                    }
                    .frame(height: 40)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if section.overflow > 0 {
                Button("Open \(section.overflow) more working channels…") {
                    closeThen { model.activate(nil) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(minHeight: 28)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Button {
                closeThen { model.quickSend.present() }
            } label: {
                HStack {
                    Label("Quick Send…", systemImage: "square.and.pencil")
                    Spacer()
                    if let shortcut = model.quickSend.shortcut {
                        Text(shortcut.displayName).foregroundStyle(.secondary)
                    }
                }
                .frame(height: 32)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            HStack {
                Button("Open Toy Box") { closeThen { model.activate(nil) } }
                    .buttonStyle(.plain)
                    .frame(height: 32)
                Spacer()
                Button {
                    closeThen { openSettingsWindow() }
                } label: {
                    Image(systemName: "gearshape").frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Settings")
                .accessibilityLabel("Settings")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func empty(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(detail).font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    private func presentationChanged(_ visible: Bool) {
        guard visible != isPresented else { return }
        isPresented = visible
        model.menuBar.popoverVisibilityChanged(visible)
        if visible {
            collapseReply()
            replyError = nil
            inbox = MenuBarInboxRequests(status: model.menuBarStatus)
            presentationID = UUID()
        } else {
            releaseReplyConnection()
        }
    }

    private func expandReply(to request: ChannelWaitingRequest) {
        guard let requester = request.requester else {
            replyError = "Request preview unavailable. Open the channel to review it."
            return
        }
        guard let catalog = catalog(listing: request.target) else {
            replyError = "This channel is no longer available. Your draft is saved."
            return
        }
        let store = catalog.channel(id: request.target.channelID)
        collapseReply()
        replyError = nil
        replySession = AuxiliaryComposerSession(store: store, scope: .inboxReply(sequence: request.sequence),
                                                requester: requester,
                                                isConnected: { [weak catalog] in catalog?.phase.failure == nil })
        model.hold(store)
        holdsReplyConnection = true
        expandedChannel = request.target
    }

    private func collapseReply() {
        releaseReplyConnection()
        expandedChannel = nil
        replySession = nil
    }

    private func releaseReplyConnection() {
        guard holdsReplyConnection, let replySession else { return }
        model.release(replySession.store)
        holdsReplyConnection = false
    }

    /// The reply is saved, so the row turns Replied and the editor folds away, or the channel opens.
    private func confirmedReply(_ confirmation: AuxiliaryComposerSession.Confirmation, to target: ChannelTarget) {
        guard let replySession, model.catalogs.contains(where: { $0.api.baseURL == replySession.store.api.baseURL })
        else { return }
        inbox.record(target, .replied)
        if confirmation.opensChannel {
            closeThen { model.activate(target) }
        } else {
            collapseReply()
        }
    }

    /// Sends a choice the way a notification's choice does, or with several requests open, opens the
    /// reply with the choice in it.
    private func choose(_ choice: String, for request: ChannelWaitingRequest) {
        guard request.choiceSends else {
            expandReply(to: request)
            if expandedChannel == request.target { replySession?.addToReply(choice) }
            return
        }
        sendChoice(choice, to: request)
    }

    /// Sends a choice: its label, saved to the outbox, which delivers it and keeps a failure in the
    /// channel. The row turns Replied at once.
    private func sendChoice(_ choice: String, to request: ChannelWaitingRequest) {
        guard let catalog = catalog(listing: request.target),
              let content = ChannelNotification.Reply(choice, to: nil)?.content else {
            replyError = "This channel is no longer available."
            return
        }
        inbox.record(request.target, .replied)
        let outbox = model.outbox, server = catalog.api.baseURL, channelID = request.target.channelID
        Task { await outbox.send(content, to: channelID, on: server, answering: request.sequence) }
    }

    private func open(_ request: ChannelWaitingRequest) {
        closeThen { model.activate(request.target, sequence: request.sequence) }
    }

    private func openSettingsWindow() {
        NSApp.activate()
        openSettings()
    }

    private func close() {
        window.value?.orderOut(nil)
        presentationChanged(false)
    }

    private func closeThen(_ action: @escaping @MainActor () -> Void) {
        close()
        DispatchQueue.main.async(execute: action)
    }
}

/// A short request takes only its lines. A longer one scrolls within the cap, and AppKit hands the
/// wheel back to the inbox at either end. Opening the inbox flashes the scroller to show there's more,
/// and the bottom fades like a clamped transcript message until the reader reaches the end.
struct MenuBarInboxRequestText: View {
    static let maximumHeight: CGFloat = 160
    static let fadeHeight: CGFloat = 24
    var quote: String
    var presentationID: UUID
    @Environment(\.channelTextScale) private var textScale
    /// How much of the request is below the visible part, up to the fade's height.
    @ViewState private var hiddenBelow: CGFloat = 0

    var body: some View {
        ScrollView {
            Text(quote)
                .font(.system(size: 13 * textScale))
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(quote)
        }
        .onScrollGeometryChange(for: CGFloat.self) { Self.hiddenBelow($0) } action: { _, hidden in
            hiddenBelow = hidden
        }
        .mask(alignment: .bottom) {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(Self.endOpacity(hiddenBelow: hiddenBelow))],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.fadeHeight)
            }
        }
        .scrollIndicatorsFlash(onAppear: true)
        .scrollIndicatorsFlash(trigger: presentationID)
        .frame(maxHeight: Self.maximumHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    static func hiddenBelow(_ geometry: ScrollGeometry) -> CGFloat {
        min(max(geometry.contentSize.height - geometry.visibleRect.maxY, 0), fadeHeight)
    }

    /// The last line clears over the final points of scrolling, so the fade never drops off in one step.
    static func endOpacity(hiddenBelow: CGFloat) -> Double {
        1 - hiddenBelow / fadeHeight
    }
}

@MainActor
private final class MenuBarInboxWindowReference {
    weak var value: NSWindow?
}

private struct MenuBarInboxWindowObserver: NSViewRepresentable {
    var onAttach: (NSWindow) -> Void
    var onVisibility: (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onAttach = onAttach
        view.onVisibility = onVisibility
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onAttach = onAttach
        view.onVisibility = onVisibility
    }

    final class ObserverView: NSView {
        var onAttach: ((NSWindow) -> Void)?
        var onVisibility: ((Bool) -> Void)?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = nil
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                if let window { self?.onAttach?(window) }
            }
            observation = window.observe(\.isVisible, options: [.initial, .new]) { [weak self] _, change in
                let visible = change.newValue == true
                DispatchQueue.main.async { self?.onVisibility?(visible) }
            }
        }
    }
}
