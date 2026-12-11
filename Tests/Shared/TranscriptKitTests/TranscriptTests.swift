import CoreGraphics
import Testing
import TranscriptKit

/// One test per rule of the transcript's design, over 100 pt items in an 800 pt band.
struct TranscriptTests {
    private static func items(_ ids: some Sequence<Int>, height: CGFloat = 100) -> [Transcript<Int>.Item] {
        ids.map { Transcript<Int>.Item(id: $0, estimatedHeight: height) }
    }

    /// Forty measured items, landed at the end: 4,000 pt of content whose end is at 3,200, followed
    /// within 48.
    private static func landed(count: Int = 40, at id: Int? = nil) -> Transcript<Int> {
        var transcript = Transcript<Int>()
        transcript.scrollEndThreshold = 48
        transcript.visibleSize = CGSize(width: 390, height: 800)
        transcript.apply(items(0..<count))
        for id in 0..<count { transcript.updateHeight(100, forItem: id) }
        transcript.open(at: id)
        _ = transcript.resolveIntent()
        return transcript
    }

    /// The reader at rest with the band's top at `y`.
    private static func reading(at y: CGFloat, count: Int = 40) -> Transcript<Int> {
        var transcript = landed(count: count)
        transcript.didScroll(to: CGPoint(x: 0, y: y), isScrolling: false)
        return transcript
    }

    // MARK: Landing

    @Test func openingLandsOnceAtTheEndOrOnItsRow() {
        var transcript = Transcript<Int>()
        transcript.open(at: nil)
        let landed1 = transcript.resolveIntent()

        #expect(!landed1, "Nothing lands before the list has a size and items")
        transcript.visibleSize = CGSize(width: 390, height: 800)
        let landed2 = transcript.resolveIntent()

        #expect(!landed2)
        transcript.apply(Self.items(0..<40))
        let landed3 = transcript.resolveIntent()

        #expect(landed3)
        #expect(transcript.place == .end && transcript.intent == nil)
        #expect(transcript.contentOffset.y == 3200)
        let landed4 = transcript.resolveIntent()

        #expect(!landed4, "A landing writes once")

        let new = Self.landed(at: 12)
        #expect(new.place == .item(12, offset: 0))
        #expect(new.contentOffset.y == 1200)
    }

    @Test func cachedRowsRestAtTheEndUntilTheSnapshotNamesItsRow() {
        var transcript = Transcript<Int>()
        transcript.visibleSize = CGSize(width: 390, height: 800)
        transcript.apply(Self.items(0..<40))
        let landed5 = transcript.resolveIntent()

        #expect(!landed5, "`.open` never lands on its own")
        #expect(transcript.contentOffset.y == 3200)
        transcript.apply(Self.items(0..<41))
        #expect(transcript.place == .end)
        transcript.open(at: 20)
        let landed6 = transcript.resolveIntent()

        #expect(landed6)
        #expect(transcript.contentOffset.y == 2000)
    }

    @Test func aReaderWhoScrollsFirstKeepsTheirPlace() {
        var transcript = Transcript<Int>()
        transcript.visibleSize = CGSize(width: 390, height: 800)
        transcript.apply(Self.items(0..<40))
        transcript.didScroll(to: CGPoint(x: 0, y: 1000), isScrolling: true)
        transcript.open(at: 30)
        #expect(transcript.intent == nil)
        let landed7 = transcript.resolveIntent()

        #expect(!landed7)
    }

    @Test func aPinnedCardHoldsItsTopAsItGrowsAndNeverFollows() {
        var transcript = Transcript<Int>()
        transcript.visibleSize = CGSize(width: 390, height: 800)
        transcript.apply(Self.items(0..<40))
        transcript.open(at: 30, pinned: true)
        let landed8 = transcript.resolveIntent()

        #expect(landed8)
        transcript.updateHeight(300, forItem: 30)
        #expect(transcript.contentOffset.y == 3000)
        transcript.apply(Self.items(0..<41))
        #expect(transcript.place == .pinned(30))
    }

    @Test func aRevealWaitsForItsRowAndLandsBelowThePadding() {
        var transcript = Transcript<Int>()
        transcript.visibleSize = CGSize(width: 390, height: 800)
        transcript.apply(Self.items(10..<40))
        transcript.scrollTo(5, padding: 32)
        let landed9 = transcript.resolveIntent()

        #expect(!landed9, "The item's page hasn't landed")
        transcript.apply(Self.items(0..<40))
        let landed10 = transcript.resolveIntent()

        #expect(landed10)
        #expect(transcript.place == .item(5, offset: -32))
        #expect(transcript.contentOffset.y == 468)
    }

    // MARK: Following

    @Test func aLandingTheEndClampsFollowsTheNextArrival() {
        var transcript = Self.landed(at: 38)
        #expect(transcript.contentOffset.y == 3200)
        transcript.apply(Self.items(0..<41))
        #expect(transcript.place == .end)
    }

    @Test func onlyANewLastRowFollowsAReaderNearTheEnd() {
        var transcript = Self.reading(at: 3170)
        #expect(transcript.isAtEnd && transcript.place != .end, "A reader 30 pt up is never snapped down")
        transcript.apply(Self.items(-10..<40))
        #expect(transcript.contentOffset.y == 4170, "A page keeps the reader's item")
        transcript.apply(Self.items(-10..<39))
        #expect(transcript.place != .end, "A delete doesn't follow")
        transcript.apply(Self.items(-10..<41))
        #expect(transcript.place == .end)
    }

    @Test func restingExactlyAtTheEndFollowsUnlessFindIsOpen() {
        var transcript = Self.reading(at: 3200)
        #expect(transcript.place == .end)
        transcript.followsOnAppend = false
        transcript.didScroll(to: CGPoint(x: 0, y: 3000), isScrolling: false)
        transcript.didScroll(to: CGPoint(x: 0, y: 3200), isScrolling: false)
        #expect(transcript.place == .item(32, offset: 0))
    }

    @Test func theLastRowGrowingFollowsButShowMoreDoesNot() {
        var transcript = Self.reading(at: 3180)
        transcript.updateHeight(140, forItem: 39)
        #expect(transcript.place == .end && transcript.contentOffset.y == 3240)

        transcript = Self.reading(at: 3180)
        transcript.setExpanded(true, forItem: 39)
        transcript.updateHeight(400, forItem: 39)
        #expect(transcript.place == .item(39, offset: -720))
        #expect(transcript.contentOffset.y == 3180)
    }

    @Test func theBandShrinkingFollowsAndGrowingKeepsTheRow() {
        var transcript = Self.reading(at: 3170)
        transcript.visibleSize.height = 440
        #expect(transcript.place == .end && transcript.contentOffset.y == 3560)

        transcript = Self.reading(at: 3170)
        transcript.visibleSize.height = 900
        #expect(transcript.place != .end)
    }

    @Test func goingToTheEndIsOneWriteFromAnywhere() {
        var transcript = Self.reading(at: 400)
        transcript.didScroll(to: CGPoint(x: 0, y: 600), isScrolling: true)
        transcript.scrollToEnd()
        let landed11 = transcript.resolveIntent()

        #expect(landed11)
        #expect(transcript.place == .end && !transcript.isScrolling && transcript.contentOffset.y == 3200)
    }

    @Test func endHoldsWhileRowsMeasure() {
        var transcript = Self.landed()
        transcript.updateHeight(250, forItem: 10)
        transcript.updateHeight(180, forItem: 39)
        #expect(transcript.contentOffset.y == transcript.contentSize.height - 800)
    }

    // MARK: The reader's place

    @Test func aHeightAboveMovesTheContentAndOneInTheBandGrowsDown() {
        var transcript = Self.reading(at: 1000)
        #expect(transcript.place == .item(10, offset: 0))
        transcript.updateHeight(150, forItem: 4)
        #expect(transcript.contentOffset.y == 1050)
        transcript.updateHeight(300, forItem: 12)
        #expect(transcript.contentOffset.y == 1050)
    }

    @Test func applyKeepsAMeasuredHeightOverANewEstimate() {
        var transcript = Self.landed()
        transcript.updateHeight(240, forItem: 5)
        transcript.apply(Self.items(0..<40, height: 60))
        #expect(transcript.items[5].frame.height == 240 && transcript.items[5].isMeasured)
    }

    @Test func aPageUnderTheFingerKeepsItsRowPastTheTop() {
        var transcript = Self.reading(at: 100)
        transcript.didScroll(to: CGPoint(x: 0, y: -20), isScrolling: true)
        transcript.apply(Self.items(-10..<40))
        #expect(transcript.contentOffset.y == 980, "No clamp, so the drag carries on")
    }

    @Test func aReflowKeepsThePassageInsideATallRow() {
        var transcript = Self.landed()
        transcript.updateHeight(2000, forItem: 20)
        transcript.didScroll(to: CGPoint(x: 0, y: 3000), isScrolling: false)
        #expect(transcript.place == .item(20, offset: 1000))
        transcript.visibleSize = CGSize(width: 700, height: 800)
        #expect(transcript.items.allSatisfy { !$0.isMeasured })
        transcript.updateHeight(1000, forItem: 20)
        #expect(transcript.place == .item(20, offset: 500))
        transcript.updateHeight(1200, forItem: 20)
        #expect(transcript.place == .item(20, offset: 500), "A measured item grows at its bottom")

        transcript = Self.reading(at: 1990)
        transcript.invalidateHeights()
        transcript.updateHeight(200, forItem: 20)
        #expect(transcript.place == .item(20, offset: -10), "Space above the item keeps its size")
    }

    @Test func aDifferentViewAtTheEndStaysAtTheEnd() {
        var transcript = Self.landed()
        transcript.applyUsingReloadData(Self.items([3, 11, 14, 30, 35]))
        #expect(transcript.place == .end && transcript.contentOffset.y == 0)

        transcript = Self.landed(count: 40)
        transcript.applyUsingReloadData(Self.items((0..<40).filter { $0.isMultiple(of: 2) } + [40]))
        #expect(transcript.place == .end && transcript.contentOffset.y == 1300, "Even when an item in the band stays")

        transcript = Self.landed()
        transcript.followsOnAppend = false
        transcript.applyUsingReloadData(Self.items((0..<40).filter { $0.isMultiple(of: 2) } + [40]))
        #expect(transcript.place == .paused(40, offset: 1300 - 2000), "Find pauses at the new view's end")
    }

    @Test func aDifferentViewKeepsTheFirstRowItStillShows() {
        var transcript = Self.reading(at: 1000)
        transcript.applyUsingReloadData(Self.items([3, 11, 14, 30]))
        #expect(transcript.place == .item(11, offset: -100))

        transcript = Self.reading(at: 1000)
        transcript.applyUsingReloadData(Self.items([1, 30]))
        #expect(transcript.place == .end)

        transcript = Self.reading(at: 1000)
        transcript.followsOnAppend = false
        transcript.applyUsingReloadData(Self.items([1, 30]))
        #expect(transcript.place == .item(30, offset: -100))

        transcript = Self.landed()
        transcript.followsOnAppend = false
        transcript.applyUsingReloadData(Self.items([1, 30]))
        #expect(transcript.place == .paused(30, offset: -100))

        transcript = Self.reading(at: 1000)
        transcript.followsOnAppend = false
        transcript.applyUsingReloadData([Transcript<Int>.Item(id: 1, estimatedHeight: 100, holdsPlace: false)])
        #expect(transcript.place == .end)
    }

    @Test func aLeavingRowHandsThePlaceToItsNearestSurvivor() {
        var transcript = Self.reading(at: 1030)
        #expect(transcript.place == .item(11, offset: -70))
        transcript.apply(Self.items(Array(0..<11) + Array(12..<40)))
        #expect(transcript.place == .item(12, offset: -170))
        #expect(transcript.contentOffset.y == 930, "The survivor keeps its spot on screen")

        transcript = Self.landed()
        transcript.followsOnAppend = false
        let paused = transcript.place
        guard case let .paused(id, _) = paused else { Issue.record("Not paused: \(paused)"); return }
        transcript.apply(Self.items((0..<40).filter { $0 != id }))
        #expect({ if case .paused = transcript.place { true } else { false } }())

        transcript.apply([])
        #expect(transcript.place == .end)
        transcript.apply(Self.items(0..<20))
        #expect(transcript.place == .paused(19, offset: 1200 - 1900))
        transcript.apply(Self.items(0..<21))
        #expect(transcript.contentOffset.y == 1200, "Arrivals hold still while paused")
    }

    @Test func showMoreHoldsATopAboveTheBand() {
        var transcript = Self.landed()
        transcript.updateHeight(2000, forItem: 20)
        transcript.didScroll(to: CGPoint(x: 0, y: 3000), isScrolling: false)
        transcript.setExpanded(true, forItem: 20)
        transcript.updateHeight(3000, forItem: 20)
        #expect(transcript.place == .item(20, offset: 1000) && transcript.contentOffset.y == 3000)
    }

    @Test func showLessBringsATopAboveTheBandBackIntoView() {
        var transcript = Self.landed()
        transcript.updateHeight(2000, forItem: 20)
        transcript.didScroll(to: CGPoint(x: 0, y: 2500), isScrolling: false)
        transcript.setExpanded(false, forItem: 20)
        #expect(transcript.place == .item(20, offset: 0) && transcript.intent == nil)
        #expect(!transcript.items[20].isMeasured)
    }

    @Test func theEndIncludesTheBottomPadding() {
        var transcript = Self.landed()
        transcript.bottomPadding = 16
        #expect(transcript.contentSize.height == 4016 && transcript.contentOffset.y == 3216)
    }

    @Test func anEmptyViewLandsAndPagesForEarlierItems() {
        var transcript = Transcript<Int>()
        transcript.visibleSize = CGSize(width: 390, height: 800)
        transcript.apply([Transcript<Int>.Item(id: -1, estimatedHeight: 44, holdsPlace: false)])
        transcript.open(at: nil)
        let landed = transcript.resolveIntent()

        #expect(landed && transcript.place == .end)
        #expect(transcript.wantsEarlierItems)
    }

    @Test func earlierRowsAreWantedNearTheTopOnceLanded() {
        var transcript = Transcript<Int>()
        transcript.visibleSize = CGSize(width: 390, height: 800)
        transcript.apply(Self.items(0..<3))
        #expect(!transcript.wantsEarlierItems, "Nothing pages before the landing")
        transcript.open(at: nil)
        _ = transcript.resolveIntent()
        #expect(transcript.wantsEarlierItems, "A short channel pages until it fills")
        #expect(!Self.landed().wantsEarlierItems)
        #expect(Self.reading(at: 1200).wantsEarlierItems)
    }

    // MARK: Find

    @Test func findPausesArrivalsAndClosingCatchesUp() {
        var transcript = Self.reading(at: 3180)
        transcript.followsOnAppend = false
        #expect({ if case .paused = transcript.place { true } else { false } }(), "Within the threshold counts")
        transcript.apply(Self.items(0..<45))
        #expect(transcript.contentOffset.y == 3180)
        transcript.followsOnAppend = true
        let landed12 = transcript.resolveIntent()

        #expect(landed12)
        #expect(transcript.place == .end && transcript.contentOffset.y == 3700)

        transcript = Self.landed()
        transcript.followsOnAppend = false
        transcript.didScroll(to: CGPoint(x: 0, y: 3000), isScrolling: false)
        transcript.followsOnAppend = true
        #expect(transcript.intent == nil, "The reader left the pause, so closing changes nothing")

        transcript = Self.landed()
        transcript.followsOnAppend = false
        transcript.scrollTo(4)
        transcript.followsOnAppend = true
        #expect(transcript.intent == .place(.item(4, offset: 0)), "A waiting reveal is the one move")
    }

    // MARK: Items that hold no place

    @Test func theReadersScrollAnchorsAMessageNotADivider() {
        var transcript = Transcript<Int>()
        transcript.visibleSize = CGSize(width: 390, height: 800)
        transcript.apply((0..<40).map { Transcript<Int>.Item(id: $0, estimatedHeight: 100, holdsPlace: $0 != 10) })
        transcript.open(at: 10)
        _ = transcript.resolveIntent()
        #expect(transcript.place == .item(10, offset: 0), "A target may name any item")
        transcript.didScroll(to: CGPoint(x: 0, y: 1000), isScrolling: false)
        #expect(transcript.place == .item(11, offset: -100))
    }

    @Test func rowsInARectAreTheOnesItTouches() {
        let transcript = Self.landed()
        #expect(transcript.items(in: CGRect(x: 0, y: 250, width: 390, height: 300)).map(\.id) == [2, 3, 4, 5])
        #expect(transcript.items(in: CGRect(x: 0, y: 5000, width: 390, height: 300)).isEmpty)
    }

    @Test func anItemsIndexFollowsAnEarlierPage() {
        var transcript = Self.landed()
        #expect(transcript.index(of: 12) == 12)
        transcript.apply(Self.items(-10..<40))
        #expect(transcript.index(of: 12) == 22)
        #expect(transcript.index(of: 40) == nil)
    }
}
