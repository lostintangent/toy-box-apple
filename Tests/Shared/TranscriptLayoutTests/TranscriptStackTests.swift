import CoreGraphics
import Testing
import TranscriptLayout

/// One test per rule of the stack's design, over 100 pt rows in an 800 pt band.
struct TranscriptStackTests {
    typealias Stack = TranscriptStack<Int>

    private static func rows(_ ids: some Sequence<Int>, height: CGFloat = 100) -> [Stack.Row] {
        ids.map { Stack.Row(id: $0, estimatedHeight: height) }
    }

    /// Forty measured rows, landed at the end: 4,000 pt of content whose end is at 3,200.
    private static func landed(count: Int = 40, at id: Int? = nil) -> Stack {
        var stack = Stack()
        stack.visibleSize = CGSize(width: 390, height: 800)
        stack.apply(rows(0..<count))
        for id in 0..<count { stack.updateHeight(100, forRow: id) }
        stack.open(at: id)
        _ = stack.resolveIntent()
        return stack
    }

    /// The reader at rest with the band's top at `y`.
    private static func reading(at y: CGFloat, count: Int = 40) -> Stack {
        var stack = landed(count: count)
        stack.didScroll(to: CGPoint(x: 0, y: y), isScrolling: false)
        return stack
    }

    // MARK: Landing

    @Test func openingLandsOnceAtTheEndOrOnItsRow() {
        var stack = Stack()
        stack.open(at: nil)
        let landed1 = stack.resolveIntent()

        #expect(!landed1, "Nothing lands before the list has a size and rows")
        stack.visibleSize = CGSize(width: 390, height: 800)
        let landed2 = stack.resolveIntent()

        #expect(!landed2)
        stack.apply(Self.rows(0..<40))
        let landed3 = stack.resolveIntent()

        #expect(landed3)
        #expect(stack.place == .end && stack.intent == nil)
        #expect(stack.contentOffset.y == 3200)
        let landed4 = stack.resolveIntent()

        #expect(!landed4, "A landing writes once")

        let new = Self.landed(at: 12)
        #expect(new.place == .row(12, offset: 0))
        #expect(new.contentOffset.y == 1200)
    }

    @Test func cachedRowsRestAtTheEndUntilTheSnapshotNamesItsRow() {
        var stack = Stack()
        stack.visibleSize = CGSize(width: 390, height: 800)
        stack.apply(Self.rows(0..<40))
        let landed5 = stack.resolveIntent()

        #expect(!landed5, "`.open` never lands on its own")
        #expect(stack.contentOffset.y == 3200)
        stack.apply(Self.rows(0..<41))
        #expect(stack.place == .end)
        stack.open(at: 20)
        let landed6 = stack.resolveIntent()

        #expect(landed6)
        #expect(stack.contentOffset.y == 2000)
    }

    @Test func aReaderWhoScrollsFirstKeepsTheirPlace() {
        var stack = Stack()
        stack.visibleSize = CGSize(width: 390, height: 800)
        stack.apply(Self.rows(0..<40))
        stack.didScroll(to: CGPoint(x: 0, y: 1000), isScrolling: true)
        stack.open(at: 30)
        #expect(stack.intent == nil)
        let landed7 = stack.resolveIntent()

        #expect(!landed7)
    }

    @Test func aPinnedCardHoldsItsTopAsItGrowsAndNeverFollows() {
        var stack = Stack()
        stack.visibleSize = CGSize(width: 390, height: 800)
        stack.apply(Self.rows(0..<40))
        stack.open(at: 30, pinned: true)
        let landed8 = stack.resolveIntent()

        #expect(landed8)
        stack.updateHeight(300, forRow: 30)
        #expect(stack.contentOffset.y == 3000)
        stack.apply(Self.rows(0..<41))
        #expect(stack.place == .pinned(30))
    }

    @Test func aRevealWaitsForItsRowAndLandsBelowThePadding() {
        var stack = Stack()
        stack.visibleSize = CGSize(width: 390, height: 800)
        stack.apply(Self.rows(10..<40))
        stack.scrollTo(5, padding: 32)
        let landed9 = stack.resolveIntent()

        #expect(!landed9, "The row's page hasn't landed")
        stack.apply(Self.rows(0..<40))
        let landed10 = stack.resolveIntent()

        #expect(landed10)
        #expect(stack.place == .row(5, offset: -32))
        #expect(stack.contentOffset.y == 468)
    }

    // MARK: Following

    @Test func aLandingTheEndClampsFollowsTheNextArrival() {
        var stack = Self.landed(at: 38)
        #expect(stack.contentOffset.y == 3200)
        stack.apply(Self.rows(0..<41))
        #expect(stack.place == .end)
    }

    @Test func onlyANewLastRowFollowsAReaderNearTheEnd() {
        var stack = Self.reading(at: 3170)
        #expect(stack.isAtEnd && stack.place != .end, "A reader 30 pt up is never snapped down")
        stack.apply(Self.rows(-10..<40))
        #expect(stack.contentOffset.y == 4170, "A page keeps the reader's row")
        stack.apply(Self.rows(-10..<39))
        #expect(stack.place != .end, "A delete doesn't follow")
        stack.apply(Self.rows(-10..<41))
        #expect(stack.place == .end)
    }

    @Test func restingExactlyAtTheEndFollowsUnlessFindIsOpen() {
        var stack = Self.reading(at: 3200)
        #expect(stack.place == .end)
        stack.followsOnAppend = false
        stack.didScroll(to: CGPoint(x: 0, y: 3000), isScrolling: false)
        stack.didScroll(to: CGPoint(x: 0, y: 3200), isScrolling: false)
        #expect(stack.place == .row(32, offset: 0))
    }

    @Test func theLastRowGrowingFollowsButShowMoreDoesNot() {
        var stack = Self.reading(at: 3180)
        stack.updateHeight(140, forRow: 39)
        #expect(stack.place == .end && stack.contentOffset.y == 3240)

        stack = Self.reading(at: 3180)
        stack.setExpanded(true, forRow: 39)
        stack.updateHeight(400, forRow: 39)
        #expect(stack.place == .row(39, offset: -720))
        #expect(stack.contentOffset.y == 3180)
    }

    @Test func theBandShrinkingFollowsAndGrowingKeepsTheRow() {
        var stack = Self.reading(at: 3170)
        stack.visibleSize.height = 440
        #expect(stack.place == .end && stack.contentOffset.y == 3560)

        stack = Self.reading(at: 3170)
        stack.visibleSize.height = 900
        #expect(stack.place != .end)
    }

    @Test func goingToTheEndIsOneWriteFromAnywhere() {
        var stack = Self.reading(at: 400)
        stack.didScroll(to: CGPoint(x: 0, y: 600), isScrolling: true)
        stack.scrollToEnd()
        let landed11 = stack.resolveIntent()

        #expect(landed11)
        #expect(stack.place == .end && !stack.isScrolling && stack.contentOffset.y == 3200)
    }

    @Test func endHoldsWhileRowsMeasure() {
        var stack = Self.landed()
        stack.updateHeight(250, forRow: 10)
        stack.updateHeight(180, forRow: 39)
        #expect(stack.contentOffset.y == stack.contentSize.height - 800)
    }

    // MARK: The reader's place

    @Test func aHeightAboveMovesTheContentAndOneInTheBandGrowsDown() {
        var stack = Self.reading(at: 1000)
        #expect(stack.place == .row(10, offset: 0))
        stack.updateHeight(150, forRow: 4)
        #expect(stack.contentOffset.y == 1050)
        stack.updateHeight(300, forRow: 12)
        #expect(stack.contentOffset.y == 1050)
    }

    @Test func applyKeepsAMeasuredHeightOverANewEstimate() {
        var stack = Self.landed()
        stack.updateHeight(240, forRow: 5)
        stack.apply(Self.rows(0..<40, height: 60))
        #expect(stack.rows[5].frame.height == 240 && stack.rows[5].isMeasured)
    }

    @Test func aPageUnderTheFingerKeepsItsRowPastTheTop() {
        var stack = Self.reading(at: 100)
        stack.didScroll(to: CGPoint(x: 0, y: -20), isScrolling: true)
        stack.apply(Self.rows(-10..<40))
        #expect(stack.contentOffset.y == 980, "No clamp, so the drag carries on")
    }

    @Test func aReflowKeepsThePassageInsideATallRow() {
        var stack = Self.landed()
        stack.updateHeight(2000, forRow: 20)
        stack.didScroll(to: CGPoint(x: 0, y: 3000), isScrolling: false)
        #expect(stack.place == .row(20, offset: 1000))
        stack.visibleSize = CGSize(width: 700, height: 800)
        #expect(stack.rows.allSatisfy { !$0.isMeasured })
        stack.updateHeight(1000, forRow: 20)
        #expect(stack.place == .row(20, offset: 500))
        stack.updateHeight(1200, forRow: 20)
        #expect(stack.place == .row(20, offset: 500), "A measured row grows at its bottom")

        stack = Self.reading(at: 1990)
        stack.invalidateHeights()
        stack.updateHeight(200, forRow: 20)
        #expect(stack.place == .row(20, offset: -10), "Space above the row keeps its size")
    }

    @Test func aDifferentViewAtTheEndStaysAtTheEnd() {
        var stack = Self.landed()
        stack.applyUsingReloadData(Self.rows([3, 11, 14, 30, 35]))
        #expect(stack.place == .end && stack.contentOffset.y == 0)

        stack = Self.landed(count: 40)
        stack.applyUsingReloadData(Self.rows((0..<40).filter { $0.isMultiple(of: 2) } + [40]))
        #expect(stack.place == .end && stack.contentOffset.y == 1300, "Even when a row in the band stays")

        stack = Self.landed()
        stack.followsOnAppend = false
        stack.applyUsingReloadData(Self.rows((0..<40).filter { $0.isMultiple(of: 2) } + [40]))
        #expect(stack.place == .paused(40, offset: 1300 - 2000), "Find pauses at the new view's end")
    }

    @Test func aDifferentViewKeepsTheFirstRowItStillShows() {
        var stack = Self.reading(at: 1000)
        stack.applyUsingReloadData(Self.rows([3, 11, 14, 30]))
        #expect(stack.place == .row(11, offset: -100))

        stack = Self.reading(at: 1000)
        stack.applyUsingReloadData(Self.rows([1, 30]))
        #expect(stack.place == .end)

        stack = Self.reading(at: 1000)
        stack.followsOnAppend = false
        stack.applyUsingReloadData(Self.rows([1, 30]))
        #expect(stack.place == .row(30, offset: -100))

        stack = Self.landed()
        stack.followsOnAppend = false
        stack.applyUsingReloadData(Self.rows([1, 30]))
        #expect(stack.place == .paused(30, offset: -100))

        stack = Self.reading(at: 1000)
        stack.followsOnAppend = false
        stack.applyUsingReloadData([Stack.Row(id: 1, estimatedHeight: 100, holdsPlace: false)])
        #expect(stack.place == .end)
    }

    @Test func aLeavingRowHandsThePlaceToItsNearestSurvivor() {
        var stack = Self.reading(at: 1030)
        #expect(stack.place == .row(11, offset: -70))
        stack.apply(Self.rows(Array(0..<11) + Array(12..<40)))
        #expect(stack.place == .row(12, offset: -170))
        #expect(stack.contentOffset.y == 930, "The survivor keeps its spot on screen")

        stack = Self.landed()
        stack.followsOnAppend = false
        let paused = stack.place
        guard case let .paused(id, _) = paused else { Issue.record("Not paused: \(paused)"); return }
        stack.apply(Self.rows((0..<40).filter { $0 != id }))
        #expect({ if case .paused = stack.place { true } else { false } }())

        stack.apply([])
        #expect(stack.place == .end)
        stack.apply(Self.rows(0..<20))
        #expect(stack.place == .paused(19, offset: 1200 - 1900))
        stack.apply(Self.rows(0..<21))
        #expect(stack.contentOffset.y == 1200, "Arrivals hold still while paused")
    }

    @Test func showMoreHoldsATopAboveTheBand() {
        var stack = Self.landed()
        stack.updateHeight(2000, forRow: 20)
        stack.didScroll(to: CGPoint(x: 0, y: 3000), isScrolling: false)
        stack.setExpanded(true, forRow: 20)
        stack.updateHeight(3000, forRow: 20)
        #expect(stack.place == .row(20, offset: 1000) && stack.contentOffset.y == 3000)
    }

    @Test func showLessBringsATopAboveTheBandBackIntoView() {
        var stack = Self.landed()
        stack.updateHeight(2000, forRow: 20)
        stack.didScroll(to: CGPoint(x: 0, y: 2500), isScrolling: false)
        stack.setExpanded(false, forRow: 20)
        #expect(stack.place == .row(20, offset: 0) && stack.intent == nil)
        #expect(!stack.rows[20].isMeasured)
    }

    @Test func theEndIncludesTheBottomPadding() {
        var stack = Self.landed()
        stack.bottomPadding = 16
        #expect(stack.contentSize.height == 4016 && stack.contentOffset.y == 3216)
    }

    @Test func anEmptyViewLandsAndPagesForEarlierRows() {
        var stack = Stack()
        stack.visibleSize = CGSize(width: 390, height: 800)
        stack.apply([Stack.Row(id: -1, estimatedHeight: 44, holdsPlace: false)])
        stack.open(at: nil)
        let landed = stack.resolveIntent()

        #expect(landed && stack.place == .end)
        #expect(stack.wantsEarlierRows)
    }

    @Test func earlierRowsAreWantedNearTheTopOnceLanded() {
        var stack = Stack()
        stack.visibleSize = CGSize(width: 390, height: 800)
        stack.apply(Self.rows(0..<3))
        #expect(!stack.wantsEarlierRows, "Nothing pages before the landing")
        stack.open(at: nil)
        _ = stack.resolveIntent()
        #expect(stack.wantsEarlierRows, "A short channel pages until it fills")
        #expect(!Self.landed().wantsEarlierRows)
        #expect(Self.reading(at: 1200).wantsEarlierRows)
    }

    // MARK: Find

    @Test func findPausesArrivalsAndClosingCatchesUp() {
        var stack = Self.reading(at: 3180)
        stack.followsOnAppend = false
        #expect({ if case .paused = stack.place { true } else { false } }(), "Within the threshold counts")
        stack.apply(Self.rows(0..<45))
        #expect(stack.contentOffset.y == 3180)
        stack.followsOnAppend = true
        let landed12 = stack.resolveIntent()

        #expect(landed12)
        #expect(stack.place == .end && stack.contentOffset.y == 3700)

        stack = Self.landed()
        stack.followsOnAppend = false
        stack.didScroll(to: CGPoint(x: 0, y: 3000), isScrolling: false)
        stack.followsOnAppend = true
        #expect(stack.intent == nil, "The reader left the pause, so closing changes nothing")

        stack = Self.landed()
        stack.followsOnAppend = false
        stack.scrollTo(4)
        stack.followsOnAppend = true
        #expect(stack.intent == .place(.row(4, offset: 0)), "A waiting reveal is the one move")
    }

    // MARK: Rows that hold no place

    @Test func theReadersScrollAnchorsAMessageNotADivider() {
        var stack = Stack()
        stack.visibleSize = CGSize(width: 390, height: 800)
        stack.apply((0..<40).map { Stack.Row(id: $0, estimatedHeight: 100, holdsPlace: $0 != 10) })
        stack.open(at: 10)
        _ = stack.resolveIntent()
        #expect(stack.place == .row(10, offset: 0), "A target may name any row")
        stack.didScroll(to: CGPoint(x: 0, y: 1000), isScrolling: false)
        #expect(stack.place == .row(11, offset: -100))
    }

    @Test func rowsInARectAreTheOnesItTouches() {
        let stack = Self.landed()
        #expect(stack.rows(in: CGRect(x: 0, y: 250, width: 390, height: 300)).map(\.id) == [2, 3, 4, 5])
        #expect(stack.rows(in: CGRect(x: 0, y: 5000, width: 390, height: 300)).isEmpty)
    }
}
