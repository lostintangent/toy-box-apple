import Foundation

/// A routine's cron schedule in words. The server checks a routine's cron when it's saved, so this
/// matches only every hour, and every day, weekdays or particular weekdays at one time, never cron
/// in general, and keeps any other expression as written.
public struct RoutineSchedule: Sendable {
    private enum Plain: Sendable {
        case everyHour
        case at(days: String, hour: Int, minute: Int)
    }

    private let expression: String
    private let plain: Plain?

    public init(_ expression: String) {
        self.expression = expression
        plain = Self.plain(expression)
    }

    public func summary(locale: Locale = .current) -> String {
        switch plain {
        case nil: return expression
        case .everyHour: return "Every hour"
        case .at(let days, let hour, let minute):
            let time = Date(timeIntervalSince1970: TimeInterval(hour * 3600 + minute * 60))
            let format = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: .gmt)
            return "\(days) at \(time.formatted(format))"
        }
    }

    private static let aliases = [
        "@hourly": "0 * * * *", "@daily": "0 0 * * *", "@weekly": "0 0 * * 0", "@weekdays": "0 0 * * 1-5",
    ]
    private static let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
    private static let plurals = ["Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays"]

    /// Five fields, or six with a leading zero second, on any day of any month.
    private static func plain(_ expression: String) -> Plain? {
        var fields = (aliases[expression] ?? expression).split(whereSeparator: \.isWhitespace)
        if fields.count == 6, number(fields.removeFirst(), in: 0...0) == nil { return nil }
        guard fields.count == 5, isWildcard(fields[2]), isWildcard(fields[3]),
              let minute = number(fields[0], in: 0...59) else { return nil }
        let weekday = fields[4]
        if isWildcard(fields[1]) {
            return minute == 0 && isWildcard(weekday) ? .everyHour : nil
        }
        guard let hour = number(fields[1], in: 0...23) else { return nil }
        if isWildcard(weekday) { return .at(days: "Every day", hour: hour, minute: minute) }
        switch weekdays(weekday) {
        case Set(1...5): return .at(days: "Weekdays", hour: hour, minute: minute)
        case let days? where days.count == 1: return .at(days: plurals[days.first!], hour: hour, minute: minute)
        default: return nil
        }
    }

    private static func isWildcard(_ field: Substring) -> Bool { field == "*" || field == "?" }

    private static func number(_ field: Substring, in bounds: ClosedRange<Int>) -> Int? {
        guard field.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(field), bounds.contains(value) else {
            return nil
        }
        return value
    }

    /// A list of days and ranges of days, by number or name, with 7 as Sunday.
    private static func weekdays(_ field: Substring) -> Set<Int>? {
        var result = Set<Int>()
        for piece in field.split(separator: ",", omittingEmptySubsequences: false) {
            let ends = piece.split(separator: "-", omittingEmptySubsequences: false)
                .map { number($0, in: 0...7) ?? days.firstIndex(of: $0.lowercased()) }
            guard ends.count <= 2, let first = ends[0], let last = ends[ends.count - 1], first <= last else {
                return nil
            }
            result.formUnion((first...last).map { $0 % 7 })
        }
        return result
    }
}
