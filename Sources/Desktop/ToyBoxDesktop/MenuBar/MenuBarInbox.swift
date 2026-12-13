import AppKit
import ToyBoxClient
import ToyBoxKit
import SwiftUI
import ToyBoxUI

/// Every channel's inbox, requests first, then who's working. Each opening starts a fresh order,
/// which then holds still, so nothing slides out from under the pointer.
struct MenuBarInbox: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @ViewState private var inbox = Inbox()
    @ViewState private var isPresented = false
    @ViewState private var presentationID = UUID()
    @ViewState private var replying: ChannelTarget?
    @FocusState private var isReplying: Bool
    @ViewState private var bodyHeight: CGFloat = 160
    @ViewState private var maximumHeight: CGFloat = 640
    @ViewState private var window = MenuBarInboxWindowReference()

    var body: some View {
        let status = model.menuBarStatus
        let groups = inbox.groups(in: model.servers.shown, readingPeers: model.servers.isReadingPeers,
                                  open: model.openChannels)
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    contents(status, groups: groups)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
                }
                .frame(height: min(bodyHeight, max(maximumHeight - 81, 0)))
                .onChange(of: replying) { _, target in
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
        .onChange(of: model.catalogs.map(\.api.baseURL)) { _, _ in close() }
        .onAppear { presentationChanged(true) }
        .onDisappear { presentationChanged(false) }
        .onExitCommand {
            if replying != nil { replying = nil }
            else { close() }
        }
        .accessibilityLabel("Toy Box inbox")
    }

    @ViewBuilder
    private func contents(_ status: MenuBarStatus, groups: [Inbox.Group]?) -> some View {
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
                // The inbox waits for every server and its peers, so its order holds once shown.
                if let groups, !groups.isEmpty {
                    inboxSection(groups)
                } else if groups == nil {
                    Text("Connecting…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                if !status.working.isEmpty {
                    if groups?.isEmpty != true { Divider() }
                    working(status.workingSection)
                }
                if groups?.isEmpty == true && status.working.isEmpty {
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

    private func inboxSection(_ groups: [Inbox.Group]) -> some View {
        let count = groups.count { !$0.isCaughtUp }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Inbox").font(.system(size: 15, weight: .semibold))
                if count > 0 {
                    Text(count == 1 ? "1 channel" : "\(count) channels")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Divider() }
                MenuBarInboxGroup(group: group, showsServer: model.servers.shown.count > 1,
                                  presentationID: presentationID, replying: $replying, isReplying: $isReplying,
                                  open: { sequence in closeThen { model.activate(group.target, sequence: sequence) } })
            }
        }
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

    private func presentationChanged(_ visible: Bool) {
        guard visible != isPresented else { return }
        isPresented = visible
        model.menuBar.popoverVisibilityChanged(visible)
        if visible {
            replying = nil
            inbox = Inbox()
            presentationID = UUID()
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
