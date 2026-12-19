import SwiftUI
import ToyBoxClient
import ToyBoxKit
import ToyBoxUI
import ToyBoxWidgetViews
import WidgetKit

/// A `.widget` artifact drawn by the Home Screen's own views at both sizes, or the validator's first
/// problem when it can't be drawn.
struct ArtifactWidgetPage: View {
    /// What the widget's Edit Widget picker lists it as.
    let title: String
    let source: String
    /// Where its server serves it, which its images are beside.
    let resource: URL
    let avatar: ChannelAvatar?
    let api: ChannelAPI?
    let bottomInset: CGFloat
    let viewSource: () -> Void
    private let widget: Result<ChannelWidget, ChannelWidget.Problem>
    @ViewState private var width: CGFloat = 0
    @ViewState private var images: [String: CGImage] = [:]
    @Environment(\.displayScale) private var displayScale

    init(title: String, source: String, resource: URL, avatar: ChannelAvatar?, api: ChannelAPI?, bottomInset: CGFloat,
         viewSource: @escaping () -> Void) {
        self.title = title
        self.source = source
        self.resource = resource
        self.avatar = avatar
        self.api = api
        self.bottomInset = bottomInset
        self.viewSource = viewSource
        widget = Result { () throws(ChannelWidget.Problem) in try ChannelWidget(validating: Data(source.utf8)) }
    }

    var body: some View {
        switch widget {
        case .success(let widget):
            ScrollView {
                let now = Date.now
                TimelineView(.explicit([now] + widget.changes(after: now, through: now.addingTimeInterval(2 * 86_400),
                                                              calendar: .current))) { timeline in
                    VStack(spacing: 28) {
                        preview(widget, size: .small, date: timeline.date)
                        preview(widget, size: .medium, date: timeline.date)
                        addition
                    }
                }
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .scenePadding(.horizontal)
                .padding(.top, 24)
                .padding(.bottom, bottomInset)
            }
            .task(id: source) {
                // The Home Screen's copy may be older than what's open here.
                WidgetCenter.shared.reloadTimelines(ofKind: ChannelWidget.kind)
                await loadImages(of: widget)
            }
        case .failure(let problem):
            ContentUnavailableView {
                Label("This widget can't be shown", systemImage: "widget.small")
            } description: {
                Text(problem.description)
            } actions: {
                Button("View Source", action: viewSource)
            }
            .padding(.bottom, bottomInset)
        }
    }

    private func preview(_ widget: ChannelWidget, size: ChannelWidget.Size, date: Date) -> some View {
        let frame = Self.frame(size, in: width)
        return ChannelWidgetContent(widget, title: title, size: size, date: date, images: images,
                                    margins: Self.margins) { side in
            ChannelMark(avatar, api: api, size: side)
        } action: { button in
            Button(button.title) {}.accessibilityRemoveTraits(.isButton)
        }
        .frame(width: frame.width, height: frame.height)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .allowsHitTesting(false)
    }

    /// Each image beside the widget, shrunk to the medium's width as the Home Screen's copy is.
    private func loadImages(of widget: ChannelWidget) async {
        guard let api else { return }
        let maxPixelSize = Int((Self.largestMedium.width * displayScale).rounded(.up))
        var loaded: [String: CGImage] = [:]
        for image in widget.images {
            guard let address = image.url(relativeTo: resource),
                  let data = try? await api.resource(at: address),
                  let picture = ChannelImageDecoder.thumbnail(data: data, maxPixelSize: maxPixelSize) else { continue }
            loaded[image.path] = picture
        }
        images = loaded
    }

    private var addition: some View {
        VStack(spacing: 8) {
            Image(systemName: "widget.small.badge.plus").font(.title2).accessibilityHidden(true)
            Text("Add the Toy Box Channel Widget, then touch and hold it and choose “\(title)” in Edit Widget.")
                .font(.footnote)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
    }

    /// The largest iPhone's medium widget, which smaller widths scale down as the Home Screen does.
    private static let largestMedium = CGSize(width: 364, height: 170)
    private static let cornerRadius: CGFloat = 22
    /// The iPhone Home Screen's widget margins, which the app's environment doesn't have.
    private static let margins = EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)

    static func frame(_ size: ChannelWidget.Size, in width: CGFloat) -> CGSize {
        let mediumWidth = min(width, largestMedium.width)
        let height = mediumWidth * largestMedium.height / largestMedium.width
        return size == .small ? CGSize(width: height, height: height) : CGSize(width: mediumWidth, height: height)
    }
}

/// A `.widget`'s JSON as the lead wrote it.
struct ArtifactWidgetSource: View {
    let title: String
    let source: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical]) {
                Text(source)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }
}
