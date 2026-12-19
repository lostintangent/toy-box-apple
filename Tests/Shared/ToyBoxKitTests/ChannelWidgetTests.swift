import Foundation
import Testing
import ToyBoxKit

struct ChannelWidgetTests {
    /// Aulani's clock, where Holiday's lead wrote its times.
    let hawaii: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Pacific/Honolulu")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    @Test func designersThreeWidgetsAreValid() throws {
        let holiday = try fixture("Holiday")
        #expect(holiday.tint == .green)
        guard case .columns(let columns) = holiday.medium.first, case .progress(let progress) = columns[0][1] else {
            Issue.record("Holiday's medium starts with its countdown and progress column")
            return
        }
        #expect(progress == .init(done: 6, total: 10, label: "Days at Aulani") && progress.fraction == 0.6)

        let shipping = try fixture("Shipping")
        #expect(shipping.small[1] == .value("0.1.79", label: nil))
        #expect(shipping.medium.last == .button(.init(title: "Ship 0.1.79", send: "Ship iPhone 0.1.79 to TestFlight")))

        let shearwater = try fixture("Shearwater")
        guard case .image(let image) = shearwater.small.first else {
            Issue.record("Shearwater's small is its specimen")
            return
        }
        #expect(image.url(relativeTo: URL(string: "http://mac-mini:3100/api/serve/abc/Shearwater.widget")!)?.absoluteString
                    == "http://mac-mini:3100/api/serve/abc/Specimen.png")
        #expect(ChannelWidget.Image(path: "art/Today's specimen.png", label: "Specimen")
                    .url(relativeTo: URL(string: "http://mac-mini:3100/api/serve/abc/Shearwater.widget")!)?.absoluteString
                    == "http://mac-mini:3100/api/serve/abc/art/Today's%20specimen.png")
    }

    @Test(arguments: [
        ("{ \"tint\": \"green\", ", "This isn't valid JSON"),
        (#"{ "small": [{ "text": "Hi" }] }"#, #"Add a "medium"."#),
        (#"{ "title": "Holiday", "small": [{ "text": "Hi" }], "medium": [{ "text": "Hi" }] }"#,
         #"Leave out "title". The widget is named by its artifact's title, which you give it when you share it."#),
        (#"{ "asOf": "2026-12-18T11:50:00-10:00", "small": [{ "text": "Hi" }], "medium": [{ "text": "Hi" }] }"#,
         #"Leave out "asOf". The phone shows by itself when a widget may be out of date."#),
        (#"{ "tint": "forest", "small": [{ "text": "Hi" }], "medium": [{ "text": "Hi" }] }"#,
         #"tint: "tint" is one of red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray."#),
        (widget(small: #"{ "value": "6", "lable": "styles" }"#),
         #"small[0]: "lable" isn't part of a value block, which takes "value" and "label"."#),
        (widget(small: #"{ "text": "Hi", "value": "6" }"#),
         #"small[0]: A block is one kind, but this has both "text" and "value". Make them two blocks."#),
        (widget(small: #"{ "label": "to Christmas" }"#),
         "small[0]: Start each block with its kind: text, value, countdown, progress, list, columns, button or image."),
        (widget(small: #"{ "countdown": "2026-12-25", "label": "to Christmas" }"#),
         #"small[0].countdown: Give "countdown" a full date and time with its offset, like "2026-12-25T09:00:00-08:00", so every time zone agrees."#),
        (widget(small: #"{ "countdown": "2026-12-25T00:00:00-10:00" }"#), #"small[0]: Add a "label"."#),
        (widget(small: #"{ "value": 6 }"#), #"small[0].value: Write the value as a string, like "6" or "0.1.79"."#),
        (widget(small: #"{ "progress": 11, "total": 10, "label": "Days" }"#),
         #"small[0].progress: "progress" is how much is done, from 0 to its "total"."#),
        (widget(small: #"{ "columns": [[{ "text": "a" }], [{ "text": "b" }]] }"#),
         "small[0]: A small widget has no room for columns, so stack its blocks instead."),
        (widget(medium: #"{ "columns": [[{ "text": "a" }]] }"#),
         #"medium[0].columns: "columns" lists 2 or 3 columns, each a list of blocks."#),
        (widget(small: #"{ "image": "specimen.png", "label": "Specimen" }, { "text": "Hi" }"#),
         "small[0]: An image fills the widget or its column by itself, so give it a column of its own."),
        (widget(small: #"{ "image": "../secrets.png", "label": "Specimen" }"#),
         #"small[0].image: "image" is the path of a PNG or JPEG beside the widget's own file, like "specimen.png"."#),
        (widget(small: #"{ "list": [{ "title": "Diamond Head", "start": "2026-12-18T12:00:00-10:00" }, { "title": "Pack" }] }"#),
         #"small[0].list[1].start: Give every item in a list a "start", or none of them, since a list with times is a day's plan."#),
        (widget(small: #"{ "list": [{ "title": "Dinner", "start": "2026-12-18T19:00:00-10:00", "end": "2026-12-18T18:00:00-10:00" }] }"#),
         #"small[0].list[0].end: An item's "end" comes after its "start"."#),
        (widget(small: #"{ "list": [{ "title": "Dinner", "start": "2026-12-18T19:00:00-10:00" }], "title": "Today" }"#),
         #"small[0].title: A list with times is headed by its day, like Today or Tomorrow, so leave out its "title"."#),
        (widget(medium: #"{ "button": "Ship", "send": "Ship it" }, { "button": "Hold", "send": "Hold it" }"#),
         "medium: A widget has room for one button in each size."),
    ])
    func theFirstProblemSaysWhereItIsAndHowToFixIt(file: String, problem: String) {
        let error = #expect(throws: ChannelWidget.Problem.self) { try ChannelWidget(validating: Data(file.utf8)) }
        #expect(error?.description.hasPrefix(problem) == true, "\(String(describing: error))")
    }

    @Test func aDaysListDropsEachItemAsItEndsThenRollsOverToTheNextDay() throws {
        guard case .list(let list) = try fixture("Holiday").small[1] else {
            Issue.record("Holiday's small ends with its list")
            return
        }
        func shown(_ time: String) -> (String?, [String]) {
            let shown = list.shown(at: date(time), calendar: hawaii)
            return (shown.heading, shown.items.map(\.title))
        }
        #expect(shown("2026-12-18T11:50:00-10:00") == ("Today", ["Diamond Head", "ʻAMAʻAMA dinner"]))
        #expect(shown("2026-12-18T13:59:00-10:00") == ("Today", ["Diamond Head", "ʻAMAʻAMA dinner"]),
                "An item stays until its end")
        #expect(shown("2026-12-18T14:00:00-10:00") == ("Today", ["ʻAMAʻAMA dinner"]))
        #expect(shown("2026-12-18T19:00:00-10:00") == ("Tomorrow", ["Snorkel at Ko Olina", "Lūʻau"]),
                "An item without an end leaves at its start, and the last one rolls the list over")
        #expect(shown("2026-12-19T00:00:00-10:00") == ("Today", ["Snorkel at Ko Olina", "Lūʻau"]))
        #expect(shown("2026-12-19T17:30:00-10:00") == ("Today", []), "Then nothing else is planned")

        let later = ChannelWidget.List(items: [.init(title: "Fly home", start: date("2026-12-22T10:00:00-10:00"))])
        #expect(later.shown(at: date("2026-12-18T11:50:00-10:00"), calendar: hawaii).heading == "Tuesday")
        let untimed = ChannelWidget.List(title: "Still to do", items: [.init(title: "Order the turkey")])
        let shownUntimed = untimed.shown(at: .now, calendar: hawaii)
        #expect(shownUntimed.heading == "Still to do" && shownUntimed.items == untimed.items)
    }

    @Test func aCountdownReadsItsDaysThenTodayThenLeaves() {
        let christmas = ChannelWidget.Countdown(to: date("2026-12-25T00:00:00-10:00"), label: "to Christmas")
        #expect(christmas.remaining(at: date("2026-12-18T11:50:00-10:00"), calendar: hawaii) == .days(7))
        #expect(christmas.remaining(at: date("2026-12-24T23:59:00-10:00"), calendar: hawaii) == .days(1))
        #expect(christmas.remaining(at: date("2026-12-25T18:00:00-10:00"), calendar: hawaii) == .today)
        #expect(christmas.remaining(at: date("2026-12-26T00:00:00-10:00"), calendar: hawaii) == nil)
        var seattle = hawaii
        seattle.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        #expect(christmas.remaining(at: date("2026-12-18T13:50:00-08:00"), calendar: seattle) == .days(7),
                "Its offset keeps Christmas on the same day at home")
    }

    @Test func aWidgetChangesOnItsOwnOnlyAsTimedItemsLeaveAndAtMidnight() throws {
        let now = date("2026-12-18T11:50:00-10:00")
        let changes = try fixture("Holiday").changes(after: now, through: now.addingTimeInterval(36 * 3600), calendar: hawaii)
        #expect(changes == ["2026-12-18T14:00:00-10:00", "2026-12-18T19:00:00-10:00", "2026-12-19T00:00:00-10:00",
                            "2026-12-19T11:00:00-10:00", "2026-12-19T17:30:00-10:00"].map(date))
        #expect(try fixture("Shipping").changes(after: now, through: now.addingTimeInterval(36 * 3600), calendar: hawaii)
                    .isEmpty)
    }

    private func fixture(_ name: String) throws -> ChannelWidget {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "widget",
                                                 subdirectory: "Fixtures/Widgets"))
        return try ChannelWidget(validating: Data(contentsOf: url))
    }

    private func date(_ string: String) -> Date { try! Date(string, strategy: .iso8601) }
}

private func widget(small: String = #"{ "text": "Hi" }"#, medium: String = #"{ "text": "Hi" }"#) -> String {
    #"{ "small": [\#(small)], "medium": [\#(medium)] }"#
}
