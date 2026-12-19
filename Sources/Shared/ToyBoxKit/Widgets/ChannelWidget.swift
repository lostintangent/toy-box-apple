import Foundation

/// A channel's widget: a `.widget` file its lead writes, which the phone draws natively on the Home
/// Screen and in the channel's artifacts, named by the artifact's title. It lists a few blocks for each
/// size from a fixed set. It never sets a font, size or color beyond one tint, so it follows the person's text
/// size, appearance and VoiceOver. Its times are full dates with their offsets, and the phone works
/// out what they show at any moment, so a countdown ticks and a day's list moves on with no model turn.
public struct ChannelWidget: Equatable, Sendable {
    public static let fileExtension = "widget"
    /// The Home Screen widget that shows one.
    public static let kind = "ToyBoxChannelWidget"

    /// The one color its header, list marks, progress and button take. Nil takes the app's accent.
    public var tint: Tint?
    public var small: [Block]
    public var medium: [Block]

    public enum Size: String, CaseIterable, Sendable {
        case small, medium
    }

    public enum Tint: String, CaseIterable, Sendable {
        case red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray
    }

    public enum Block: Equatable, Sendable {
        /// A line or two of secondary text.
        case text(String)
        /// A number or short word, shown large, with an optional label under it.
        case value(String, label: String?)
        case countdown(Countdown)
        case progress(Progress)
        case list(List)
        /// Two or three columns side by side, each stacking its own blocks. Only a medium has room.
        case columns([[Block]])
        /// Sends a set message to the channel, as the person, the moment it's tapped.
        case button(Button)
        case image(Image)
    }

    public init(tint: Tint? = nil, small: [Block], medium: [Block]) {
        self.tint = tint
        self.small = small
        self.medium = medium
    }

    public func blocks(for size: Size) -> [Block] {
        switch size {
        case .small: small
        case .medium: medium
        }
    }

    /// Every image it draws, in either size, once each.
    public var images: [Image] {
        var seen: Set<String> = []
        return (small + medium).flatMap(\.flattened).compactMap { block in
            guard case .image(let image) = block, seen.insert(image.path).inserted else { return nil }
            return image
        }
    }

    /// The moments after `date`, through `end`, when what it shows changes by itself: each timed item
    /// leaving its list, and each midnight, when a countdown and a day's heading move on. A widget with
    /// neither never changes on its own.
    public func changes(after date: Date, through end: Date, calendar: Calendar) -> [Date] {
        var moments: Set<Date> = []
        var turnsAtMidnight = false
        for block in (small + medium).flatMap(\.flattened) {
            switch block {
            case .countdown:
                turnsAtMidnight = true
            case .list(let list) where list.isTimed:
                turnsAtMidnight = true
                moments.formUnion(list.items.compactMap(\.leaves))
            default:
                break
            }
        }
        if turnsAtMidnight {
            var midnight = calendar.startOfDay(for: date)
            while let next = calendar.date(byAdding: .day, value: 1, to: midnight), next <= end {
                moments.insert(next)
                midnight = next
            }
        }
        return moments.filter { $0 > date && $0 <= end }.sorted()
    }
}

extension ChannelWidget.Block {
    /// The block, or a column's blocks in place of their columns.
    var flattened: [ChannelWidget.Block] {
        if case .columns(let columns) = self { columns.flatMap { $0.flatMap(\.flattened) } } else { [self] }
    }
}

extension ChannelWidget {
    public struct Countdown: Equatable, Sendable {
        public var to: Date
        public var label: String

        public init(to: Date, label: String) {
            self.to = to
            self.label = label
        }

        public enum Remaining: Equatable, Sendable {
            /// Whole days until its day, one or more.
            case days(Int)
            case today
        }

        /// What it reads at `date` on the phone's calendar: the days left until its day, then Today on
        /// the day itself, and nil once that day is over, when it leaves the widget.
        public func remaining(at date: Date, calendar: Calendar) -> Remaining? {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                               to: calendar.startOfDay(for: to)).day ?? 0
            return days > 0 ? .days(days) : days == 0 ? .today : nil
        }
    }

    public struct Progress: Equatable, Sendable {
        public var done: Double
        public var total: Double
        public var label: String

        public init(done: Double, total: Double, label: String) {
            self.done = done
            self.total = total
            self.label = label
        }

        public var fraction: Double { done / total }
    }

    /// A list of items in the lead's order, or a day's items when they have times.
    public struct List: Equatable, Sendable {
        /// Only a list without times has one. A list with times is headed by its day.
        public var title: String?
        public var items: [Item]

        public init(title: String? = nil, items: [Item]) {
            self.title = title
            self.items = items
        }

        public struct Item: Equatable, Sendable {
            public var title: String
            public var start: Date?
            /// When it ends, so it stays on its list until then. Nil leaves at its start.
            public var end: Date?

            public init(title: String, start: Date? = nil, end: Date? = nil) {
                self.title = title
                self.start = start
                self.end = end
            }

            /// When it leaves a list with times.
            var leaves: Date? { end ?? start }
        }

        /// What a list shows at a moment.
        public struct Shown: Equatable, Sendable {
            /// The list's title, or for one with times, its items' day: Today, Tomorrow or the weekday.
            public var heading: String?
            /// Empty once nothing else is planned.
            public var items: [Item]
        }

        /// Every item has a time, or none does.
        public var isTimed: Bool { items.first?.start != nil }

        /// Without times, the whole list under its title. With them, the items of the first day that
        /// still has some, in time order, which rolls over to the next day once the last has passed. An
        /// item that started before `date` belongs to today.
        public func shown(at date: Date, calendar: Calendar) -> Shown {
            guard isTimed else { return Shown(heading: title, items: items) }
            let left = items.filter { ($0.leaves ?? date) > date }
                .sorted { ($0.start ?? date) < ($1.start ?? date) }
            let day = { (item: Item) in calendar.startOfDay(for: max(item.start ?? date, date)) }
            let shownDay = left.first.map(day) ?? calendar.startOfDay(for: date)
            return Shown(heading: Self.heading(for: shownDay, at: date, calendar: calendar),
                         items: left.filter { day($0) == shownDay })
        }

        private static func heading(for day: Date, at date: Date, calendar: Calendar) -> String {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: day).day ?? 0
            if days == 0 { return "Today" }
            if days == 1 { return "Tomorrow" }
            var style = days < 7 ? Date.FormatStyle().weekday(.wide)
                : Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
            style.calendar = calendar
            style.timeZone = calendar.timeZone
            style.locale = calendar.locale ?? .current
            return day.formatted(style)
        }
    }

    public struct Button: Equatable, Sendable {
        public var title: String
        /// The message it sends to the channel.
        public var send: String

        public init(title: String, send: String) {
            self.title = title
            self.send = send
        }
    }
}

extension ChannelWidget.Button {
    /// A widget button's last tap: the message it put in the outbox, and when the server took it.
    public struct Tap: Codable, Equatable, Sendable {
        public var message: UUID
        /// Nil while the message waits in the outbox for the app to send it.
        public var sentAt: Date?

        public init(message: UUID, sentAt: Date? = nil) {
            self.message = message
            self.sentAt = sentAt
        }

        public enum State: Equatable, Sendable {
            /// The button sends its message.
            case ready
            /// The server took it, which the button says until then.
            case sent(until: Date)
            /// The message waits in the outbox for the app to send it.
            case notSent
        }

        /// How long a button says it sent, from the server's answer, about as long as the system's own
        /// confirmations. The widget redraws a moment after that answer, so it shows for a little less.
        public static let sentFor: TimeInterval = 3

        /// What the button shows at `date`, while the outbox still holds its message or not. A waiting
        /// message that leaves the outbox unsent, as when the person deletes it in the app, leaves the
        /// button ready again, so it never stays Not sent.
        public func state(at date: Date, isWaiting: Bool) -> State {
            if let sentAt {
                let until = sentAt.addingTimeInterval(Self.sentFor)
                return date < until ? .sent(until: until) : .ready
            }
            return isWaiting ? .notSent : .ready
        }
    }
}

extension ChannelWidget {
    /// An image file beside the widget's own, drawn edge to edge in whatever holds it alone.
    public struct Image: Equatable, Sendable {
        /// Relative to the widget's own file.
        public var path: String
        /// What VoiceOver says for it.
        public var label: String

        public init(path: String, label: String) {
            self.path = path
            self.label = label
        }

        /// The image's address, beside the widget's own at `widget`.
        public func url(relativeTo widget: URL) -> URL? {
            path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
                .flatMap { URL(string: $0, relativeTo: widget)?.absoluteURL }
        }
    }
}
