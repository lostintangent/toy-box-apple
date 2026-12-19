import AppIntents
import OSLog
import SwiftUI
import ToyBoxClient
import ToyBoxKit
import ToyBoxMobileIntegrations
import ToyBoxUI
import ToyBoxWidgetViews
import WidgetKit

/// A widget a channel's lead wrote as a `.widget` artifact. With none chosen, it shows the one shared
/// most recently, so adding it usually just works.
struct MobileChannelWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: ChannelWidget.kind, intent: ChannelWidgetChoice.self,
                               provider: MobileChannelWidgetProvider()) { entry in
            MobileChannelWidgetContent(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Channel Widget")
        .description("Shows a widget a channel's lead made for you.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

struct ChannelWidgetChoice: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Channel Widget"
    static let description = IntentDescription("Choose which channel's widget to show.")

    @Parameter(title: "Widget")
    var widget: ChannelWidgetEntity?

    /// The chosen file, or with none chosen the newest, from a list that's newest first.
    func file(in files: [ChannelWidgetFile]) -> ChannelWidgetFile? {
        guard let widget else { return files.first }
        return files.first { $0.id == widget.id }
    }
}

struct ChannelWidgetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Channel Widget"
    static let defaultQuery = ChannelWidgetQuery()

    let id: String
    let title: String
    let channelName: String

    init(_ file: ChannelWidgetFile) {
        id = file.id
        title = file.title
        channelName = file.channelName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(channelName)")
    }
}

struct ChannelWidgetQuery: EntityQuery {
    func entities(for identifiers: [ChannelWidgetEntity.ID]) async throws -> [ChannelWidgetEntity] {
        try ChannelWidgets.saved(in: MobileSharedContainer.url())
            .filter { identifiers.contains($0.id) }.map(ChannelWidgetEntity.init)
    }

    func suggestedEntities() async throws -> [ChannelWidgetEntity] {
        try ChannelWidgets.saved(in: MobileSharedContainer.url()).map(ChannelWidgetEntity.init)
    }
}

struct ChannelWidgetEntry: TimelineEntry {
    enum State {
        case showing(ChannelWidget, ChannelWidgetFile.Loaded)
        case invalid(ChannelWidget.Problem)
        /// The server can't be reached and there's no copy yet.
        case unreachable
        /// No channel has a widget yet, or the chosen one was removed.
        case missing(wasChosen: Bool)
    }

    var date: Date
    var state: State
    var file: ChannelWidgetFile?
    /// Opens the widget's channel.
    var url: URL?
    /// How each of its buttons' last tap went.
    var taps: ChannelWidgetTaps?

    /// How `button`'s last tap shows at this entry's date.
    func tap(_ button: ChannelWidget.Button) -> ChannelWidget.Button.Tap.State {
        guard let taps, let file else { return .ready }
        return taps.state(of: button, in: file, at: date)
    }
}

struct MobileChannelWidgetProvider: AppIntentTimelineProvider {
    private static let logger = Logger(subsystem: "dev.toybox.mobile.widget", category: "ChannelWidget")

    func placeholder(in context: Context) -> ChannelWidgetEntry {
        .init(date: .now, state: .missing(wasChosen: false))
    }

    func snapshot(for choice: ChannelWidgetChoice, in context: Context) async -> ChannelWidgetEntry {
        await entry(for: choice, in: context, at: .now)
    }

    /// An entry at each moment the widget changes by itself, like a list moving on to tomorrow or a
    /// button's Sent giving way to its title, and a fresh fetch every 15 minutes or when the app sees the
    /// channel's widgets change. A button's tap reloads it too.
    func timeline(for choice: ChannelWidgetChoice, in context: Context) async -> Timeline<ChannelWidgetEntry> {
        let now = Date.now
        let entry = await entry(for: choice, in: context, at: now)
        var dates = [now]
        if case .showing(let widget, _) = entry.state {
            dates += widget.changes(after: now, through: now.addingTimeInterval(86_400), calendar: .current)
            dates += widget.buttons.compactMap { button in
                if case .sent(let until) = entry.tap(button) { until } else { nil }
            }
        }
        dates = Array(Set(dates)).sorted()
        return Timeline(entries: dates.map { date in
            var next = entry
            next.date = date
            return next
        }, policy: .after(now.addingTimeInterval(15 * 60)))
    }

    private func entry(for choice: ChannelWidgetChoice, in context: Context, at now: Date) async -> ChannelWidgetEntry {
        let files: [ChannelWidgetFile]
        let copies: URL
        do {
            files = try ChannelWidgets.saved(in: MobileSharedContainer.url())
            copies = try MobileSharedContainer.widgetCopies
        } catch {
            Self.logger.error("Could not read the channel widgets: \(error.localizedDescription, privacy: .public)")
            return .init(date: now, state: .missing(wasChosen: choice.widget != nil))
        }
        guard let file = choice.file(in: files) else { return .init(date: now, state: .missing(wasChosen: choice.widget != nil)) }
        let url = await channelURL(for: file)
        // iPhones draw widgets at 3x at most.
        let side = max(context.displaySize.width, context.displaySize.height) * 3
        guard let loaded = await file.load(maxPixelSize: Int(side.rounded(.up)), cache: copies) else {
            return .init(date: now, state: .unreachable, file: file, url: url)
        }
        switch loaded.widget {
        case .success(let widget):
            let taps: ChannelWidgetTaps?
            do { taps = try ChannelWidgetTaps.mobile } catch {
                Self.logger.error("Could not read the widget's taps: \(error.localizedDescription, privacy: .public)")
                taps = nil
            }
            return .init(date: now, state: .showing(widget, loaded), file: file, url: url, taps: taps)
        case .failure(let problem): return .init(date: now, state: .invalid(problem), file: file, url: url)
        }
    }

    @MainActor private func channelURL(for file: ChannelWidgetFile) -> URL? {
        guard let target = file.target, let registration = try? MobilePushRegistrationStore().registrations.first(where: {
            ChannelTarget.normalizedServer($0.serverURL) == target.serverURL
        }) else { return nil }
        return ChannelActivityLink(channelID: target.channelID, registrationID: registration.registrationID).url
    }
}

struct MobileChannelWidgetContent: View {
    let entry: ChannelWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var margins

    var body: some View {
        Group {
            switch entry.state {
            case .showing(let widget, let loaded):
                ChannelWidgetContent(widget, title: entry.file?.title ?? "", size: family == .systemMedium ? .medium : .small,
                                     date: entry.date,
                                     staleSince: loaded.isStale ? loaded.fetchedAt : nil, images: loaded.images,
                                     margins: margins) { side in
                    if let avatar = loaded.avatar {
                        Image(decorative: avatar, scale: 1).resizable().scaledToFill()
                    } else {
                        ChannelMark(entry.file?.avatar, size: side)
                    }
                } tap: { entry.tap($0) } action: { button in
                    if let file = entry.file {
                        Toggle(isOn: entry.tap(button) != .ready, intent: SendToChannelIntent(button, in: file)) {
                            Text(button.title)
                        }
                    }
                }
            case .invalid(let problem):
                status("This widget can't be shown", detail: problem.description, symbol: "widget.small")
            case .unreachable:
                status("Can't connect", detail: entry.file?.title ?? "", symbol: "wifi.exclamationmark")
            case .missing(let wasChosen):
                if wasChosen {
                    status("This widget was removed", detail: "Touch and hold to choose another.", symbol: "widget.small")
                } else {
                    status("No widgets yet", detail: "Ask a channel's lead to make one.",
                           symbol: "widget.small.badge.plus")
                }
            }
        }
        .widgetURL(entry.url)
    }

    private func status(_ title: String, detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            Spacer(minLength: 0)
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(margins)
        .accessibilityElement(children: .combine)
    }
}

private extension ChannelWidget {
    /// Its buttons in either size.
    var buttons: [ChannelWidget.Button] {
        func buttons(in blocks: [Block]) -> [ChannelWidget.Button] {
            blocks.flatMap { block -> [ChannelWidget.Button] in
                switch block {
                case .button(let button): [button]
                case .columns(let columns): columns.flatMap(buttons(in:))
                default: []
                }
            }
        }
        return buttons(in: small + medium)
    }
}
