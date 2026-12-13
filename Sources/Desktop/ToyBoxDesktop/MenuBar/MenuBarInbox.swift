import AppKit
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// The menu bar's window: the channels with something for you, then who's working. Clicking a
/// channel shows its inbox in place, and Back, Esc or ⌘[ returns to the list. Like a menu, the window
/// is one keyboard target, where the pointer and the arrow keys share one highlight and Return opens it.
/// It keeps the focus while a channel shows, so Esc goes back until the person clicks into the reply.
struct MenuBarInbox: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    /// Keeps the channel shown in place listed once its inbox empties, until the person goes back.
    @ViewState private var inbox = Inbox()
    /// The channel whose inbox shows in place of the list.
    @ViewState private var shown: ChannelTarget?
    @ViewState private var highlighted: ChannelTarget?
    @ViewState private var isPresented = false
    @FocusState private var isFocused: Bool
    @ViewState private var bodyHeight: CGFloat = 160
    @ViewState private var maximumHeight: CGFloat = 640
    @ViewState private var window = MenuBarInboxWindowReference()

    /// The footer and the divider above it.
    private static let footerHeight: CGFloat = 81

    var body: some View {
        let status = model.menuBarStatus
        let groups = inbox.groups(in: model.servers.shown, open: model.openChannels)
        let channel = shown.flatMap { target in groups?.first { $0.target == target } }
        let servers = groups.map(servers(listing:)) ?? []
        let rows = groups.map { rows($0, servers: servers) } ?? []
        VStack(spacing: 0) {
            if let channel {
                MenuBarChannelInbox(group: channel, messagesHeight: min(420, max(maximumHeight - Self.footerHeight - 160, 120)),
                                    back: back, open: { closeThen { model.activate(channel.target) } })
                    .id(channel.target)
            } else {
                list(status, groups: groups, rows: rows, servers: servers)
            }
            Divider()
            footer
        }
        .frame(width: 380)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onMoveCommand { direction in
            guard shown == nil else { return }
            switch direction {
            case .down: highlighted = Self.moving(highlighted, by: 1, in: rows.map(\.target))
            case .up: highlighted = Self.moving(highlighted, by: -1, in: rows.map(\.target))
            default: break
            }
        }
        .onKeyPress(.return) {
            guard shown == nil, let highlighted, rows.contains(where: { $0.target == highlighted }) else { return .ignored }
            show(highlighted)
            return .handled
        }
        .background {
            MenuBarInboxWindowObserver { attached in
                window.value = attached
                maximumHeight = min(640, (attached.screen?.visibleFrame.height ?? 664) - 24)
            } onVisibility: { visible in
                presentationChanged(visible)
            }
        }
        .onChange(of: model.catalogs.map(\.api.baseURL)) { _, _ in close() }
        .onAppear { presentationChanged(true) }
        .onDisappear { presentationChanged(false) }
        .onExitCommand {
            if shown != nil { back() }
            else { close() }
        }
        .accessibilityLabel("Toy Box inbox")
    }

    private func list(_ status: MenuBarStatus, groups: [Inbox.Group]?, rows: [Inbox.Group],
                      servers: [ChannelCatalogStore]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                contents(status, groups: groups, rows: rows, servers: servers)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
            }
            .frame(height: min(bodyHeight, max(maximumHeight - Self.footerHeight, 0)))
            .onChange(of: highlighted) { _, target in
                if let target { proxy.scrollTo(target) }
            }
        }
    }

    @ViewBuilder
    private func contents(_ status: MenuBarStatus, groups: [Inbox.Group]?, rows: [Inbox.Group],
                          servers: [ChannelCatalogStore]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.configurationError != nil || model.catalogs.isEmpty {
                empty(title: "Connect to Toy Box", detail: "Set a server in Settings to send a message.")
                Button("Open Settings") { closeThen { openSettingsWindow() } }
            } else {
                if let host = status.unreachableHost {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Offline. Your inbox may be out of date.")
                            .font(.system(size: 12))
                            .help(failureMessage ?? "Can't connect to \(host)")
                        Button("Retry") { model.refreshCatalog() }
                            .controlSize(.small)
                    }
                }
                if !rows.isEmpty {
                    inboxSection(rows, servers: servers)
                } else if groups == nil {
                    Text("Connecting…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                if !status.working.isEmpty {
                    if !rows.isEmpty { Divider() }
                    working(status.workingSection)
                }
                if groups != nil && rows.isEmpty && status.working.isEmpty {
                    if model.catalogs.allSatisfy(\.channels.isEmpty) && status.unreachableHost == nil {
                        empty(title: "No channels yet", detail: "Open Toy Box to create one.")
                    } else if status.unreachableHost == nil {
                        empty(title: "You’re caught up", detail: "Nothing new for you, and no agents are working.")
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

    /// The servers whose channels have something for you, in Settings' order.
    private func servers(listing groups: [Inbox.Group]) -> [ChannelCatalogStore] {
        model.servers.shown.filter { catalog in groups.contains { $0.catalog === catalog && !$0.isCaughtUp } }
    }

    /// The channels with something for you, as the list shows them: in the Inbox page's order, under
    /// their servers when there are several.
    private func rows(_ groups: [Inbox.Group], servers: [ChannelCatalogStore]) -> [Inbox.Group] {
        let waiting = groups.filter { !$0.isCaughtUp }
        guard servers.count > 1 else { return waiting }
        return servers.flatMap { catalog in waiting.filter { $0.catalog === catalog } }
    }

    private func inboxSection(_ rows: [Inbox.Group], servers: [ChannelCatalogStore]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Inbox").font(.system(size: 15, weight: .semibold))
                Text(rows.count == 1 ? "1 channel" : "\(rows.count) channels")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, 6)
            if servers.count > 1 {
                ForEach(servers, id: \.api.baseURL) { catalog in
                    Text(catalog.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, catalog === servers.first ? 0 : 8)
                    ForEach(rows.filter { $0.catalog === catalog }) { row($0) }
                }
            } else {
                ForEach(rows) { row($0) }
            }
        }
        // Like a menu, leaving the rows lets go of the highlight.
        .onHover { if !$0 { highlighted = nil } }
    }

    private func row(_ group: Inbox.Group) -> some View {
        MenuBarInboxRow(group: group, isHighlighted: highlighted == group.target,
                        onHover: { highlighted = group.target }, open: { show(group.target) })
            .padding(.horizontal, -MenuBarInboxRow.padding)
            .id(group.target)
    }

    private func working(_ section: MenuBarStatus.Section) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your Team").font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(section.items) { input in
                Button {
                    closeThen { model.activate(input.target) }
                } label: {
                    HStack(spacing: 8) {
                        ChannelMark(input.channel.avatar, api: model.catalogs.first(at: input.target.serverURL)?.api,
                                    size: 24)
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

    /// Like a menu, the first step down highlights the first row and the first step up the last.
    /// After that each step moves one row, stopping at the ends.
    static func moving(_ highlighted: ChannelTarget?, by offset: Int, in rows: [ChannelTarget]) -> ChannelTarget? {
        guard !rows.isEmpty else { return nil }
        guard let index = highlighted.flatMap(rows.firstIndex) else { return offset > 0 ? rows.first : rows.last }
        return rows[max(0, min(index + offset, rows.count - 1))]
    }

    private func show(_ target: ChannelTarget) {
        inbox.selection = target
        shown = target
    }

    private func back() {
        highlighted = shown
        shown = nil
        inbox.selection = nil
        isFocused = true
    }

    private func presentationChanged(_ visible: Bool) {
        guard visible != isPresented else { return }
        isPresented = visible
        model.menuBar.popoverVisibilityChanged(visible)
        if visible {
            inbox = Inbox()
            shown = nil
            highlighted = nil
            isFocused = true
        }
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
