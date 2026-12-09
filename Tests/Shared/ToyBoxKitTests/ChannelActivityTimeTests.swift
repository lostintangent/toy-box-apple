import ToyBoxKit
import Foundation
import Testing

struct ChannelActivityTimeTests {
    @Test func lastActivityFollowsMailDayBuckets() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 0, minute: 30)))
        func ago(days: Int, hour: Int) throws -> Date {
            let day = try #require(calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)))
            return try #require(calendar.date(byAdding: .hour, value: hour, to: day))
        }
        let cases: [(Date, ChannelActivityTime.Day)] = [
            (try ago(days: 0, hour: 0), .today),
            (now.addingTimeInterval(3600), .today),
            (try ago(days: 1, hour: 23), .yesterday),
            (try ago(days: 1, hour: 0), .yesterday),
            (try ago(days: 2, hour: 12), .weekday),
            (try ago(days: 6, hour: 0), .weekday),
            (try ago(days: 7, hour: 23), .older),
            (try ago(days: 400, hour: 9), .older),
        ]
        for (date, expected) in cases {
            #expect(ChannelActivityTime.day(of: date, now: now, calendar: calendar) == expected, "\(date)")
        }
        let yesterday = try ago(days: 1, hour: 9)
        #expect(ChannelActivityTime.label(for: yesterday, now: now, calendar: calendar) == "Yesterday")
        #expect(ChannelActivityTime.accessibilityLabel(for: now, now: now, calendar: calendar)
                .hasPrefix("Last activity today at "))
        #expect(ChannelActivityTime.spokenLabel(for: yesterday, now: now, calendar: calendar)
                .hasPrefix("yesterday at "))
    }

    @Test func aPinnedCalendarFormatsInItsOwnZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        func date(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }
        // Noon in UTC is 2 AM on October 23 in Kiritimati, 14 hours ahead.
        let now = try date("2026-10-22T12:00:00Z")
        func label(_ text: String) throws -> String {
            ChannelActivityTime.label(for: try date(text), now: now, calendar: calendar).replacing("\u{202F}", with: " ")
        }
        #expect(try label("2026-10-22T11:30:00Z") == "1:30 AM")
        #expect(try label("2026-10-19T11:30:00Z") == "Tuesday")
        #expect(try label("2026-10-01T11:30:00Z") == "10/2/26")
        #expect(ChannelActivityTime.spokenLabel(for: try date("2026-10-19T11:30:00Z"), now: now, calendar: calendar)
                .replacing("\u{202F}", with: " ") == "Tuesday at 1:30 AM")
        #expect(ChannelActivityTime.spokenLabel(for: try date("2026-10-01T11:30:00Z"), now: now, calendar: calendar)
                == "October 2, 2026")
    }
}
