import ToyBoxClient
import ToyBoxKit
import QuickLook
import SwiftUI
import ToyBoxUI
import UIKit
import WebKit
import TranscriptKit

struct ArtifactViewer: View {
    @Bindable var session: ChannelArtifactSession
    @Environment(AppModel.self) private var app
    @Environment(ChannelInteraction.self) private var interaction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL
    @ViewState private var reader = ArtifactReader()
    @ViewState private var isShowingSource = false
    @AccessibilityFocusState private var titleFocused: Bool

    private var hasNavigation: Bool { (session.pages?.artifacts.count ?? 0) > 1 }
    private var bottomClearance: CGFloat { hasNavigation ? 88 : 24 }
    private var canPrepareOriginal: Bool {
        session.resource != nil && !session.isUnavailable && !session.isLoading && !reader.original.isPreparing
    }
    private var canZoom: Bool {
        _ = reader.imageRevision
        return reader.imageView != nil
    }
    private var channel: ChannelStore? {
        guard let store = app.selectedStore, store.id == session.channelID,
              store.api.baseURL == session.server else { return nil }
        return store
    }
    private var source: ChannelArtifact.Share? {
        guard let artifact = session.artifact else { return nil }
        return channel?.artifactShares[artifact.file.id]
    }

    var body: some View {
        ZStack {
            page
                .id(session.artifact?.id)
                .transition(pageTransition)
            if session.isLoading {
                DelayedProgressView("Loading artifact...")
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) {
            if hasNavigation {
                navigation
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .navigationBarBackButtonHidden()
        .toolbar { toolbar }
        .quickLookPreview(Bindable(reader.original).preview)
        .sheet(item: Bindable(reader.original).sharing) { share in
            ArtifactShareSheet(file: share.file) { session.actionError = $0 }
        }
        .sheet(isPresented: $isShowingSource) {
            if let content = session.content, let text = content.text {
                ArtifactWidgetSource(title: session.artifact?.title ?? content.artifact.title, source: text)
            }
        }
        .alert("Couldn't Complete Action", item: $session.actionError) { _ in
        } message: {
            Text($0).foregroundStyle(Color(uiColor: .label))
        }
        .task(id: session.artifact?.id) { titleFocused = true }
        .onChange(of: session.artifact?.id) { _, _ in reader.original.cancel() }
        .onChange(of: session.isUnavailable) { _, unavailable in
            if unavailable { reader.original.cancel() }
        }
        .onChange(of: session.isPresented) { _, presented in
            if !presented { reader.reset() }
        }
        .onChange(of: ObjectIdentifier(session)) { _, _ in reader.reset() }
        .onChange(of: session.server) { _, _ in reader.reset() }
        .onChange(of: session.channelID) { _, _ in reader.reset() }
        .onDisappear { reader.original.stop() }
    }

    private var pageTransition: AnyTransition {
        guard !reduceMotion, session.direction != 0 else { return .opacity }
        let offset: CGFloat = session.direction > 0 ? 40 : -40
        return .asymmetric(insertion: .offset(x: offset).combined(with: .opacity),
                           removal: .offset(x: -offset).combined(with: .opacity))
    }

    @ViewBuilder
    private var page: some View {
        if session.isUnavailable {
            ContentUnavailableView("Artifact Unavailable", systemImage: "doc.badge.ellipsis",
                                   description: Text("This artifact is no longer available."))
        } else if let content = session.content {
            switch content.payload {
            case .markdown(let text):
                ArtifactMarkdownDocument(content: content, text: text, reader: reader, bottomInset: bottomClearance)
            case .html(let text):
                ArtifactHTMLDocument(content: content, text: text, reader: reader, bottomInset: bottomClearance)
            case .image(let image), .svg(let image):
                ArtifactNativeImage(content: content, image: image,
                                    title: session.artifact?.title ?? content.artifact.title, reader: reader,
                                    onError: { session.actionError = $0 })
                    .onAppear { reader.imageRevision += 1 }
                    .onDisappear { reader.imageRevision += 1 }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, bottomClearance)
                    .background(Color(uiColor: .secondarySystemBackground))
            case .widget(let text):
                ArtifactWidgetPage(title: session.artifact?.title ?? content.artifact.title, source: text,
                                   resource: content.resource, avatar: channel?.state?.channel.avatar,
                                   api: channel?.api, bottomInset: bottomClearance) { isShowingSource = true }
            case .file:
                unsupported(content)
            }
        } else if let error = session.loadError {
            failure(error)
        } else if session.artifact == nil {
            ContentUnavailableView("No Artifacts Yet", systemImage: "doc",
                                   description: Text("Files shared by this team will appear here."))
        }
    }

    private func failure(_ error: String) -> some View {
        ContentUnavailableView {
            Label("Couldn't Load Artifact", systemImage: "doc.badge.ellipsis")
        } description: {
            Text(error)
        } actions: {
            Button("Retry") { reader.reload(session) }
        }
        .padding(.bottom, bottomClearance)
    }

    private func unsupported(_ content: ArtifactContent) -> some View {
        ContentUnavailableView {
            Label {
                Text("No Preview Available")
            } icon: {
                if let icon = UIDocumentInteractionController(url: content.file).icons.last {
                    Image(uiImage: icon).resizable().scaledToFit().frame(width: 64, height: 64)
                } else {
                    Image(systemName: "doc")
                }
            }
        } description: {
            Text("This \(content.kind.label(for: content.artifact)) file can be opened with Quick Look or shared to another app.")
        } actions: {
            Button("Quick Look", systemImage: "eye") { prepareOriginal(sharing: false) }
                .disabled(!canPrepareOriginal)
            Button("Share Original", systemImage: "square.and.arrow.up") {
                prepareOriginal(sharing: true)
            }
            .disabled(!canPrepareOriginal)
        }
        .padding(.bottom, bottomClearance)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Back to Conversation", systemImage: "chevron.backward") { session.close() }
                .labelStyle(.iconOnly)
                .keyboardShortcut(.escape, modifiers: [])
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 2) {
                Text(session.artifact?.title ?? "Artifacts")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(session.subtitle)
                    .font(.caption)
                    .foregroundStyle(Color(uiColor: .label))
                    .lineLimit(1)
            }
            .accessibilityShowsLargeContentViewer {
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.artifact?.title ?? "Artifacts").font(.headline)
                    Text(session.subtitle).font(.subheadline)
                }
                .foregroundStyle(Color(uiColor: .label))
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($titleFocused)
        }
        ToolbarItemGroup(placement: sizeClass == .compact ? .bottomBar : .topBarTrailing) {
            Button("Share Original", systemImage: "square.and.arrow.up") {
                prepareOriginal(sharing: true)
            }
            .labelStyle(.iconOnly)
            .disabled(!canPrepareOriginal)
            Menu {
                Button("Open in Toy Box", systemImage: "arrow.up.forward.app") {
                    if let url = session.toyBoxURL { openURL(url) }
                }
                .disabled(session.isUnavailable || session.toyBoxURL == nil)
                Button("Reload", systemImage: "arrow.clockwise") { reader.reload(session) }
                    .disabled(session.isUnavailable || session.isLoading)
                Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = session.resource }
                    .disabled(session.resource == nil)
                Button("Quick Look", systemImage: "eye") { prepareOriginal(sharing: false) }
                    .disabled(!canPrepareOriginal)
                if session.kind == .widget {
                    Button("View Source", systemImage: "curlybraces") { isShowingSource = true }
                        .disabled(session.content?.kind != .widget)
                }
                if session.kind == .image || session.kind == .svg {
                    Divider()
                    Button("Fit Image", systemImage: "arrow.down.right.and.arrow.up.left") { reader.imageView?.fit() }
                        .disabled(!canZoom)
                    Button("Actual Size", systemImage: "1.magnifyingglass") { reader.imageView?.actualSize() }
                        .disabled(!canZoom)
                }
                if let source {
                    Divider()
                    Button("Show in Conversation", systemImage: "bubble") {
                        session.close()
                        interaction.reveal(sequence: source.sequence)
                    }
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
        }
    }

    private var navigation: some View {
        let artifacts = session.pages?.artifacts ?? []
        return PagerCapsule(noun: "Artifact", label: "Artifacts", ids: artifacts.map(\.id),
                            selection: session.artifact?.id, canShowPrevious: session.pages?.canShowPrevious == true,
                            canShowNext: session.pages?.canShowNext == true, move: { move(by: $0) }, select: select) {
            artifacts[$0].title
        } thumbnail: {
            thumbnail(artifacts[$0])
        }
    }

    @ViewBuilder
    private func thumbnail(_ artifact: ChannelArtifact) -> some View {
        if let image = session.thumbnails[artifact.id] {
            Image(uiImage: UIImage(cgImage: image)).resizable().scaledToFit()
                .accessibilityHidden(true)
        } else {
            OverviewArtifactSymbol(artifact: artifact, size: 22)
        }
    }

    private func prepareOriginal(sharing: Bool) {
        guard !reader.original.isPreparing, let artifact = session.artifact else { return }
        guard let resource = session.resource, !session.isUnavailable else {
            session.actionError = "The original artifact is unavailable."
            return
        }
        session.actionError = nil
        reader.original.prepare(artifact, from: resource, content: session.content, sharing: sharing) {
            session.actionError = $0
        }
    }

    private func move(by offset: Int) {
        withAnimation(.easeInOut(duration: 0.2)) { session.move(by: offset) }
    }

    private func select(_ id: String) {
        withAnimation(.easeInOut(duration: 0.2)) { _ = session.select(id) }
    }
}

private struct ArtifactMarkdownDocument: View {
    let content: ArtifactContent
    let text: String
    let reader: ArtifactReader
    let bottomInset: CGFloat
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @ViewState private var position: ScrollPosition
    @ViewState private var offset: CGFloat = 0

    init(content: ArtifactContent, text: String, reader: ArtifactReader, bottomInset: CGFloat) {
        self.content = content
        self.text = text
        self.reader = reader
        self.bottomInset = bottomInset
        _position = ViewState(initialValue: ScrollPosition(y: reader.markdownOffsets[content.artifact.id] ?? 0))
    }

    var body: some View {
        ScrollView {
            TranscriptMarkdown(content: text, baseURL: content.resource, lineSpacing: 0,
                               textScale: bodySize / 14, preservesLineBreaks: false,
                               copyCode: { UIPasteboard.general.string = $0 }, mentionInk: { _ in .accentColor })
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, sizeClass == .regular ? 24 : 16)
                .padding(.top, 24)
                .padding(.bottom, bottomInset)
        }
        .scrollPosition($position)
        .scrollEdgeEffectStyle(.hard, for: .top)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, value in offset = value }
        .onDisappear { reader.markdownOffsets[content.artifact.id] = offset }
    }
}

private struct ArtifactHTMLDocument: View {
    let content: ArtifactContent
    let text: String
    let reader: ArtifactReader
    let bottomInset: CGFloat
    @ViewState private var renderer = ArtifactWebRenderer.phone()
    @ViewState private var retry = 0

    var body: some View {
        ZStack {
            GeometryReader { geometry in
                ArtifactWebView(renderer: renderer, safeArea: geometry.safeAreaInsets, bottomInset: bottomInset)
                    .ignoresSafeArea(edges: .vertical)
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            if renderer.isLoading { DelayedProgressView("Loading artifact...") }
            if let error = renderer.error {
                ContentUnavailableView {
                    Label("Couldn't Load Artifact", systemImage: "doc.badge.ellipsis")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { retry += 1 }
                }
                .background(Color(uiColor: .systemBackground))
            }
        }
        .task(id: LoadIdentity(file: content.file, retry: retry)) {
            reader.webRenderer = renderer
            await renderer.load(text, directory: content.directory, server: content.server, resource: content.resource,
                                state: reader.webReadingStates[content.artifact.id])
        }
        .onDisappear {
            if let state = renderer.readingState { reader.webReadingStates[content.artifact.id] = state }
            renderer.stop()
            if reader.webRenderer === renderer { reader.webRenderer = nil }
        }
    }

    private struct LoadIdentity: Hashable {
        let file: URL
        let retry: Int
    }
}

private struct ArtifactWebView: UIViewRepresentable {
    let renderer: ArtifactWebRenderer
    let safeArea: EdgeInsets
    let bottomInset: CGFloat

    func makeUIView(context: Context) -> WKWebView {
        renderer.webView.scrollView.contentInsetAdjustmentBehavior = .never
        updateUIView(renderer.webView, context: context)
        return renderer.webView
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let next = UIEdgeInsets(top: safeArea.top, left: 0, bottom: safeArea.bottom + bottomInset, right: 0)
        if view.obscuredContentInsets != next { view.obscuredContentInsets = next }
    }
}

private struct ArtifactNativeImage: UIViewRepresentable {
    let content: ArtifactContent
    let image: ArtifactDecodedImage
    let title: String
    let reader: ArtifactReader
    let onError: (String) -> Void

    func makeUIView(context: Context) -> ArtifactImageScrollView {
        let view = ArtifactImageScrollView()
        configure(view)
        return view
    }

    func updateUIView(_ view: ArtifactImageScrollView, context: Context) { configure(view) }

    private func configure(_ view: ArtifactImageScrollView) {
        view.onError = onError
        view.configure(image: UIImage(cgImage: image.image), size: image.size, file: content.file, title: title)
        reader.imageView = view
    }

    static func dismantleUIView(_ view: ArtifactImageScrollView, coordinator: ()) { view.stop() }
}
