import CoreGraphics
import SwiftUI
import ToyBoxKit
import WidgetKit

/// A channel's `.widget`, drawn the same on the Home Screen and in its artifact's preview. The caller
/// draws the channel's mark at the size it's given and makes each button, so this stays free of the
/// client.
package struct ChannelWidgetContent<Mark: View, Action: View>: View {
    let widget: ChannelWidget
    /// Its artifact's title, which names it in the header.
    let title: String
    let size: ChannelWidget.Size
    let date: Date
    /// The last update, when the widget couldn't reach its server since.
    let staleSince: Date?
    let images: [String: CGImage]
    /// The Home Screen's margins, which only a widget's own environment knows.
    let margins: EdgeInsets
    let mark: (CGFloat) -> Mark
    let buttons: ChannelWidgetButtons<Action>

    package init(_ widget: ChannelWidget, title: String, size: ChannelWidget.Size, date: Date, staleSince: Date? = nil,
                 images: [String: CGImage] = [:], margins: EdgeInsets, @ViewBuilder mark: @escaping (CGFloat) -> Mark,
                 tap: @escaping (ChannelWidget.Button) -> ChannelWidget.Button.Tap.State = { _ in .ready },
                 @ViewBuilder action: @escaping (ChannelWidget.Button) -> Action) {
        self.margins = margins
        self.widget = widget
        self.title = title
        self.size = size
        self.date = date
        self.staleSince = staleSince
        self.images = images
        self.mark = mark
        buttons = ChannelWidgetButtons(tint: widget.tint?.color ?? .accentColor, tap: tap, action: action)
    }

    package var body: some View {
        let blocks = widget.blocks(for: size)
        Group {
            if size == .small, blocks.count == 1, case .image(let image) = blocks[0] {
                ChannelWidgetPicture(image: image, images: images)
            } else if case .columns(let columns)? = blocks.first,
                      let index = columns.firstIndex(where: \.isPicture), case .image(let image) = columns[index][0] {
                // A picture takes its whole column edge to edge, so the header moves over the others. It
                // keeps company while the others can show a block, and otherwise fills the widget alone.
                let others = columns.indices.filter { $0 != index }.map { columns[$0] }
                let rest = (others.count == 1 ? others[0] : [.columns(others)]) + blocks.dropFirst()
                let picture = ChannelWidgetPicture(image: image, images: images)
                ViewThatFits(in: .vertical) {
                    HStack(spacing: 0) {
                        if index > 0 { companion(rest) }
                        picture.frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity,
                                      minHeight: 0, idealHeight: 0, maxHeight: .infinity)
                        if index == 0 { companion(rest) }
                    }
                    picture
                }
            } else {
                panel(blocks)
            }
        }
        .tint(buttons.tint)
    }

    private func panel(_ blocks: [ChannelWidget.Block], requiresBlock: Bool = false) -> some View {
        ChannelWidgetStack(blocks: blocks, date: date, prominent: size == .small && blocks.count(where: \.isValue) == 1,
                           lead: widget.blocks(for: size).flatMap(\.figures).first, images: images, buttons: buttons,
                           requiresBlock: requiresBlock) {
            ChannelWidgetHeader(title: title, tint: buttons.tint, staleSince: staleSince, mark: mark)
        }
        .padding(margins)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The panel beside a picture, measured by its header and its shortest block.
    private func companion(_ blocks: [ChannelWidget.Block]) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 8) {
                ChannelWidgetHeader(title: title, tint: buttons.tint, staleSince: staleSince, mark: mark)
                ChannelWidgetShortest(sharing: 1) {
                    ForEach(blocks.indices, id: \.self) { index in
                        ChannelWidgetStack<EmptyView, Action>(blocks: [blocks[index]], date: date, prominent: false,
                                                              lead: nil, images: images, buttons: buttons) { EmptyView() }
                    }
                }
            }
            .padding(margins)
            .hidden()
            panel(blocks, requiresBlock: true).frame(minHeight: 0, idealHeight: 0)
        }
    }
}

/// Measures as the shortest of its subviews, each as wide as one of `sharing` columns, to hold a place for
/// the least they can show: columns keep their place in the lead's order while any of them can show its
/// first block.
private struct ChannelWidgetShortest: Layout {
    let sharing: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.map { ($0 - 16 * CGFloat(sharing - 1)) / CGFloat(sharing) }
        let heights = subviews.map { $0.sizeThatFits(.init(width: width, height: proposal.height)).height }
        return CGSize(width: proposal.width ?? 0, height: heights.min() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews { subview.place(at: bounds.origin, proposal: .init(bounds.size)) }
    }
}

/// A widget's or a column's blocks, the first at the top, the last at the bottom and the rest spaced
/// evenly between. They keep the lead's order of importance, so when the text is too large for them all,
/// the last ones drop whole rather than truncate, and when even the first can't fit, the first that can
/// shows alone. A list, a figure and columns keep their place in that order by their first item, number
/// or shortest column, and a closing button shares the bottom line with the text before it when both fit.
struct ChannelWidgetStack<Header: View, Action: View>: View {
    let blocks: [ChannelWidget.Block]
    let date: Date
    /// A big value alone in a small widget, drawn larger.
    let prominent: Bool
    /// The widget's first figure, the only one that can stand without its label.
    let lead: ChannelWidget.Block?
    let images: [String: CGImage]
    let buttons: ChannelWidgetButtons<Action>
    /// Shows at least one block, for a panel that otherwise gives its room to a picture.
    var requiresBlock = false
    @ViewBuilder let header: () -> Header
    @Environment(\.channelWidgetGrows) private var grows
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Item {
        case block(ChannelWidget.Block)
        case closing(note: String, button: ChannelWidget.Button)
    }

    private var items: [Item] {
        var items = blocks.map(Item.block)
        if blocks.count >= 2, case .text(let note) = blocks[blocks.count - 2], case .button(let button)? = blocks.last {
            items.removeLast(2)
            items.append(.closing(note: note, button: button))
        }
        return items
    }

    var body: some View {
        let items = items
        ViewThatFits(in: .vertical) {
            ForEach(grows ? [Array(items.indices)] : Self.arrangements(of: items.count, requiringOne: requiresBlock),
                    id: \.self) { shown in
                VStack(alignment: .leading, spacing: 0) {
                    header().layoutPriority(Double(shown.count + 1))
                    ForEach(shown.indices, id: \.self) { position in
                        if position > 0 || Header.self != EmptyView.self { Spacer(minLength: 8) }
                        // Earlier blocks are offered room first, and the spacers only what's left over.
                        item(items[shown[position]]).layoutPriority(Double(shown.count - position))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    /// The blocks to try showing, in order: as many from the top as fit, then each later one alone,
    /// then none.
    private static func arrangements(of count: Int, requiringOne: Bool) -> [[Int]] {
        stride(from: count, through: 1, by: -1).map { Array(0..<$0) } + (1..<max(count, 1)).map { [$0] }
            + (requiringOne ? [] : [[]])
    }

    private func columns(_ columns: [[ChannelWidget.Block]]) -> some View {
        HStack(alignment: .top, spacing: 16) {
            ForEach(columns.indices, id: \.self) { column in
                ChannelWidgetStack<EmptyView, Action>(blocks: columns[column], date: date, prominent: false,
                                                      lead: lead, images: images, buttons: buttons) { EmptyView() }
            }
        }
    }

    @ViewBuilder
    private func item(_ item: Item) -> some View {
        switch item {
        case .block(.list(let list)):
            ChannelWidgetList(list: list, date: date)
        case .block(.columns(let blocks)) where grows && typeSize.isAccessibilitySize:
            // In the app, where there's no fixed height, columns too narrow to read stack instead.
            VStack(alignment: .leading, spacing: 16) {
                ForEach(blocks.indices, id: \.self) { column in
                    ChannelWidgetStack<EmptyView, Action>(blocks: blocks[column], date: date, prominent: false,
                                                          lead: lead, images: images, buttons: buttons) { EmptyView() }
                }
            }
        case .block(.columns(let blocks)) where grows:
            columns(blocks)
        case .block(.columns(let blocks)):
            ZStack(alignment: .topLeading) {
                ChannelWidgetShortest(sharing: blocks.count) {
                    ForEach(blocks.indices, id: \.self) { column in
                        ChannelWidgetStack<EmptyView, Action>(blocks: Array(blocks[column].prefix(1)), date: date,
                                                              prominent: false, lead: lead, images: images,
                                                              buttons: buttons) { EmptyView() }
                    }
                }
                .hidden()
                columns(blocks).frame(minHeight: 0, idealHeight: 0)
            }
        case .block(.image(let image)):
            ChannelWidgetPicture(image: image, images: images)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .block(let block):
            ChannelWidgetBlock(block: block, date: date, prominent: prominent, leads: block == lead, buttons: buttons)
        case .closing(let note, let button):
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    ChannelWidgetText(text: note).fixedSize()
                    Spacer(minLength: 0)
                    ChannelWidgetButton(button: button, buttons: buttons).fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    ChannelWidgetText(text: note)
                    ChannelWidgetButton(button: button, buttons: buttons)
                }
            }
        }
    }
}

private struct ChannelWidgetHeader<Mark: View>: View {
    let title: String
    let tint: Color
    let staleSince: Date?
    let mark: (CGFloat) -> Mark
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.self) private var environment

    var body: some View {
        HStack(spacing: 6) {
            // One color would flatten the avatar to a blank square, so the title carries the channel.
            if renderingMode != .accented {
                ChannelWidgetMark(mark: mark)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            // At accessibility sizes the mark alone names the channel, leaving the room to the blocks.
            if staleSince == nil, !typeSize.isAccessibilitySize {
                Text(title).foregroundStyle(tint.widgetTitle(in: environment))
                    .fixedSize(horizontal: false, vertical: true)
            } else if staleSince != nil {
                ViewThatFits(in: .horizontal) {
                    Text("May be out of date")
                    Text("Out of date")
                }
                .foregroundStyle(.secondary)
            }
        }
        .font(.footnote.weight(.semibold))
        .widgetAccentable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityAddTraits(.isHeader)
    }

    private var spokenLabel: Text {
        guard let staleSince else { return Text(title) }
        return Text("\(title), may be out of date. Last update \(staleSince, format: .dateTime.hour().minute())")
    }
}

private struct ChannelWidgetMark<Mark: View>: View {
    let mark: (CGFloat) -> Mark
    @ScaledMetric(relativeTo: .footnote) private var size: CGFloat = 16

    var body: some View {
        mark(size)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct ChannelWidgetBlock<Action: View>: View {
    let block: ChannelWidget.Block
    let date: Date
    let prominent: Bool
    /// The widget's first figure, which can stand without its label.
    let leads: Bool
    let buttons: ChannelWidgetButtons<Action>

    var body: some View {
        switch block {
        case .text(let text):
            ChannelWidgetText(text: text)
        case .value(let value, let label):
            ChannelWidgetValue(value: value, label: label, prominent: prominent, leads: leads)
        case .countdown(let countdown):
            ChannelWidgetCountdown(countdown: countdown, date: date, leads: leads)
        case .progress(let progress):
            ChannelWidgetProgress(progress: progress)
        case .button(let button):
            ChannelWidgetButton(button: button, buttons: buttons)
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .list, .columns, .image:
            EmptyView()
        }
    }
}

private struct ChannelWidgetText: View {
    let text: String

    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A label under a figure, wrapping to the figure's width rather than widening the block.
private struct ChannelWidgetLabel: View {
    let text: String

    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 0, idealWidth: 0, alignment: .leading)
    }
}

/// A big figure with its label under it. Its numeral stops growing at the largest standard size, since
/// it's already display text, while in the app a unit scales with the label. The figure fits its width
/// or drops whole. When there's no room for the label, the widget's lead figure drops its label first,
/// the way a list item's time does, though it's still spoken, and any other figure drops whole, since a
/// bare number says nothing.
private struct ChannelWidgetFigure<Figure: View>: View {
    let label: String?
    let spokenLabel: String
    let leads: Bool
    @ViewBuilder let figure: () -> Figure
    @Environment(\.channelWidgetGrows) private var grows

    var body: some View {
        if grows {
            labeled
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenLabel)
        } else {
            fitted
        }
    }

    private var fitted: some View {
        ViewThatFits(in: .horizontal) {
            ZStack(alignment: .topLeading) {
                if leads { number.hidden() } else { labeled.hidden() }
                ViewThatFits(in: .vertical) {
                    labeled
                    if leads { number }
                }
                .frame(minHeight: 0, idealHeight: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenLabel)
            ChannelWidgetTooWide()
        }
    }

    private var labeled: some View {
        VStack(alignment: .leading, spacing: 0) {
            number
            if let label { ChannelWidgetLabel(text: label) }
        }
    }

    private var number: some View {
        // On the Home Screen the whole figure stops growing, so a long countdown still fits a small widget.
        figure().fixedSize().dynamicTypeSize(grows ? ...DynamicTypeSize.accessibility5 : ...DynamicTypeSize.xxxLarge)
    }
}

private struct ChannelWidgetValue: View {
    let value: String
    let label: String?
    let prominent: Bool
    let leads: Bool

    var body: some View {
        ChannelWidgetFigure(label: label, spokenLabel: label.map { "\(value), \($0)" } ?? value, leads: leads) {
            Text(value)
                .font(prominent ? .largeTitle.bold() : .title.bold())
                .fontDesign(.rounded)
                .monospacedDigit()
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }
}

private struct ChannelWidgetCountdown: View {
    let countdown: ChannelWidget.Countdown
    let date: Date
    let leads: Bool
    @Environment(\.calendar) private var calendar

    var body: some View {
        if let remaining = countdown.remaining(at: date, calendar: calendar) {
            ChannelWidgetFigure(label: countdown.label, spokenLabel: spokenLabel(remaining), leads: leads) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    switch remaining {
                    case .days(let days):
                        Text(days, format: .number).font(.largeTitle.bold()).fontDesign(.rounded).monospacedDigit()
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        Text(days == 1 ? "day" : "days").font(.headline)
                    case .today:
                        Text("Today").font(.largeTitle.bold()).fontDesign(.rounded)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                }
            }
        }
    }

    private func spokenLabel(_ remaining: ChannelWidget.Countdown.Remaining) -> String {
        switch remaining {
        case .days(let days): "\(days == 1 ? "1 day" : "\(days) days") \(countdown.label)"
        case .today: "Today, \(countdown.label)"
        }
    }
}

private struct ChannelWidgetProgress: View {
    let progress: ChannelWidget.Progress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(progress.label).font(.footnote.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text("\(progress.done, format: .number) of \(progress.total, format: .number)")
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    .fixedSize()
            }
            ProgressView(value: progress.done, total: progress.total)
                .progressViewStyle(.linear)
                .widgetAccentable()
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ChannelWidgetList: View {
    let list: ChannelWidget.List
    let date: Date
    @Environment(\.calendar) private var calendar
    @Environment(\.channelWidgetGrows) private var grows

    var body: some View {
        let shown = list.shown(at: date, calendar: calendar)
        if grows {
            content(heading: shown.heading, items: shown.items, showsTimes: list.isTimed, spokenHeading: nil)
        } else if shown.items.isEmpty {
            content(heading: shown.heading, items: [], showsTimes: false, spokenHeading: nil)
        } else {
            // Its first item holds its place like any block, so later blocks drop first, and its heading,
            // its times and more items take whatever room is left. The heading and times drop first.
            ZStack(alignment: .topLeading) {
                content(heading: nil, items: [shown.items[0]], showsTimes: false, spokenHeading: nil).hidden()
                ViewThatFits(in: .vertical) {
                    ForEach(Self.layouts(count: shown.items.count, timed: list.isTimed), id: \.self) { layout in
                        content(heading: layout.showsHeading ? shown.heading : nil,
                                items: Array(shown.items.prefix(layout.count)), showsTimes: layout.showsTimes,
                                spokenHeading: layout.showsHeading ? nil : shown.heading)
                    }
                }
                .frame(minHeight: 0, idealHeight: 0)
            }
        }
    }

    private struct Layout: Hashable {
        let count: Int
        let showsTimes: Bool
        var showsHeading = true
    }

    private static func layouts(count: Int, timed: Bool) -> [Layout] {
        let counts = (1...count).reversed()
        return (timed ? counts.map { Layout(count: $0, showsTimes: true) } : [])
            + counts.map { Layout(count: $0, showsTimes: false) }
            + counts.map { Layout(count: $0, showsTimes: false, showsHeading: false) }
    }

    /// `spokenHeading` is a heading with no room to show, which its first item says instead.
    private func content(heading: String?, items: [ChannelWidget.List.Item], showsTimes: Bool,
                         spokenHeading: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let heading {
                Text(heading).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if items.isEmpty {
                Text("Nothing else planned").font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(items.indices, id: \.self) { index in
                ChannelWidgetListItem(item: items[index], showsTime: showsTimes,
                                      spokenHeading: index == 0 ? spokenHeading : nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChannelWidgetListItem: View {
    let item: ChannelWidget.List.Item
    let showsTime: Bool
    let spokenHeading: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.title).font(.footnote.weight(.medium))
            if showsTime, let time {
                time.font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 9)
        .overlay(alignment: .leading) {
            Capsule().fill(.tint).frame(width: 3).widgetAccentable()
        }
        .accessibilityElement(children: .ignore)
        // Its time and its list's heading are spoken even when there's no room to show them.
        .accessibilityLabel(spokenLabel)
    }

    private var spokenLabel: Text {
        let label = time.map { Text("\(item.title), \($0)") } ?? Text(item.title)
        return spokenHeading.map { Text("\($0): \(label)") } ?? label
    }

    private var time: Text? {
        guard let start = item.start else { return nil }
        guard let end = item.end else { return Text(start, format: .dateTime.hour().minute()) }
        return Text(start..<end, format: .interval.hour().minute())
    }
}

/// Stands in for a block too wide to show whole. It's measured taller than any widget, so the block counts
/// as not fitting and the blocks around it are arranged without it.
private struct ChannelWidgetTooWide: View {
    var body: some View {
        Color.clear.frame(width: 0, height: 0).frame(idealHeight: 10_000)
    }
}

/// What the caller gives each button: how its last tap went, and the action that sends it.
struct ChannelWidgetButtons<Action: View> {
    let tint: Color
    let tap: (ChannelWidget.Button) -> ChannelWidget.Button.Tap.State
    let action: (ChannelWidget.Button) -> Action
}

/// A button that sends, drawn as a toggle so the system turns it to ✓ Sent the moment it's tapped, the
/// way the app shows a send at once. Once the widget redraws, Sent stays for a few seconds after the server
/// takes the message, or turns to Not sent in gray while the message waits for the app to send it. Neither
/// is a control, so only a tap on the lead's title sends, and a tap on either opens the channel.
private struct ChannelWidgetButton<Action: View>: View {
    let button: ChannelWidget.Button
    let buttons: ChannelWidgetButtons<Action>
    @Environment(\.channelWidgetGrows) private var grows

    var body: some View {
        if grows {
            capsule.fixedSize(horizontal: false, vertical: true)
        } else {
            // Its whole title or nothing, like every block.
            ViewThatFits(in: .horizontal) {
                capsule.fixedSize()
                ChannelWidgetTooWide()
            }
        }
    }

    @ViewBuilder private var capsule: some View {
        switch buttons.tap(button) {
        case .ready:
            buttons.action(button)
                .buttonStyle(ChannelWidgetCapsuleStyle(tint: buttons.tint))
                .toggleStyle(ChannelWidgetSendStyle(title: button.title, tint: buttons.tint))
                // Sending isn't on or off, so VoiceOver hears a button.
                .accessibilityRemoveTraits(.isToggle)
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(Text(verbatim: ""))
        case .sent:
            status("Sent", symbol: "checkmark", spoken: "sent", tint: buttons.tint)
        case .notSent:
            status("Not sent", symbol: "exclamationmark.circle", spoken: "not sent", tint: .gray)
        }
    }

    private func status(_ title: LocalizedStringKey, symbol: String, spoken: LocalizedStringKey,
                        tint: Color) -> some View {
        ChannelWidgetSentLabel(title: title, symbol: symbol)
            .modifier(ChannelWidgetCapsule(tint: tint))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(button.title), \(Text(spoken))"))
    }
}

/// ✓ Sent or Not sent, as the capsule's label.
private struct ChannelWidgetSentLabel: View {
    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(title)
        }
    }
}

/// A widget button's toggle: the lead's title when off, and ✓ Sent as the system flips it on, the same as
/// the Sent capsule the widget redraws with.
private struct ChannelWidgetSendStyle: ToggleStyle {
    let title: String
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            if configuration.isOn {
                ChannelWidgetSentLabel(title: "Sent", symbol: "checkmark")
            } else {
                configuration.label
            }
        }
        .buttonStyle(ChannelWidgetCapsuleStyle(tint: tint))
        .accessibilityLabel(configuration.isOn ? Text("\(title), sent") : Text(title))
    }
}

private struct ChannelWidgetCapsuleStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(ChannelWidgetCapsule(tint: tint))
    }
}

/// A button's capsule, filled with its tint as the bordered style fills it, and labeled in the tint where
/// that reads at 4.5:1 on the fill.
package struct ChannelWidgetCapsule: ViewModifier {
    let tint: Color
    @Environment(\.self) private var environment

    package func body(content: Content) -> some View {
        content
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Self.ink(tint, in: environment))
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(Self.fill(tint), in: Capsule())
            .widgetAccentable()
    }

    package static func fill(_ tint: Color) -> Color { tint.opacity(0.25) }

    package static func ink(_ tint: Color, in environment: EnvironmentValues) -> Color {
        let fill = fill(tint).resolve(in: environment)
        let surfaces = ChannelWidgetSurface.all(in: environment.colorScheme, inApp: environment.channelWidgetGrows)
        return tint.readable(on: surfaces.map(fill.over), in: environment)
    }
}

/// What a widget can sit on in each appearance: black or the system's dark gray in Dark, and white or its
/// grouped gray in Light, since the Home Screen and the app's preview differ. In the app it sits on a card
/// or a popover's glass, which can be lighter in Dark and darker in Light, up to the system's third gray.
package enum ChannelWidgetSurface {
    package static func all(in scheme: ColorScheme, inApp: Bool = false) -> [Color.Resolved] {
        switch (scheme, inApp) {
        case (.dark, false): [.init(red: 0, green: 0, blue: 0), .init(red: 0.11, green: 0.11, blue: 0.118)]
        case (.dark, true): [.init(red: 0, green: 0, blue: 0), .init(red: 0.282, green: 0.282, blue: 0.29)]
        case (_, false): [.init(red: 1, green: 1, blue: 1), .init(red: 0.949, green: 0.949, blue: 0.969)]
        case (_, true): [.init(red: 1, green: 1, blue: 1), .init(red: 0.82, green: 0.82, blue: 0.839)]
        }
    }
}

extension Color {
    /// A widget's title in this tint, which reads at 4.5:1 on whatever the widget sits on.
    package func widgetTitle(in environment: EnvironmentValues) -> Color {
        readable(on: ChannelWidgetSurface.all(in: environment.colorScheme), in: environment)
    }

    /// This color, moved toward the primary text color only as far as it takes to read at 4.5:1 on each
    /// of `backgrounds`, so a tint keeps as much of itself as it can.
    package func readable(on backgrounds: [Color.Resolved], in environment: EnvironmentValues) -> Color {
        for step in 0...100 {
            let candidate = step == 0 ? self : mix(with: .primary, by: Double(step) / 100)
            let resolved = candidate.resolve(in: environment)
            if backgrounds.allSatisfy({ resolved.contrast(with: $0) >= 4.5 }) { return candidate }
        }
        return .primary
    }
}

extension Color.Resolved {
    /// WCAG's contrast ratio with `other`.
    package func contrast(with other: Color.Resolved) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// This color, partly see-through, as it looks over `surface`.
    package func over(_ surface: Color.Resolved) -> Color.Resolved {
        .init(red: red * opacity + surface.red * (1 - opacity), green: green * opacity + surface.green * (1 - opacity),
              blue: blue * opacity + surface.blue * (1 - opacity))
    }

    private var luminance: Double {
        0.2126 * Double(linearRed) + 0.7152 * Double(linearGreen) + 0.0722 * Double(linearBlue)
    }
}

private struct ChannelWidgetPicture: View {
    let image: ChannelWidget.Image
    let images: [String: CGImage]
    @Environment(\.channelWidgetGrows) private var grows

    var body: some View {
        if let picture = images[image.path], grows {
            // In the app the whole picture shows, at its own shape.
            Image(picture, scale: 1, label: Text(image.label)).resizable().scaledToFit()
        } else if let picture = images[image.path] {
            Image(picture, scale: 1, label: Text(image.label))
                .resizable()
                .widgetAccentedRenderingMode(.desaturated)
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        } else {
            Rectangle().fill(.quaternary)
                .overlay { Image(systemName: "photo").font(.title2).foregroundStyle(.secondary) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(image.label)
        }
    }
}

extension ChannelWidget.Tint {
    package var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .mint: .mint
        case .teal: .teal
        case .cyan: .cyan
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .brown: .brown
        case .gray: .gray
        }
    }
}

extension ChannelWidget.Block {
    /// Its values and countdowns, in the lead's order.
    var figures: [ChannelWidget.Block] {
        switch self {
        case .value, .countdown: [self]
        case .columns(let columns): columns.flatMap { $0.flatMap(\.figures) }
        default: []
        }
    }
    var isPicture: Bool { if case .image = self { true } else { false } }
    var isValue: Bool { if case .value = self { true } else { false } }
}

private extension [ChannelWidget.Block] {
    var isPicture: Bool { count == 1 && self[0].isPicture }
}
