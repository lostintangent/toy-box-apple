import ToyBoxKit
import Foundation
import Synchronization
import Testing
@testable import ToyBoxClient
import ToyBoxTesting

/// The channel list's inbox cards, opening, focusing their reply, folding and landing, and their
/// answers, from a choice or the channel's reply to the outbox taking it, with the choice rule as the
/// catalog has it, the channel's own draft and beats the test ends.
@Suite(.timeLimit(.minutes(1))) @MainActor
struct InboxCardsTests {
    let beats: CardBeats
    let draft = ComposerDraft(imageIsReadable: { _ in false })

    init() {
        beats = CardBeats()
    }

    @Test func aChoiceSendsAsWrittenOnceWhileItsRequestIsTheOneOpenOnItsOwnServer() async throws {
        let home = try await CardServer.start(waiting: [("a", 12)])
        defer { home.end() }
        let work = try await CardServer.start(waiting: [("a", 7)]) { post, _ in
            try CardServer.accepted(post, keepOpen: true)
        }
        defer { work.end() }
        var announcements: [String] = []
        let cards = cards { announcements.append($0) }
        let a = work.inbox("a")
        let composer = cards.composer(for: a, on: work.catalog)
        cards.open(a.target)
        draft.text = "Beside the desks"

        await cards.choose("Near the entrance", answering: 7, in: a, on: work.catalog)
        #expect(work.outbox.messages(in: "a", on: work.catalog.api.baseURL).map(\.request) == [7],
                "A choice answers its request")
        #expect(cards.addition == nil, "The card lets the reply go while it's still sending")
        #expect(announcements == ["Reply sent in a"] && beats.motions == [.open, .sent])
        #expect(work.catalog.unanswered(a.channel).isEmpty, "The request leaves once the outbox has its reply")

        // Taps already on their way as the card closed, while the server still lists the request.
        await cards.choose("Near the entrance", answering: 7, in: a, on: work.catalog)
        #expect(await composer.send { cards.takeReply(from: a) } == nil)
        #expect(await work.catalog.choose("Near the entrance", answering: 7, in: "a", if: { true }),
                "A host that takes every tap, like the Mac's Inbox page, finds the outbox answering it")
        #expect(work.outbox.messages(in: "a", on: work.catalog.api.baseURL).count == 1
                    && announcements == ["Reply sent in a"] && draft.text == "Beside the desks",
                "Once its card has sent, a choice or Send sends nothing more and leaves the draft as it was")

        try await eventually(observing: work.mock) { work.mock.pendingResponseCount == 1 }
        #expect(work.posts.map(\.content) == ["Near the entrance"], "A choice goes as written")
        #expect(home.posts.isEmpty && home.catalog.unanswered(home.inbox("a").channel).count == 1,
                "The other server's request still waits")
        work.mock.finishPendingResponses()
        try await eventually { work.outbox.messages(in: "a", on: work.catalog.api.baseURL).isEmpty }
    }

    @Test func withSeveralRequestsOpenAsTheCatalogHasItAChoiceJoinsTheReplyEachTimeItsTapped() async throws {
        let older = CardServer.message(11, in: "a", request: true, replies: ["Near the entrance", "By the window"])
        let server = try await CardServer.start(waiting: [("a", 12)], inbox: ["a": [older]])
        defer { server.end() }
        let cards = cards()
        // The card drew the inbox when only the older request was open.
        var drawn = server.inbox("a")
        drawn.channel.inbox = [older]
        cards.open(drawn.target)

        await cards.choose("Near the entrance", answering: 11, in: drawn, on: server.catalog)
        let first = try #require(cards.addition)
        #expect(first.target == drawn.target && first.words == "Near the entrance",
                "A reply answers both open requests, so the choice joins it")
        #expect(cards.isReplyFocused, "Its reply takes the keyboard to edit it")
        await cards.choose("Near the entrance", answering: 11, in: drawn, on: server.catalog)
        #expect(cards.addition != first, "The same choice tapped again still asks")
        #expect(cards.takeAddition(for: server.target("b")) == nil && cards.addition != nil,
                "Another card's field leaves it")
        #expect(cards.takeAddition(for: drawn.target) == "Near the entrance" && cards.addition == nil,
                "Its own field takes it once")
        #expect(beats.motions == [.open, .open])
        #expect(server.outbox.messages(in: "a", on: server.catalog.api.baseURL).isEmpty && server.posts.isEmpty)
    }

    @Test func aRequestTheOutboxIsStillAnsweringKeepsTheNextOnesChoiceJoiningTheReply() async throws {
        let older = CardServer.message(7, in: "a", request: true)
        let server = try await CardServer.start(waiting: [("a", 8)], inbox: ["a": [older]]) { post, _ in
            try CardServer.accepted(post, keepOpen: true)
        }
        defer { server.end() }
        let a = server.inbox("a")
        await server.outbox.send("Near the entrance", to: "a", on: server.catalog.api.baseURL, answering: 7)

        #expect(server.catalog.unanswered(a.channel).map(\.sequence) == [8], "The card shows only the newer request")
        #expect(!server.catalog.choiceSends(answering: 8, in: a.channel.id),
                "Until the server has the reply, both are open, so its choice joins the reply")
    }

    @Test func theReplyEditsTheChannelsDraftAndItsCardLandsOnceTheOutboxHasItWithTheWordsKeptUntilSaved() async throws {
        let older = CardServer.message(11, in: "a", request: true)
        let server = try await CardServer.start(waiting: [("a", 12)], inbox: ["a": [older]])
        defer { server.end() }
        var announcements: [String] = []
        let cards = cards { announcements.append($0) }
        let a = server.inbox("a")
        let composer = cards.composer(for: a, on: server.catalog)
        #expect(composer.draft === draft && cards.composer(for: a, on: server.catalog) === composer,
                "The field edits the channel's own draft, through one session")
        cards.open(a.target)

        draft.text = "  "
        #expect(await composer.send { cards.takeReply(from: a) } == nil)
        #expect(announcements.isEmpty && beats.motions == [.open], "Nothing to send lets go quietly")

        draft.text = "Beside the desks"
        var takes = 0
        await composer.send {
            takes += 1
            #expect(draft.text == "Beside the desks" && server.savedCount == 0,
                    "The card lands as the outbox takes the reply, before it's saved, with the words still in the draft")
            return cards.takeReply(from: a)
        }
        #expect(takes == 1 && beats.motions == [.open, .sent] && announcements == ["Reply sent in a"])
        #expect(draft.text.isEmpty, "The draft clears once the reply is saved")
        #expect(server.outbox.messages(in: "a", on: server.catalog.api.baseURL).map(\.request) == [12],
                "The reply answers through the newest open request")
        #expect(server.catalog.unanswered(a.channel).isEmpty, "So both requests leave")
        try await eventually(observing: server.mock) { server.posts.count == 1 }
        #expect(server.posts.map(\.content) == ["Beside the desks"] && server.posts.map(\.channel) == ["a"])
    }

    @Test func aReplyThatEndsNotSentWaitsInItsChannelWithoutAnotherWord() async throws {
        let server = try await CardServer.start(waiting: [("b", 7)]) { _, _ in
            MockResponse(status: 422, body: Data(#"{"error":"Reply rejected"}"#.utf8))
        }
        defer { server.end() }
        var announcements: [String] = []
        let cards = cards { announcements.append($0) }
        let b = server.inbox("b")
        let store = server.catalog.channel(id: "b")
        cards.open(b.target)
        await cards.choose("Near the entrance", answering: 7, in: b, on: server.catalog)

        try await eventually { store.sending.map(\.state) == [.notSent] }
        #expect(announcements == ["Reply sent in b"],
                "The card says nothing more, since the reply waits in its channel with Retry")
        #expect(server.catalog.unanswered(b.channel).map(\.sequence) == [7], "Its request waits where it was")
    }

    @Test func oneCardOpensAtATimeAndPuttingTheKeyboardAwayKeepsItOpenUntilItFolds() async throws {
        let server = try await CardServer.start(waiting: [("a", 12), ("b", 7)], channels: ["c"])
        defer { server.end() }
        let cards = cards()
        let (a, b, c) = (server.target("a"), server.target("b"), server.target("c"))
        #expect(cards.hiddenLines(order: [a, b, c]).isEmpty)

        cards.open(a)
        cards.open(b)
        #expect(cards.opened == b, "Opening a card folds any other")
        #expect(cards.hiddenLines(order: [a, b, c]) == [a, b], "It covers its own line and the one above")
        cards.fold(a)
        #expect(cards.opened == b, "Folding another card leaves it")

        cards.focusReply(b)
        cards.open(a)
        #expect(cards.opened == b && cards.isReplyFocused, "A card holds while its reply is focused")
        cards.lower()
        #expect(cards.opened == b && !cards.isReplyFocused && cards.landing == nil,
                "Putting the keyboard away leaves the card open over the list")
        cards.focusReply(b)
        cards.leave()
        #expect(cards.opened == nil && !cards.isReplyFocused && cards.folding == b,
                "Going somewhere from the list folds it, keyboard and all")
        #expect(beats.motions == [.open, .open, .open, .sent, .open, .open])
    }

    @Test func steppingBackPutsTheKeyboardAwayBeforeItFoldsAndLandsACardFromMessage() async throws {
        let server = try await CardServer.start(waiting: [("a", 12)], channels: ["c"])
        defer { server.end() }
        let cards = cards()
        let (a, c) = (server.target("a"), server.target("c"))
        cards.open(a)
        cards.focusReply(a)
        draft.text = "On it"

        cards.back()
        #expect(cards.opened == a && !cards.isReplyFocused && cards.landing == nil && cards.folding == nil,
                "Its name, a tap on the dimmed list or Escape puts the keyboard away first")
        cards.back()
        #expect(cards.opened == nil && cards.folding == a, "and the next one folds the card")
        #expect(draft.text == "On it", "Its words stay in the channel's draft through both")

        cards.open(c, messaging: true)
        cards.back()
        #expect(cards.opened == nil && !cards.isMessaging && cards.landing == c,
                "A card from Message lands back in its row in one step, as a send does")
        #expect(beats.motions == [.open, .open, .sent, .open, .open, .sent])
    }

    @Test func messageOpensAnyRowsCardForItsReplyAndPuttingTheKeyboardAwayFoldsItWithTheWordsKept() async throws {
        let server = try await CardServer.start(waiting: [("a", 12)], channels: ["c"])
        defer { server.end() }
        let cards = cards()
        let (a, c) = (server.target("a"), server.target("c"))
        cards.open(a)

        cards.open(c, messaging: true)
        #expect(cards.opened == c && cards.isReplyFocused && cards.isMessaging, "A quiet row's card opens for typing")
        cards.open(a, messaging: true)
        #expect(cards.opened == c, "Another row's Message waits until this one closes")
        draft.text = "Ship it"
        cards.lower()
        #expect(cards.opened == nil && !cards.isReplyFocused && !cards.isMessaging,
                "Putting the keyboard away closes it rather than leaving an empty card")
        #expect(draft.text == "Ship it", "Its words stay in the channel's draft")

        cards.open(a)
        cards.focusReply(a)
        cards.lower()
        #expect(cards.opened == a && !cards.isMessaging, "A card tapped open stays open as before")
    }

    @Test func puttingAwayTheKeyboardOfACardFromMessageLandsItInItsRowWithoutTheCheckUntilThatShrinkHasPlayed() async throws {
        let server = try await CardServer.start(waiting: [("b", 7)], channels: ["c"])
        defer { server.end() }
        let checks = CardChecks(animate: beats.animate, pause: beats.pause)
        let cards = cards(checks: checks)
        let (b, c) = (server.target("b"), server.target("c"))

        cards.open(c, messaging: true)
        cards.lower()
        #expect(cards.landing == c && cards.opened == nil, "A card from Message lands as its plain row")
        #expect(checks[c] == nil, "Nothing sent, so the row wears no check")
        beats.finish(.sent)
        #expect(cards.landing == nil)

        cards.open(c, messaging: true)
        cards.lower()
        cards.open(c, messaging: true)
        #expect(cards.landing == nil, "Opening it again before it lands ends that landing")
        cards.lower()
        beats.finish(.sent)
        #expect(cards.landing == c, "The first shrink ending leaves the newer one landing")
        beats.finish(.sent)
        #expect(cards.landing == nil)

        cards.open(c, messaging: true)
        cards.lower()
        cards.open(b, messaging: true)
        #expect(cards.landing == nil, "Another card opening ends the last one's landing, so only it holds the row")
    }

    @Test func openingAnotherCardOrGoingSomewhereFromTheListEndsALanding() async throws {
        let server = try await CardServer.start(waiting: [("a", 12)], channels: ["c"])
        defer { server.end() }
        let cards = cards(checks: CardChecks(animate: beats.animate, pause: beats.pause))
        let (a, c) = (server.target("a"), server.target("c"))

        cards.open(c, messaging: true)
        cards.lower()
        cards.open(a)
        #expect(cards.landing == nil && cards.opened == a, "Its copy would otherwise draw over the row that opened")

        cards.focusReply(a)
        cards.lower()
        cards.leave()
        #expect(cards.landing == nil && cards.opened == nil && cards.folding == a)

        cards.open(c, messaging: true)
        cards.lower()
        cards.leave()
        #expect(cards.landing == nil, "A card from Message has already folded, and its landing still ends")
    }

    @Test func readingInACardTakesItsMessagesAtOnceAndOnlyAReadThroughPlaysTheCardsMotion() async throws {
        let messages = [CardServer.message(4, in: "c"), CardServer.message(5, in: "c")]
        let server = try await CardServer.start(channels: ["c"], inbox: ["c": messages])
        defer { server.end() }
        let cards = cards()
        let c = server.target("c")
        cards.open(c)

        cards.read(through: 4, in: server.inbox("c"), on: server.catalog)
        #expect(server.inbox("c").channel.inbox.count == 1 && cards.opened == c && cards.folding == nil
                    && beats.motions == [.open],
                "A card with something left stays open, and resizes as a read from elsewhere would")
        cards.read(through: 5, in: server.inbox("c"), on: server.catalog)
        #expect(server.inbox("c").channel.inbox.isEmpty && beats.motions == [.open, .open],
                "Otherwise the emptied card would jump before it folds")
        #expect(cards.opened == nil && cards.folding == c, "Read through, it folds in that same motion, as a tap does")
        beats.finish(.open)
        #expect(cards.folding == c, "Its row holds until the fold has played")
        beats.finish(.open)
        #expect(cards.folding == nil)
    }

    @Test func aCardYouOpenedIsReadThroughOnceNothingIsLeftForYouAndNothingIsTyped() async throws {
        let server = try await CardServer.start(waiting: [("a", 12)], channels: ["c"],
                                                inbox: ["c": [CardServer.message(4, in: "c")]])
        defer { server.end() }
        let cards = cards()
        // However it's read, here or on another device, the list's channel comes back with nothing for you.
        let (c, a) = (server.inbox("c"), server.inbox("a"))
        var (readC, readA) = (c, a)
        readC.channel.inbox = []
        readA.channel.inbox = []
        cards.open(c.target)
        #expect(!cards.isReadThrough(c, on: server.catalog) && cards.isReadThrough(readC, on: server.catalog))

        draft.text = "On it"
        #expect(!cards.isReadThrough(readC, on: server.catalog), "Words you typed keep it open")
        draft.text = ""
        cards.focusReply(c.target)
        #expect(!cards.isReadThrough(readC, on: server.catalog), "A card with its reply focused waits for it")
        cards.lower()
        #expect(cards.isReadThrough(readC, on: server.catalog))

        cards.open(a.target)
        #expect(cards.takeReply(from: a) && !cards.isReadThrough(readA, on: server.catalog),
                "A reply closes its card itself, with the check, before its read empties it")
    }

    @Test func aCardReadThroughIsFoldingUntilItsFoldHasPlayedUnlessItOpensAgain() async throws {
        let server = try await CardServer.start(channels: ["c"], inbox: ["c": [CardServer.message(4, in: "c")]])
        defer { server.end() }
        let cards = cards()
        let c = server.inbox("c")
        var readC = c
        readC.channel.inbox = []
        cards.open(c.target)
        beats.finish(.open)
        #expect(!cards.isFolding(c, on: server.catalog) && cards.isFolding(readC, on: server.catalog),
                "Read on another device, it's folding from the update that empties it, before it folds")

        cards.fold(c.target)
        #expect(cards.isFolding(readC, on: server.catalog), "and as it folds")
        cards.open(c.target)
        #expect(!cards.isFolding(c, on: server.catalog), "Opened again, it shows what it has")
        cards.fold(c.target)
        beats.finish(.open)
        beats.finish(.open)
        beats.finish(.open)
        #expect(!cards.isFolding(readC, on: server.catalog), "Once it has folded, it's a row again")
    }

    @Test func aCardIsFoldingIntoItsRowUntilThatMotionHasPlayed() async throws {
        let server = try await CardServer.start(waiting: [("a", 12)])
        defer { server.end() }
        let cards = cards()
        let a = server.target("a")
        cards.open(a)
        cards.fold(a)
        #expect(cards.opened == nil && cards.folding == a, "Its row stays the one the card opened from")
        cards.open(a)
        #expect(cards.opened == a && cards.folding == a, "Opened again mid-fold, it grows back from where it was")
        cards.fold(a)
        beats.finish(.open)
        beats.finish(.open)
        #expect(cards.folding == a, "The first fold ending leaves the newer one folding")
        beats.finish(.open)
        beats.finish(.open)
        #expect(cards.folding == nil, "The row is its own again once the card has folded")
    }

    @Test func aReplyLandsBackInItsRowWithTheCheckAndOpeningItAgainTakesTheCheckOff() async throws {
        let server = try await CardServer.start(waiting: [("a", 12)])
        defer { server.end() }
        let checks = CardChecks(animate: beats.animate, pause: beats.pause)
        let cards = cards(checks: checks)
        let a = server.inbox("a")
        let composer = cards.composer(for: a, on: server.catalog)
        cards.open(a.target)
        cards.focusReply(a.target)
        draft.text = "Beside the desks"

        await composer.send { cards.takeReply(from: a) }
        #expect(cards.landing == a.target && cards.opened == nil && !cards.isReplyFocused)
        #expect(checks[a.target] == .sent, "Its row wears the check as the card lands")
        #expect(cards.landing == a.target, "The row lands until the card's shrink has played, however long it takes")
        beats.finish(.sent)
        #expect(cards.landing == nil, "The row draws itself once the card has landed")

        cards.open(a.target)
        #expect(checks[a.target] == nil, "A card opened again takes its row's check off")

        draft.text = "Or by the window"
        await composer.send { cards.takeReply(from: a) }
        #expect(cards.landing == a.target && cards.opened == nil,
                "Sent without the keyboard, as from a choice, it lands the same way")
    }

    @Test func theListHoldsItsOrderWhileACardIsOpenAndUntilTheRowItAnsweredSettlesItsCheck() async throws {
        let server = try await CardServer.start(waiting: [("a", 12), ("b", 7)], channels: ["c"])
        defer { server.end() }
        let checks = CardChecks(animate: beats.animate, pause: beats.pause)
        let cards = cards(checks: checks)
        let order = ["a", "b", "c"].map(server.target)
        let c = server.inbox("c")
        // The reply's activity puts its channel first in the catalog.
        let active = ["c", "a", "b"].map { id in server.catalog.channels.first { $0.id == id }! }
        func listed() -> [String] { cards.ordered(active, on: server.catalog.api.baseURL).map(\.id) }
        #expect(listed() == ["c", "a", "b"], "Nothing holds the list before a card opens")
        cards.open(order[0], order: order)
        #expect(listed() == ["a", "b", "c"])
        cards.fold()
        #expect(listed() == ["a", "b", "c"], "and while it folds, since a row moving then leaves a gap")
        beats.finish(.open)
        beats.finish(.open)
        #expect(listed() == ["c", "a", "b"], "A card folded with nothing sent lets the list go once it has")

        cards.open(c.target, order: order, messaging: true)
        let composer = cards.composer(for: c, on: server.catalog)
        draft.text = "Ship it"
        await composer.send { cards.takeReply(from: c) }
        #expect(cards.landing == c.target && listed() == ["a", "b", "c"], "The row stays put while its card lands")
        beats.finish(.sent)
        #expect(listed() == ["a", "b", "c"] && checks[c.target] == .sent, "and while it wears the check")
        try await beats.end(.seconds(2.35))
        try await beats.end(.seconds(0.45))
        try await eventually { checks[c.target] == nil }
        #expect(listed() == ["c", "a", "b"], "Once the check settles, the list takes its own order")
    }

    @Test func aCardOpensOnItsInboxWhenThatHasSomethingAndOtherwiseOnItsWidget() async throws {
        let server = try await CardServer.start(waiting: [("a", 12)], channels: ["c"])
        defer { server.end() }
        let widget = ChannelWidgetFile(server: server.catalog.api.baseURL, channelID: "a", channelName: "a",
                                       artifactID: "Shipping.widget", title: "Shipping",
                                       url: server.catalog.api.baseURL.appending(path: "api/serve/a/Shipping.widget"))
        var waiting = server.inbox("a")
        #expect(waiting.pages == [.inbox] && waiting.opensCard, "Without a widget, a card is its inbox")
        waiting.widget = widget
        #expect(waiting.pages == [.inbox, .widget], "With both, it opens on what waits and switches to the widget")
        var quiet = server.inbox("c")
        #expect(quiet.pages == [.inbox] && !quiet.opensCard, "A quiet row without a widget opens its channel")
        quiet.widget = widget
        #expect(quiet.pages == [.widget] && quiet.opensCard, "With one, it opens a card on its widget, with no switch")
    }

    @Test func aCardWithAWidgetNeverFoldsOnItsOwnThoughATapReadingItsLastMessageStillDoes() async throws {
        let server = try await CardServer.start(channels: ["c", "q"], inbox: ["c": [CardServer.message(4, in: "c")]])
        defer { server.end() }
        let cards = cards()
        var c = server.inbox("c")
        c.widget = widget(in: "c", on: server)
        var readC = c
        readC.channel.inbox = []
        cards.open(c.target)
        #expect(!cards.isFolding(readC, on: server.catalog),
                "Read on another device, it turns to its widget, since looking at that reads nothing")

        var quiet = server.inbox("q")
        quiet.widget = widget(in: "q", on: server)
        cards.open(quiet.target)
        #expect(!cards.isFolding(quiet, on: server.catalog), "A quiet card opens on its widget and stays")

        cards.open(c.target)
        cards.read(through: 4, in: c, on: server.catalog)
        #expect(cards.opened == nil && cards.folding == c.target,
                "Only its inbox page has messages to tap, so reading the last folds it, as it did before")
    }

    @Test func aWidgetButtonInItsCardSendsOnceThroughTheOutboxAndLandsTheCardWithTheCheck() async throws {
        let server = try await CardServer.start(waiting: [("a", 12)])
        defer { server.end() }
        let checks = CardChecks(animate: beats.animate, pause: beats.pause)
        var announcements: [String] = []
        let cards = cards(checks: checks) { announcements.append($0) }
        var a = server.inbox("a")
        a.widget = widget(in: "a", on: server)
        let button = ChannelWidget.Button(title: "What's next?", send: "What's next?")
        cards.open(a.target)

        await cards.send(button, in: a, on: server.catalog)
        #expect(cards.landing == a.target && cards.opened == nil && checks[a.target] == .sent
                    && announcements == ["Reply sent in a"], "It lands as a reply does")
        #expect(server.outbox.messages(in: "a", on: server.catalog.api.baseURL).map(\.request) == [12],
                "and settles the open request as a reply does")
        await cards.send(button, in: a, on: server.catalog)
        try await eventually(observing: server.mock) { server.posts.count == 1 }
        #expect(server.posts.map(\.content) == ["What's next?"], "A tap on its way as the card closed sends nothing")
    }

    private func widget(in channelID: String, on server: CardServer) -> ChannelWidgetFile {
        let api = server.catalog.api.baseURL
        return ChannelWidgetFile(server: api, channelID: channelID, channelName: channelID, artifactID: "Shipping.widget",
                                 title: "Shipping", url: api.appending(path: "api/serve/\(channelID)/Shipping.widget"))
    }

    private func cards(checks: CardChecks? = nil,
                       announce: @escaping @MainActor (String) -> Void = { _ in }) -> InboxCards {
        let draft = draft
        return InboxCards(checks: checks ?? CardChecks(animate: beats.animate, pause: beats.pause),
                          draft: { _ in draft }, announce: announce)
    }
}

/// A server for the cards' journeys: a catalog that lists each waiting channel's request, the
/// waiting rule over it, and an outbox in a scratch folder. Each post is logged, then answered.
@MainActor final class CardServer {
    struct Post: Equatable, Sendable {
        var channel: String
        var id: String
        var content: String
    }
    private struct Body: Decodable { var id: String; var content: String }
    private final class Log: Sendable { let posts = Mutex<[Post]>([]) }

    let mock: MockTransport
    let catalog: ChannelCatalogStore
    let outbox: ChannelOutbox
    private let log: Log
    private let folder: URL

    var posts: [Post] { log.posts.withLock { $0 } }

    /// How many messages the outbox has saved to its folder.
    var savedCount: Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).count { $0.hasSuffix(".json") }
    }

    /// A channel on this server.
    func target(_ channelID: String) -> ChannelTarget {
        ChannelTarget(serverURL: catalog.api.baseURL.absoluteString, channelID: channelID)!
    }

    /// A channel's inbox, as its card shows it.
    func inbox(_ channelID: String) -> InboxCards.Inbox {
        let channel = catalog.channels.first { $0.id == channelID }!
        return InboxCards.Inbox(target: target(channelID), channel: channel,
                                agents: ChannelListing(catalog: catalog, openChannelIDs: []).agents(channel))
    }

    private init(mock: MockTransport, catalog: ChannelCatalogStore, outbox: ChannelOutbox, log: Log, folder: URL) {
        self.mock = mock
        self.catalog = catalog
        self.outbox = outbox
        self.log = log
        self.folder = folder
    }

    /// `waiting` is each waiting channel and its request's sequence, newest first, a minute apart
    /// from `newestAt` past ten, and `channels` any others. `answer` takes each post and its number,
    /// and accepts it by default.
    static func start(waiting: [(channel: String, sequence: Int)] = [], newestAt minute: Int = 59,
                      channels: [String] = [], inbox extra: [String: [ChannelMessage]] = [:],
                      answer: (@Sendable (Post, Int) throws -> MockResponse)? = nil) async throws -> CardServer {
        var listed: [Channel] = []
        for (index, request) in waiting.enumerated() {
            let time = String(format: "2026-11-07T10:%02d:00Z", minute - index)
            var channel = Channel(id: request.channel, name: request.channel, model: .init(provider: "test", name: "test"),
                                  latestSequence: request.sequence, updatedAt: time)
            channel.requestSequence = request.sequence
            // The Lead's ID is its channel's.
            channel.inbox = [ChannelMessage(id: "m\(request.sequence)", sequence: request.sequence, timestamp: time,
                                            sender: .agent(request.channel),
                                            content: .text("Where should the library sit?"), request: true)]
            listed.append(channel)
        }
        listed += channels.map {
            Channel(id: $0, name: $0, model: .init(provider: "test", name: "test"), updatedAt: "2026-11-07T09:00:00Z")
        }
        for index in listed.indices {
            var channel = listed[index]
            channel.inbox = (channel.inbox + (extra[channel.id] ?? [])).sorted { $0.sequence < $1.sequence }
            channel.requestSequence = channel.requests.last?.sequence
            channel.latestSequence = max(channel.latestSequence, channel.inbox.last?.sequence ?? 0)
            listed[index] = channel
        }
        let served = ChannelCatalog(lead: testLeadProfile, channels: listed)
        let log = Log()
        let mock = MockTransport { request, _ in
            let path = request.url?.path ?? ""
            if path == "/api/v1/channels" {
                // Like the server, a post settles its channel's requests.
                let settled = Set(log.posts.withLock { $0.map(\.channel) })
                var current = served
                for index in current.channels.indices where settled.contains(current.channels[index].id) {
                    current.channels[index].requestSequence = nil
                    current.channels[index].inbox = []
                }
                return try .json(current)
            }
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count == 5, parts[4] == "messages", request.httpMethod == "POST" else {
                throw URLError(.unsupportedURL)
            }
            let body = try JSONDecoder().decode(Body.self, from: requestBody(request))
            let post = Post(channel: parts[3], id: body.id, content: body.content)
            let number = log.posts.withLock { $0.append(post); return $0.count }
            return try answer?(post, number) ?? accepted(post)
        }
        let catalog = ChannelCatalogStore(api: try mock.api())
        await catalog.refresh()
        let folder = FileManager.default.temporaryDirectory.appending(path: "tbm-cards-\(UUID())", directoryHint: .isDirectory)
        let outbox = ChannelOutbox(folder: folder, retryWindow: 120)
        catalog.outbox = outbox
        // An app's outbox has read its folder long before anyone replies.
        try await eventually { outbox.isLoaded }
        return CardServer(mock: mock, catalog: catalog, outbox: outbox, log: log, folder: folder)
    }

    /// A message for the user in a channel's inbox, from its lead unless `sender` names a member.
    nonisolated static func message(_ sequence: Int, in channel: String, from sender: String? = nil,
                                    request: Bool = false, replies: [String]? = nil) -> ChannelMessage {
        ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-11-07T09:\(10 + sequence % 50):00Z",
                       sender: .agent(sender ?? channel), content: .text(request ? "Where should it sit?" : "Done."),
                       request: request ? true : nil, replies: replies)
    }

    /// The server's acceptance, which `keepOpen` holds until the test finishes it.
    nonisolated static func accepted(_ post: Post, keepOpen: Bool = false) throws -> MockResponse {
        let message = ChannelMessage(id: post.id, sequence: 90, timestamp: "2026-11-07T11:00:00Z",
                                     sender: .user, content: .text(post.content))
        var response = try MockResponse.json(message, status: 201)
        response.keepOpen = keepOpen
        return response
    }

    func end() {
        mock.finishPendingResponses()
        try? FileManager.default.removeItem(at: folder)
    }
}
