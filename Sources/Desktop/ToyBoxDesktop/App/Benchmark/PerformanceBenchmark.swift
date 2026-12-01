#if TOY_BOX_BENCHMARK
import AppKit
import ToyBoxClient
import Darwin
import Observation
import QuartzCore

/// `--benchmark switch|messages|paging|scroll|place|resize|key` measures one scenario in the first
/// window, prints each result beside its budget and exits. `bun run benchmark` builds a release
/// bundle and runs the scenarios against `bun run demo:perf`, whose `/perf/messages` route streams
/// the agent messages that `messages` measures.
///
/// Busy time adds up the main run loop's passes, each from waking until it's about to sleep again,
/// so it covers events, SwiftUI updates, layout and display, but not waiting on the network. The
/// longest saturated span is the longest single pass. When work arrives faster than it finishes,
/// main stays awake through many frames, so a long span isn't always a stall. The longest frame gap
/// shows a stall. It's the longest stretch with no chance to draw, from the run loop waking or
/// exiting until it next exits or sleeps, which is where Core Animation commits.
///
/// Hover under a resting pointer changes what a scenario costs, so the window moves away from the
/// pointer before each scenario. The benchmark moves only its own window, never the pointer.
///
/// - `switch`: selects another catalog channel and back, four times each way. The first visit to the
///   other channel is cold, and the rest are warm. A warm switch's budget is on its longest
///   saturated span from the selection until the window settles, because a switch that lands over
///   several frames feels as slow as one long frame.
/// - `messages`: streams messages one at a time, for what each costs, then 50 of them 20 ms apart,
///   for the longest frame gap. It measures both with the pointer away, then again with the
///   transcript moved under the still pointer, where a person reading often rests it. It does all
///   of that at the first page of history and again with every older page loaded.
/// - `paging`: scrolls the transcript to its top until every older page has loaded, and times each
///   from the scroll that crosses the transcript's paging edge until the page settles.
/// - `scroll`: precise, unphased wheel input up the transcript and back down, 15,000 pt each way at
///   2,400 pt a second, first at the first page of history and again with every older page loaded.
///   Wheel events go through the app-local queue, one per display frame. A plain table
///   first verifies the full applied distance and per-frame sampling in both directions. A short
///   already-visited transcript stretch then verifies that the same input reaches that container.
///   A frame the display link skips is a dropped frame. The budget is on hitch time, the dropped
///   frames' milliseconds per second of scrolling. It scrolls with the pointer away, then again with
///   the transcript moved under the still pointer, where a person's wheel or trackpad always
///   scrolls it, so hover runs as it does for them. Late-run-loop samples compare the first
///   visible row's movement with wheel deltas delivered since the preceding sample, with a 1-point
///   drift budget.
///
/// `messages`, `paging`, `scroll` and `place` also check that the reader's place holds, against
/// budgets in points. `messages` checks how far from the end each arrival leaves the transcript,
/// `paging` where the first visible row settles after each older page is inserted, and `scroll`
/// where the end settles after the window narrows and widens while following. `scroll` also reports
/// where a mid-transcript reader's row sits after the same resize, without a budget.
/// - `place`: reveals a message a page and a half older than the first page, through the request a
///   bookmark makes, checks that its top settles 32 points below the visible top, and reports its time.
/// - `resize`: loads every older page, then drags the window's right edge in and back out through
///   AppKit's live resize, one step a display frame, once following the latest message and once
///   mid-transcript. It reports dropped frames, busy time a drag step and where the rows end, without
///   budgets.
/// - `key`: makes the window key, which a person's window is, and measures the whole process's CPU
///   while it sits there, first with the channel's own working agents and then with 20 working.
///   Animations that run only in the key window, like the working ellipsis, show up here.
@MainActor
final class PerformanceBenchmark {
    enum Scenario: String, CaseIterable, Sendable {
        case messages, paging, scroll, place, resize, key, history
        case switching = "switch"
    }

    /// The performance pass's budgets, in milliseconds or the points they name, at both 100 and 500
    /// messages loaded.
    enum Budget {
        static let message = 16.0
        static let burstFrameGap = 100.0
        static let olderPage = 250.0
        static let warmSwitch = 150.0
        /// Milliseconds of dropped frames per second of scrolling. Under 5 reads as smooth.
        static let scrollHitches = 5.0
        static let scrollDrift = 1.0
        /// Percent of one core, for a key window that's only showing working agents.
        static let keyWindowCPU = 3.0
        static let arrivalGapPoints = 1.0
        static let olderPagePlacePoints = 0.5
        static let revealTopPoints = 1.0
        static let resizeGapPoints = 1.0
    }

    static let keyWindowSeconds = 15.0
    static let manyWorking = 20

    static let scrollSpeed = 2_400.0
    static let scrollDistance = 15_000.0
    /// How far a scroll stays from the transcript's ends, well clear of its paging edge.
    static let scrollMargin = 1_000.0

    static let burstCount = 50
    static let burstInterval = 20

    let scenario: Scenario
    let channelID: String
    private weak var window: NSWindow?
    private weak var model: AppModel?
    private var select: ((String) -> Void)?
    private var meter: MainRunLoopMeter?
    private var task: Task<Void, Never>?

    init(scenario: Scenario, channelID: String) {
        self.scenario = scenario
        self.channelID = channelID
    }

    /// `select` changes the window's channel. Navigation requests reach only the key window, and a
    /// benchmark opens in the background.
    func attach(window: NSWindow, model: AppModel, select: @escaping (String) -> Void) {
        guard task == nil else { return }
        self.window = window
        self.model = model
        self.select = select
        window.isRestorable = false
        // A covered window skips drawing, so the benchmark's window comes forward without focus.
        window.orderFrontRegardless()
        let meter = MainRunLoopMeter()
        self.meter = meter
        Task.detached {
            try? await Task.sleep(for: .seconds(600))
            FileHandle.standardError.write(Data("Benchmark failed: the scenario didn't finish in 10 minutes\n".utf8))
            exit(EXIT_FAILURE)
        }
        task = Task {
            placeAwayFromPointer()
            switch scenario {
            case .switching: await switching()
            case .messages: await messages()
            case .paging: await paging()
            case .scroll: await scrolling()
            case .place: await placing()
            case .resize: await resizing()
            case .key: await keyWindow()
            case .history: await scrollingBackThroughHistory()
            }
            exit(EXIT_SUCCESS)
        }
    }

    // MARK: Scenarios

    private func switching() async {
        await load(channelID)
        guard let other = model?.catalog?.channels.first(where: { $0.id != channelID })?.id else {
            fail("switch needs a second channel in the catalog")
        }
        guard let meter else { return }
        _ = await settled()
        header()
        var warm: [(frame: Double, span: Double, gap: Double, busy: Double)] = []
        for round in 0..<8 {
            let target = round.isMultiple(of: 2) ? other : channelID
            let isWarm = store(target)?.isLoaded == true
            try? await Task.sleep(for: .milliseconds(300))
            _ = await settled(quiet: 0.3)
            meter.reset()
            let start = CACurrentMediaTime()
            select?(target)
            let frame = await meter.passEnd()
            await load(target)
            _ = await settled()
            let result = (frame: (frame - start) * 1000, span: meter.longestSpan * 1000, gap: meter.longestGap * 1000,
                          busy: meter.busy * 1000)
            if isWarm {
                warm.append(result)
            } else {
                info("Cold switch to \(target)", "first frame \(format(result.frame)), \(format(result.busy)) busy "
                     + "until it loaded and settled, \(format(result.span)) longest saturated span, "
                     + "\(format(result.gap)) longest frame gap")
            }
        }
        let spans = warm.map(\.span).sorted()
        check("Warm switch", "\(format(median(spans))) median longest saturated span, \(format(spans.last ?? 0)) worst, "
              + "\(format(median(warm.map(\.gap).sorted()))) median longest frame gap, "
              + "\(format(median(warm.map(\.frame).sorted()))) median first frame, "
              + "\(format(median(warm.map(\.busy).sorted()))) median busy, over \(warm.count) switches",
              value: median(spans), budget: Budget.warmSwitch)
    }

    private func messages() async {
        await load(channelID)
        guard let store = store(channelID) else { return }
        _ = await settled()
        header()
        // history-demo opens on its first unread message, so start where new messages arrive.
        let initialGap = await scrollToEnd()
        guard initialGap < 2 else { fail("the transcript stayed \(Int(initialGap)) pt from the latest message") }
        await measureMessages(in: store)
        await underPointer { await measureMessages(in: store) }
        let loaded = store.messages.count
        while store.hasOlderMessages {
            await store.loadOlder()
            _ = await settled(quiet: 0.3)
        }
        guard store.messages.count > loaded else {
            fail("\(channelID) has no older messages. Measure messages on history-demo from bun run demo:perf.")
        }
        // Older pages keep the visible row in place, so return to the latest message, where new
        // messages arrive.
        let gap = await scrollToEnd()
        guard gap < 2 else { fail("the transcript stayed \(Int(gap)) pt from the latest message") }
        await measureMessages(in: store)
        await underPointer { await measureMessages(in: store) }
    }

    /// Measures again with the transcript moved under the still pointer, so rows slide under it as
    /// they do while a person reads or scrolls, then puts the window back.
    private func underPointer(_ measure: () async -> Void) async {
        guard let window, let scroll = transcriptScrollView() else { fail("there's no transcript scroll view") }
        let away = window.frame.origin
        let pointer = NSEvent.mouseLocation
        let bounds = scroll.convert(scroll.bounds, to: nil)
        let insets = scroll.contentInsets
        let transcript = CGRect(x: bounds.minX + insets.left, y: bounds.minY + insets.bottom,
                                width: bounds.width - insets.left - insets.right,
                                height: bounds.height - insets.top - insets.bottom)
        guard let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(pointer) }),
              let origin = BenchmarkWindowPlacement.origin(centering: transcript, under: pointer,
                                                           size: window.frame.size, in: screen.visibleFrame) else {
            fail("the pointer rests too near the edge of its screen for the transcript to sit under it. "
                 + "Park it nearer the middle and run it again.")
        }
        window.setFrameOrigin(origin)
        _ = await settled()
        guard pointerIsOver(scroll) else {
            fail("something covers the pointer, so the transcript can't sit under it. Uncover it and run it again.")
        }
        await measure()
        window.setFrameOrigin(away)
        _ = await settled()
    }

    /// Where the pointer rested as a measurement began. Hover follows it, so a measurement holds
    /// only if it stayed there.
    private struct PointerRest {
        let location: CGPoint
        let over: Bool

        var label: String { over ? " with the pointer over the transcript" : "" }
    }

    private func notePointer(over scroll: NSScrollView, at loaded: Int) -> PointerRest {
        let rest = PointerRest(location: NSEvent.mouseLocation, over: pointerIsOver(scroll))
        info("Pointer at \(loaded) loaded", rest.over ? "over the transcript, so hover runs as it does for a person"
             : "outside the transcript, so hover doesn't run")
        return rest
    }

    private func requireStill(_ rest: PointerRest, over scroll: NSScrollView) {
        guard pointerIsOver(scroll) == rest.over, !rest.over || NSEvent.mouseLocation == rest.location else {
            fail("the pointer moved during the \(scenario.rawValue) benchmark. Leave it still and run it again.")
        }
    }

    private func measureMessages(in store: ChannelStore) async {
        guard let meter else { return }
        guard let scroll = transcriptScrollView() else { fail("there's no transcript scroll view") }
        let loaded = store.messages.count
        let pointer = notePointer(over: scroll, at: loaded)
        let place = pointer.label
        var costs: [Double] = []
        var widestGap = 0.0
        // The first two warm up anything a new row builds once.
        for index in 0..<12 {
            try? await Task.sleep(for: .milliseconds(100))
            _ = await settled(quiet: 0.3)
            meter.reset()
            let last = await stream(1)
            await arrival(of: last, in: store)
            _ = await settled(quiet: 0.3)
            if index >= 2 { costs.append(meter.busy * 1000) }
            widestGap = max(widestGap, gapToEnd(scroll))
        }
        let sorted = costs.sorted()
        check("Each message at \(loaded) loaded\(place)", "\(format(median(sorted))) median busy, "
              + "\(format(sorted.last ?? 0)) worst, over \(sorted.count) messages",
              value: median(sorted), budget: Budget.message)
        try? await Task.sleep(for: .seconds(1))
        _ = await settled()
        let before = store.messages.count
        meter.reset()
        let last = await stream(Self.burstCount, every: Self.burstInterval)
        await arrival(of: last, in: store, timeout: 120)
        _ = await settled()
        check("\(Self.burstCount) messages \(Self.burstInterval) ms apart at \(before) loaded\(place)",
              "\(format(meter.longestGap * 1000)) longest frame gap, \(format(meter.longestSpan * 1000)) longest "
              + "saturated span, \(format(meter.busy * 1000)) busy",
              value: meter.longestGap * 1000, budget: Budget.burstFrameGap)
        let burstGap = gapToEnd(scroll)
        check("Place following arrivals at \(before) loaded\(place)",
              String(format: "%.1f pt from the end at most after one message, %.1f pt after the burst",
                     widestGap, burstGap),
              value: max(widestGap, burstGap), budget: Budget.arrivalGapPoints, unit: " pt")
        requireStill(pointer, over: scroll)
    }

    /// Scrolls the transcript's own scroll view to its top, so the view's paging runs as it does
    /// for a person.
    private func paging() async {
        await load(channelID)
        guard let store = store(channelID), let meter else { return }
        _ = await settled()
        header()
        var page = 0
        while store.hasOlderMessages {
            try? await Task.sleep(for: .milliseconds(500))
            _ = await settled(quiet: 0.3)
            guard let scroll = transcriptScrollView() else { fail("there's no transcript scroll view") }
            // Lay out the oldest rows first, just short of where the transcript asks for an older
            // page, so the page's time leaves out the jump there.
            await scrollSteadily(scroll, toTopOffset: 120)
            let first = store.messages.first?.sequence ?? 0
            let loaded = store.messages.count
            let source = BenchmarkScrollGeometry.source(in: scroll)
            let reader = source?.benchmarkPlaceSnapshot()?.firstVisible
            // Moving to the top carries every row down by the distance moved.
            let expected = reader.map { $0.top + CGFloat(offsetFromTop(scroll)) }
            meter.reset()
            let cpuStart = Self.mainThreadCPU()
            move(scroll, toTopOffset: 0)
            await until("scrolling to the top didn't load an older page", timeout: 20) {
                (store.messages.first?.sequence ?? 0) < first || !store.hasOlderMessages
            }
            guard store.messages.count > loaded else { break }
            _ = await settled(quiet: 1)
            let cpuMilliseconds = (Self.mainThreadCPU() - cpuStart) * 1000
            page += 1
            check("Older page \(page), \(loaded) to \(store.messages.count) loaded",
                  "\(format(meter.busy * 1000)) busy, \(format(meter.longestGap * 1000)) longest frame gap, "
                  + "\(format(meter.longestSpan * 1000)) longest saturated span, "
                  + "\(format(cpuMilliseconds)) main-thread CPU",
                  value: meter.busy * 1000, budget: Budget.olderPage)
            let place = source?.benchmarkPlaceSnapshot()
            check("Place after older page \(page)", describeHold(of: reader?.id, expectedTop: expected, in: place),
                  value: drift(of: reader?.id, expectedTop: expected, in: place),
                  budget: Budget.olderPagePlacePoints, unit: " pt")
        }
        guard page > 0 else {
            fail("\(channelID) has no older messages. Measure paging on history-demo from bun run demo:perf.")
        }
    }

    private func scrolling() async {
        await load(channelID)
        guard let store = store(channelID) else { return }
        // The first rows' images load before the first measurement.
        try? await Task.sleep(for: .seconds(1))
        _ = await settled()
        header()
        info("Wheel driver", "unphased precise input through the app-local event queue")
        await verifyWheelDriver()
        await verifyTranscriptInput()
        await measureScrolling(in: store)
        await measureScrollingUnderPointer(in: store)
        let loaded = store.messages.count
        while store.hasOlderMessages {
            await store.loadOlder()
            _ = await settled(quiet: 0.3)
        }
        guard store.messages.count > loaded else {
            fail("\(channelID) has no older messages. Measure scroll on scroll-demo from bun run demo:perf.")
        }
        let gap = await scrollToEnd()
        guard gap < 2 else { fail("the transcript stayed \(Int(gap)) pt from the latest message") }
        await measureScrolling(in: store)
        await measureScrollingUnderPointer(in: store)
        await measureResize()
    }

    /// A first wheel scroll up from the latest message through every older page to
    /// the top, then back down, as a person scrolling back through a channel does.
    private func scrollingBackThroughHistory() async {
        await load(channelID)
        guard let store = store(channelID), let meter, let window else { return }
        try? await Task.sleep(for: .seconds(1))
        _ = await settled()
        header()
        guard let scroll = transcriptScrollView() else { fail("there's no transcript scroll view") }
        for up in [true, false] {
            try? await Task.sleep(for: .milliseconds(300))
            _ = await settled()
            let loaded = store.messages.count
            var pages: [(at: CFTimeInterval, count: Int)] = []
            var start: CFTimeInterval?
            let gesture = WheelGesture(window: window, over: scroll, geometry: nil,
                                       speed: up ? Self.scrollSpeed : -Self.scrollSpeed, distance: 200_000) { [weak self] in
                guard let self else { return true }
                let now = CACurrentMediaTime()
                if start == nil { start = now }
                if store.messages.count != (pages.last?.count ?? loaded) {
                    pages.append((now - (start ?? now), store.messages.count))
                }
                return up ? !store.hasOlderMessages && self.offsetFromTop(scroll) < 1 : self.gapToEnd(scroll) < 1
            }
            meter.reset()
            let cpuStart = Self.mainThreadCPU()
            let frames = await gesture.run()
            let cpuMilliseconds = (Self.mainThreadCPU() - cpuStart) * 1000
            requireDelivery(frames.delivery)
            let rows = store.messages.count
            let hitches = Double(frames.dropped) * frames.duration * 1000 / max(frames.seconds, 0.001)
            info("Scrolling \(up ? "up" : "down") \(Int(gesture.scrolled)) pt, \(loaded) to \(rows) loaded",
                 "\(frames.dropped) of \(frames.count) frames dropped, \(frames.over50) frames over 50 ms, "
                 + "\(format(frames.longest * 1000)) longest frame, "
                 + String(format: "%.1f ms/s hitch time, %.1f s, %.0f ms main-thread CPU, %.2f CPU ms a row",
                          hitches, frames.seconds, cpuMilliseconds, cpuMilliseconds / Double(max(rows, 1))))
            info("Frames over 34 ms \(up ? "up" : "down")", frames.longFrames
                .map { String(format: "%.0f ms at %.2f s", $0.ms, $0.at) }.joined(separator: ", "))
            if up {
                info("Pages up", pages.map { String(format: "%d loaded at %.2f s", $0.count, $0.at) }
                    .joined(separator: ", "))
            }
        }
    }

    private func placing() async {
        await load(channelID)
        guard let store = store(channelID) else { return }
        _ = await settled()
        header()
        await measureReveal(in: store)
    }

    /// Drags the window's edge with every message loaded, once following the latest message and once
    /// reading mid-transcript.
    private func resizing() async {
        placeForLiveResize()
        await load(channelID)
        guard let store = store(channelID) else { return }
        while store.hasOlderMessages {
            await store.loadOlder()
            _ = await settled(quiet: 0.3)
        }
        let gap = await scrollToEnd()
        guard gap < 2 else { fail("the transcript stayed \(Int(gap)) pt from the latest message") }
        header()
        await measureLiveResize(following: true, loaded: store.messages.count)
        guard let scroll = transcriptScrollView() else { fail("there's no transcript to resize") }
        await scrollSteadily(scroll, toTopOffset: offsetFromTop(scroll) / 2)
        await measureLiveResize(following: false, loaded: store.messages.count)
    }

    /// Scrolls again from the latest message with the transcript under the still pointer, where a
    /// person's wheel or trackpad always scrolls it.
    private func measureScrollingUnderPointer(in store: ChannelStore) async {
        let gap = await scrollToEnd()
        guard gap < 2 else { fail("the transcript stayed \(Int(gap)) pt from the latest message") }
        await underPointer { await measureScrolling(in: store) }
    }

    private func verifyWheelDriver() async {
        guard let original = window else { fail("the wheel driver has no window") }
        let control = BenchmarkNativeScrollControl(frame: original.frame, rows: 100)
        window = control.window
        defer {
            control.window.close()
            window = original
        }
        control.window.orderFrontRegardless()
        guard let scroll = transcriptScrollView(),
              let geometry = BenchmarkScrollGeometry.source(in: scroll) else {
            fail("the plain-table wheel driver control has no geometry")
        }
        move(scroll, toTopOffset: Self.scrollDistance + Self.scrollMargin * 2)
        for up in [true, false] {
            _ = await settled()
            let start = offsetFromTop(scroll)
            let firstRow = geometry.benchmarkScrollGeometry()?.firstVisibleRow ?? "?"
            let gesture = WheelGesture(window: control.window, over: scroll, geometry: geometry,
                                       speed: up ? Self.scrollSpeed : -Self.scrollSpeed,
                                       distance: Self.scrollDistance) { false }
            let frames = await gesture.run()
            requireDelivery(frames.delivery)
            let moved = start - offsetFromTop(scroll)
            guard frames.delivery.matchesNativeTravel(moved),
                  frames.drift.measuredFrames > 0, frames.drift.unmeasuredFrames == 0,
                  frames.drift.maximum <= Budget.scrollDrift else {
                fail("plain-table driver control \(up ? "up" : "down"): "
                     + "\(frames.delivery.deliveredDelta) pt delivered, \(moved) pt applied; "
                     + "\(frames.drift.maximum) pt frame drift, "
                     + "\(frames.drift.unmeasuredFrames) missing frame pairs")
            }
            info("Wheel driver control \(up ? "up" : "down")",
                 "\(frames.delivery.deliveredEvents)/\(frames.delivery.postedEvents) events, "
                 + "\(abs(moved))/\(abs(frames.delivery.deliveredDelta)) pt applied, "
                 + "\(frames.drift.measuredFrames) frame pairs, \(frames.drift.maximum) pt maximum drift")
        }
    }

    private func verifyTranscriptInput() async {
        guard let window, let scroll = transcriptScrollView() else {
            fail("the transcript input control has no scroll view")
        }
        let warmDistance = min(1_000, offsetFromTop(scroll) - Self.scrollMargin)
        guard warmDistance >= 500 else { fail("the transcript is too short for the measured-row input control") }
        let warm = WheelGesture(window: window, over: scroll, geometry: nil,
                                speed: Self.scrollSpeed, distance: warmDistance) { false }
        requireDelivery(await warm.run().delivery)
        _ = await settled()
        // Scroll back within the rows just visited, so estimates can't change the native distance.
        let distance = min(400, gapToEnd(scroll) / 2)
        guard distance >= 100 else { fail("the measured-row input control has no room before the end") }
        let start = offsetFromTop(scroll)
        let gesture = WheelGesture(window: window, over: scroll, geometry: nil,
                                   speed: -Self.scrollSpeed, distance: distance) { false }
        let frames = await gesture.run()
        requireDelivery(frames.delivery)
        let moved = start - offsetFromTop(scroll)
        guard frames.delivery.matchesNativeTravel(moved) else {
            fail("measured-row transcript input control: \(frames.delivery.deliveredDelta) pt delivered, "
                 + "\(moved) pt applied")
        }
        info("Measured-row transcript input control",
             "\(frames.delivery.deliveredEvents)/\(frames.delivery.postedEvents) events, "
             + "\(abs(moved))/\(abs(frames.delivery.deliveredDelta)) pt applied")
        let gap = await scrollToEnd()
        guard gap < 2 else { fail("the transcript input control didn't restore the latest message") }
    }

    private func requireDelivery(_ delivery: BenchmarkScrollDelivery) {
        guard delivery.matches else {
            fail("wheel delivery mismatch: \(delivery.postedEvents) posted, "
                 + "\(delivery.deliveredEvents) delivered; "
                 + "\(delivery.postedDelta) pt posted, \(delivery.deliveredDelta) pt delivered; "
                 + "\(delivery.creationFailures) creation and \(delivery.observationFailures) observation failures")
        }
    }

    /// Scrolls up from the latest message and back down the same distance.
    private func measureScrolling(in store: ChannelStore) async {
        guard let meter, let window else { return }
        guard let scroll = transcriptScrollView() else { fail("there's no transcript scroll view") }
        guard let geometry = BenchmarkScrollGeometry.source(in: scroll) else {
            fail("the transcript has no benchmark geometry source")
        }
        let loaded = store.messages.count
        // Measurement t1562: `-range` scrolls every view up to the same top margin, so the list and
        // the stack cover the same messages.
        let sameRange = UserDefaults.standard.string(forKey: "TranscriptList")?.contains("-range") == true
        let reach = sameRange ? 200_000 : min(Self.scrollDistance, offsetFromTop(scroll) - Self.scrollMargin)
        guard reach >= Self.scrollDistance / 2 else {
            fail("\(channelID) is \(Int(offsetFromTop(scroll))) pt tall, too short to scroll. "
                 + "Measure scroll on scroll-demo from bun run demo:perf.")
        }
        let pointer = notePointer(over: scroll, at: loaded)
        let place = "at \(loaded) loaded\(pointer.label)"
        var distance = reach
        for up in [true, false] {
            try? await Task.sleep(for: .milliseconds(300))
            _ = await settled()
            let start = offsetFromTop(scroll)
            let firstRow = geometry.benchmarkScrollGeometry()?.firstVisibleRow ?? "?"
            let gesture = WheelGesture(window: window, over: scroll, geometry: geometry,
                                       speed: up ? Self.scrollSpeed : -Self.scrollSpeed, distance: distance) { [weak self] in
                guard let self else { return true }
                return up ? self.offsetFromTop(scroll) < Self.scrollMargin
                    : self.gapToEnd(scroll) < Self.scrollMargin
            }
            meter.reset()
            let cpuStart = Self.mainThreadCPU()
            let frames = await gesture.run()
            let cpuMilliseconds = (Self.mainThreadCPU() - cpuStart) * 1000
            let busy = meter.busy
            requireDelivery(frames.delivery)
            requireStill(pointer, over: scroll)
            info("Wheel delivery \(up ? "up" : "down") \(place)",
                 "\(frames.delivery.deliveredEvents)/\(frames.delivery.postedEvents) events, "
                 + "\(frames.delivery.deliveredDelta)/\(frames.delivery.postedDelta) pt")
            let moved = abs(offsetFromTop(scroll) - start)
            guard moved > gesture.scrolled / 4 else {
                fail("the transcript moved \(Int(moved)) pt for \(Int(gesture.scrolled)) pt of wheel events")
            }
            let hitches = Double(frames.dropped) * frames.duration * 1000 / max(frames.seconds, 0.001)
            let lastRow = geometry.benchmarkScrollGeometry()?.firstVisibleRow ?? "?"
            check("Scrolling \(up ? "up" : "down") \(Int(gesture.scrolled)) pt \(place)",
                  "\(firstRow) to \(lastRow), \(frames.dropped) of \(frames.count) frames dropped, \(format(frames.longest * 1000)) longest frame, "
                  + String(format: "%.1f ms/s hitch time, main thread %.0f%% busy, "
                           + "%.1f ms main-thread CPU, %.1f pt native travel, %.1f CPU ms/1,000 pt",
                           hitches, busy / max(frames.seconds, 0.001) * 100,
                           cpuMilliseconds, Double(moved), cpuMilliseconds / Double(moved) * 1000),
                  value: hitches, budget: Budget.scrollHitches, unit: " ms/s")
            distance = gesture.scrolled
            guard frames.drift.measuredFrames > 0, frames.drift.unmeasuredFrames == 0 else {
                fail("scroll drift measured \(frames.drift.measuredFrames) frame pairs, "
                     + "with \(frames.drift.unmeasuredFrames) unmeasurable frame pairs")
            }
            check("Row drift \(up ? "up" : "down") \(place)",
                  "\(frames.drift.measuredFrames) frame pairs, \(frames.drift.exceedingFrames) over 1 pt, "
                  + String(format: "%.3f pt maximum, %.3f pt total absolute drift",
                           frames.drift.maximum, frames.drift.total),
                  value: frames.drift.maximum, budget: Budget.scrollDrift, unit: " pt")
        }
    }

    // MARK: Place

    /// How far `id` settled from where it should be.
    private func describeHold(of id: String?, expectedTop: CGFloat?, in place: BenchmarkPlace?) -> String {
        guard let id, let expectedTop else { return "no first visible row before" }
        guard let top = place?.rows[id]?.minY else {
            let now = place?.firstVisible.map { String(format: "%@ at %.1f pt", $0.id, Double($0.top)) } ?? "nothing"
            return "\(id) is no longer built and \(now) is first visible"
        }
        return String(format: "%@ settled %.1f pt from its place", id, Double(abs(top - expectedTop)))
    }

    /// How far `id` settled from where it should be, or infinity when the place is lost.
    private func drift(of id: String?, expectedTop: CGFloat?, in place: BenchmarkPlace?) -> Double {
        guard let id, let expectedTop, let top = place?.rows[id]?.minY else { return .infinity }
        return Double(abs(top - expectedTop))
    }

    /// Reveals a message about a page and a half older than the oldest loaded, through the same
    /// request a bookmark makes, and reports how far its top settles from `TranscriptReveal.margin`
    /// below the visible top.
    private func measureReveal(in store: ChannelStore) async {
        guard let scroll = transcriptScrollView(), let source = BenchmarkScrollGeometry.source(in: scroll),
              let interaction = source.benchmarkInteraction else { fail("the transcript has no reveal source") }
        guard let oldest = store.messages.first?.sequence, oldest > 150 else {
            fail("\(channelID) has too little older history to reveal. Measure place on history-demo.")
        }
        let sequence = oldest - 150
        _ = await settled()
        let start = CACurrentMediaTime()
        let token = interaction.reveal(sequence: sequence)
        await until("revealing \(sequence) didn't finish", timeout: 20) {
            interaction.revealProgress?.token != token || interaction.revealProgress?.outcome != .loading
        }
        let seconds = CACurrentMediaTime() - start
        let outcome = interaction.revealProgress?.token == token ? interaction.revealProgress?.outcome : nil
        _ = await settled()
        let place = source.benchmarkPlaceSnapshot()
        var offTop = Double.infinity
        if let id = store.messages.first(where: { $0.sequence == sequence })?.id, let rect = place?.rows[id] {
            offTop = Double(abs(rect.minY - TranscriptReveal.margin))
        }
        let landing = offTop.isFinite
            ? String(format: "top %.1f pt from %.0f pt below the visible top", offTop, TranscriptReveal.margin)
            : "not built once settled"
        let result = switch outcome {
        case .revealed: "revealed"
        case .failed(let reason): "failed: \(reason)"
        case .loading, nil: "superseded"
        }
        check("Reveal \(sequence) from \(oldest) loaded",
              "\(result) in \(format(seconds * 1000)), \(landing)",
              value: outcome == .revealed ? offTop : .infinity, budget: Budget.revealTopPoints, unit: " pt")
    }

    /// Narrows the window and widens it back, once following the latest message and once reading
    /// mid-transcript, and reports where the rows sit on the next pass and once settled. These are
    /// programmatic resizes, not a live drag.
    private func measureResize() async {
        guard let window, let meter, let scroll = transcriptScrollView(),
              let source = BenchmarkScrollGeometry.source(in: scroll) else { fail("there's no transcript to resize") }
        let original = window.frame
        let narrow = NSRect(x: original.minX, y: original.minY, width: original.width - 160, height: original.height)
        let gap = await scrollToEnd()
        guard gap < 2 else { fail("the transcript stayed \(Int(gap)) pt from the latest message") }
        for frame in [narrow, original] {
            window.setFrame(frame, display: true)
            _ = await meter.passEnd()
            let next = gapToEnd(scroll)
            _ = await settled()
            let gap = gapToEnd(scroll)
            check("Place following, resized to \(Int(frame.width)) pt",
                  String(format: "%.1f pt from the end on the next pass, %.1f pt once settled", Double(next),
                         Double(gap)),
                  value: Double(gap), budget: Budget.resizeGapPoints, unit: " pt")
        }
        await scrollSteadily(scroll, toTopOffset: offsetFromTop(scroll) / 2)
        for frame in [narrow, original] {
            let reader = source.benchmarkPlaceSnapshot()?.firstVisible
            window.setFrame(frame, display: true)
            _ = await meter.passEnd()
            let next = source.benchmarkPlaceSnapshot()
            _ = await settled()
            let settledPlace = source.benchmarkPlaceSnapshot()
            let moved = reader.flatMap { reader in next?.rows[reader.id].map { abs($0.minY - reader.top) } }
            info("Place reading, resized to \(Int(frame.width)) pt",
                 (moved.map { String(format: "%.1f pt on the next pass, ", Double($0)) } ?? "not built on the next pass, ")
                 + describeHold(of: reader?.id, expectedTop: reader?.top, in: settledPlace))
        }
    }

    /// Drags the window's right edge in and back out twice, one step a display frame, through
    /// AppKit's own live resize.
    private func measureLiveResize(following: Bool, loaded: Int) async {
        guard let window, let meter, let scroll = transcriptScrollView(),
              let source = BenchmarkScrollGeometry.source(in: scroll) else { fail("there's no transcript to resize") }
        _ = await settled()
        let original = window.frame
        let reader = source.benchmarkPlaceSnapshot()?.firstVisible
        meter.reset()
        let cpuStart = Self.mainThreadCPU()
        let drag = LiveResizeDrag(window: window, over: scroll, steps: Self.liveResizeSteps) { [unowned self] in
            following ? gapToEnd(scroll) : 0
        }
        let frames = await drag.run()
        let cpu = (Self.mainThreadCPU() - cpuStart) * 1000
        let busy = meter.busy * 1000, longestGap = meter.longestGap * 1000
        guard frames.liveFrames >= Self.liveResizeSteps.count else {
            fail("the drag resized the window live on only \(frames.liveFrames) of \(Self.liveResizeSteps.count) steps")
        }
        guard abs(window.frame.width - original.width) < 1 else {
            fail("the drag left the window \(Int(window.frame.width)) pt wide, not \(Int(original.width))")
        }
        _ = await settled()
        let place = following
            ? String(format: "%.1f pt from the end at most, %.1f pt once settled", frames.widestGap,
                     gapToEnd(scroll))
            : describeHold(of: reader?.id, expectedTop: reader?.top, in: source.benchmarkPlaceSnapshot())
        info("Live resize \(following ? "following" : "reading") at \(loaded) loaded",
             "\(frames.dropped) of \(frames.count) frames dropped, \(format(frames.longest * 1000)) longest frame, "
             + "\(format(longestGap)) longest main-thread gap, \(format(busy)) busy over \(format(frames.seconds * 1000)), "
             + "\(format(busy / Double(Self.liveResizeSteps.count))) busy a drag step, \(format(cpu)) main-thread CPU, \(place)")
    }

    /// Points the right edge moves inward, then back, once a frame. A person's drag runs about
    /// 4 pt a frame.
    static let liveResizeSteps: [CGFloat] = {
        let inward = (1...80).map { -CGFloat($0) * 4 }
        return inward + inward.reversed().dropFirst() + [0] + inward + inward.reversed().dropFirst() + [0]
    }()

    /// Moves to `offset` until lazy row layout stops moving it.
    private func scrollSteadily(_ scroll: NSScrollView, toTopOffset offset: Double) async {
        var steady = 0
        for _ in 0..<40 where steady < 2 {
            move(scroll, toTopOffset: offset)
            _ = await settled(quiet: 0.3)
            steady = abs(offsetFromTop(scroll) - offset) < 2 ? steady + 1 : 0
        }
        guard steady == 2 else { fail("the transcript didn't stay at \(Int(offset)) pt") }
    }

    /// Moves the window to the corner of its screen farthest from the parked pointer when it would
    /// otherwise open under it. A screen too small to avoid it keeps the window where it opened, and
    /// the results say where the pointer was.
    private func placeAwayFromPointer() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let pointer = NSEvent.mouseLocation
        guard BenchmarkWindowPlacement.covers(window.frame, pointer),
              let origin = BenchmarkWindowPlacement.origin(awayFrom: pointer, size: window.frame.size,
                                                           in: screen.visibleFrame) else { return }
        window.setFrameOrigin(origin)
    }

    /// Moves the window where its right edge, through the whole drag, stays clear of the screen's
    /// edges and middle, which macOS tiling snaps a dragged edge to, and the window stays clear of
    /// the pointer.
    private func placeForLiveResize() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        guard let origin = BenchmarkWindowPlacement.origin(
            dragging: window.frame.size, inward: -(Self.liveResizeSteps.min() ?? 0),
            awayFrom: NSEvent.mouseLocation, in: screen.visibleFrame) else {
            fail("the window can't sit clear of the pointer with its dragged edge clear of where macOS tiling "
                 + "snaps it. Park the pointer nearer a corner of the screen and run it again.")
        }
        window.setFrameOrigin(origin)
    }

    /// Whether the person's pointer rests over the transcript, where hover tracks the rows that
    /// scroll under it.
    private func pointerIsOver(_ scroll: NSScrollView) -> Bool {
        guard let window else { return false }
        let pointer = NSEvent.mouseLocation
        return window.convertToScreen(scroll.convert(scroll.bounds, to: nil)).contains(pointer)
            && NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    private func keyWindow() async {
        await load(channelID)
        guard let window, let store = store(channelID) else { return }
        // bun run benchmark opens this scenario in front, so the app may already be active.
        info("Before key activation", keyWindowDiagnostics(window))
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        info("After key activation request", keyWindowDiagnostics(window))
        let deadline = CACurrentMediaTime() + 10
        while !BenchmarkKeyWindowState.capture(window).canMeasure {
            guard CACurrentMediaTime() < deadline else {
                fail("the key scenario needs an active, visible, uncovered window. \(keyWindowDiagnostics(window))")
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        info("Key window ready", keyWindowDiagnostics(window))
        header()
        func working() -> Int {
            store.roster.count(where: { store.presence[$0.id]?.state == "working" })
        }
        await measureKeyWindow(window, label: "Key window with \(working()) working agents")
        await setWorking(Self.manyWorking)
        await until("\(Self.manyWorking) agents didn't start working") { working() >= Self.manyWorking }
        await measureKeyWindow(window, label: "Key window with \(working()) working agents")
    }

    /// Measures the process's CPU only while its active, key window remains exposed.
    private func measureKeyWindow(_ window: NSWindow, label: String) async {
        guard let meter else { return }
        // Work on every frame never settles, and that's what this measures, so it waits a fixed time
        // for anything that starts when the window becomes key or a row appears.
        try? await Task.sleep(for: .seconds(5))
        requireMeasurableKeyWindow(window)
        let validate: @Sendable (Notification) -> Void = { [weak self, weak window] note in
            let closing = note.name == NSWindow.willCloseNotification
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                if closing { self.fail("the key scenario's window closed during measurement") }
                self.requireMeasurableKeyWindow(window)
            }
        }
        let notifications: [(Notification.Name, NSObject)] = [
            (NSWindow.didResignKeyNotification, window),
            (NSWindow.didChangeOcclusionStateNotification, window),
            (NSWindow.didMiniaturizeNotification, window),
            (NSWindow.willCloseNotification, window),
            (NSApplication.didResignActiveNotification, NSApp),
            (NSApplication.didHideNotification, NSApp),
        ]
        let observers = notifications.map { name, object in
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main, using: validate)
        }
        defer { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
        meter.reset()
        let start = CACurrentMediaTime()
        let process = Self.processCPU()
        let main = Self.mainThreadCPU()
        try? await Task.sleep(for: .seconds(Self.keyWindowSeconds))
        let seconds = CACurrentMediaTime() - start
        requireMeasurableKeyWindow(window)
        let percent = (Self.processCPU() - process) / seconds * 100
        check(label, String(format: "%.1f%% CPU, %.1f%% on the main thread, %.1f wakeups a second, over %.0f s",
                            percent, (Self.mainThreadCPU() - main) / seconds * 100, Double(meter.passes) / seconds,
                            seconds),
              value: percent, budget: Budget.keyWindowCPU, unit: "%")
    }

    private func requireMeasurableKeyWindow(_ window: NSWindow) {
        guard BenchmarkKeyWindowState.capture(window).canMeasure else {
            fail("the key scenario lost its active, visible, uncovered window. \(keyWindowDiagnostics(window))")
        }
    }

    private func keyWindowDiagnostics(_ window: NSWindow) -> String {
        let state = BenchmarkKeyWindowState.capture(window)
        let policy = NSRunningApplication.current.activationPolicy.rawValue
        let appWindows = NSApp.windows.map {
            "\($0.windowNumber):\(BenchmarkKeyWindowState.capture($0))"
        }.joined(separator: "; ")
        let server: String
        if let records = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] {
            let own = records.filter { ($0[kCGWindowOwnerPID as String] as? Int) == Int(getpid()) }
            server = own.isEmpty ? "no WindowServer records for pid \(getpid())" : own.map {
                let number = String(describing: $0[kCGWindowNumber as String] ?? "unknown number")
                let onscreen = String(describing: $0[kCGWindowIsOnscreen as String] ?? "unknown visibility")
                let owner = String(describing: $0[kCGWindowOwnerName as String] ?? "unknown owner")
                return "\(number):onscreen=\(onscreen), owner=\(owner)"
            }.joined(separator: "; ")
        } else {
            server = "WindowServer list unavailable"
        }
        return "\(state), policy=\(policy), window=\(window.windowNumber), frame=\(window.frame), "
            + "app windows=[\(appWindows)], WindowServer=[\(server)]"
    }

    /// Asks the fixture to make `count` agents working, adding members when the channel has fewer.
    private func setWorking(_ count: Int) async {
        guard let api = model?.api,
              var components = URLComponents(url: api.baseURL, resolvingAgainstBaseURL: false) else { fail("there's no server") }
        components.path = "/perf/working"
        components.queryItems = [.init(name: "channel", value: channelID), .init(name: "count", value: "\(count)")]
        guard let url = components.url else { fail("there's no server") }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                fail("\(api.baseURL.absoluteString) can't set working agents: "
                     + "\(String(decoding: data, as: UTF8.self)). Run it against bun run demo:perf.")
            }
        } catch {
            fail("\(api.baseURL.absoluteString) can't set working agents: \(error.localizedDescription). "
                 + "Run it against bun run demo:perf.")
        }
    }

    // MARK: Waiting

    private func store(_ id: String) -> ChannelStore? { model?.catalog?.channel(id: id) }

    private func load(_ id: String) async {
        await until("\(id) didn't load") { [weak self] in
            guard let store = self?.store(id) else { return false }
            return store.isLoaded && store.phase.isConnected
        }
    }

    private func arrival(of sequence: Int, in store: ChannelStore, timeout: Double = 30) async {
        await until("message \(sequence) didn't arrive", timeout: timeout) {
            (store.messages.last?.sequence ?? 0) >= sequence
        }
    }

    /// Waits until `condition` holds, checking again only when something it reads changes, so the
    /// wait itself doesn't wake the main thread.
    private func until(_ failure: String, timeout: Double = 30, _ condition: @escaping @MainActor () -> Bool) async {
        let deadline = CACurrentMediaTime() + timeout
        while !condition() {
            let remaining = deadline - CACurrentMediaTime()
            guard remaining > 0 else { fail(failure) }
            let signal = Signal()
            await withCheckedContinuation { continuation in
                signal.continuation = continuation
                withObservationTracking { _ = condition() } onChange: { Task { @MainActor in signal.fire() } }
                signal.timeout = Task.detached {
                    try? await Task.sleep(for: .seconds(remaining))
                    if !Task.isCancelled { await signal.fire() }
                }
            }
        }
    }

    /// Waits until no pass over a millisecond has run for `quiet` seconds, and returns when the last
    /// one ended.
    private func settled(quiet: Double = 0.5) async -> CFTimeInterval {
        guard let meter else { return CACurrentMediaTime() }
        // A change can resume the benchmark partway through the pass that applies it, so that
        // pass's work counts only once it ends.
        _ = await meter.passEnd()
        let deadline = CACurrentMediaTime() + 60
        while true {
            let wait = meter.lastWorkEnded + quiet - CACurrentMediaTime()
            guard wait > 0 else { return meter.lastWorkEnded }
            guard CACurrentMediaTime() < deadline else { fail("the main thread didn't settle for a minute") }
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    /// Asks the fixture to stream `count` agent messages and returns the last one's sequence.
    private func stream(_ count: Int, every interval: Int = 0) async -> Int {
        guard let api = model?.api,
              var components = URLComponents(url: api.baseURL, resolvingAgainstBaseURL: false) else { fail("there's no server") }
        components.path = "/perf/messages"
        components.queryItems = [.init(name: "channel", value: channelID), .init(name: "count", value: "\(count)"),
                                 .init(name: "interval", value: "\(interval)")]
        guard let url = components.url else { fail("there's no server") }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        struct Streamed: Decodable { let first: Int, last: Int }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                fail("\(api.baseURL.absoluteString) can't stream benchmark messages: "
                     + "\(String(decoding: data, as: UTF8.self)). Run it against bun run demo:perf.")
            }
            return try JSONDecoder().decode(Streamed.self, from: data).last
        } catch {
            fail("\(api.baseURL.absoluteString) can't stream benchmark messages: \(error.localizedDescription). "
                 + "Run it against bun run demo:perf.")
        }
    }

    // MARK: Transcript scrolling

    /// The tallest scroll view in the window is the transcript's.
    private func transcriptScrollView() -> NSScrollView? {
        var found: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView { found.append(scroll) }
            view.subviews.forEach(visit)
        }
        if let content = window?.contentView { visit(content) }
        return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    /// Moves the visible top `offset` points below the start of the content.
    private func move(_ scroll: NSScrollView, toTopOffset offset: Double) {
        guard let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let y = document.isFlipped ? offset - scroll.contentInsets.top
            : document.frame.height - clip.bounds.height - offset
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    /// How far the visible top sits below the start of the content.
    private func offsetFromTop(_ scroll: NSScrollView) -> Double {
        guard let document = scroll.documentView else { return .infinity }
        let clip = scroll.contentView.bounds
        return document.isFlipped ? clip.minY + scroll.contentInsets.top
            : document.frame.height - clip.maxY
    }

    /// How far the transcript's visible bottom sits above the end of its content.
    private func gapToEnd(_ scroll: NSScrollView) -> Double {
        guard let document = scroll.documentView else { return .infinity }
        let clip = scroll.contentView.bounds
        return document.isFlipped ? document.frame.height + scroll.contentInsets.bottom - clip.maxY
            : clip.minY + scroll.contentInsets.bottom
    }

    /// Scrolls to the end until lazy row layout stops moving it, and returns the gap left.
    private func scrollToEnd() async -> Double {
        guard let scroll = transcriptScrollView(), let document = scroll.documentView else { return .infinity }
        var atEnd = 0
        for _ in 0..<40 where atEnd < 3 {
            let clip = scroll.contentView
            let end = document.isFlipped ? document.frame.height - clip.bounds.height + scroll.contentInsets.bottom
                : -scroll.contentInsets.bottom
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: end))
            scroll.reflectScrolledClipView(clip)
            try? await Task.sleep(for: .milliseconds(100))
            _ = await settled(quiet: 0.3)
            atEnd = gapToEnd(scroll) < 2 ? atEnd + 1 : 0
        }
        return gapToEnd(scroll)
    }

    // MARK: Reporting

    private func header() {
        let rate = window?.screen?.maximumFramesPerSecond ?? 60
        let visible = window?.occlusionState.contains(.visible) == true
        emit("Benchmark \(scenario.rawValue) on \(channelID): \(rate) Hz display, window \(visible ? "visible" : "covered")")
    }

    private func check(_ name: String, _ detail: String, value: Double, budget: Double, unit: String = " ms") {
        emit("  \(name): \(detail) (budget \(String(format: "%g", budget))\(unit)) \(value <= budget ? "ok" : "OVER")")
    }

    private func info(_ name: String, _ detail: String) {
        emit("  \(name): \(detail)")
    }

    private func emit(_ line: String) {
        print(line)
        fflush(stdout)
    }

    private func format(_ milliseconds: Double) -> String { String(format: "%.1f ms", milliseconds) }

    private func median(_ sorted: [Double]) -> Double { sorted.isEmpty ? 0 : sorted[sorted.count / 2] }

    private func fail(_ reason: String) -> Never {
        FileHandle.standardError.write(Data("Benchmark failed: \(reason)\n".utf8))
        exit(EXIT_FAILURE)
    }

    /// Every thread's user and system CPU time, in seconds.
    private static func processCPU() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    }

    /// The main thread's user and system CPU time, in seconds.
    private static func mainThreadCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let thread = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, thread) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000
            + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000
    }

}

struct BenchmarkKeyWindowState: Equatable, Sendable, CustomStringConvertible {
    let active: Bool
    let hidden: Bool
    let key: Bool
    let visible: Bool
    let miniaturized: Bool
    let exposed: Bool

    var canMeasure: Bool { active && !hidden && key && visible && !miniaturized && exposed }
    var description: String {
        "active=\(active), hidden=\(hidden), key=\(key), visible=\(visible), "
            + "miniaturized=\(miniaturized), exposed=\(exposed)"
    }

    @MainActor
    static func capture(_ window: NSWindow) -> Self {
        .init(active: NSApp.isActive, hidden: NSApp.isHidden, key: window.isKeyWindow,
              visible: window.isVisible, miniaturized: window.isMiniaturized,
              exposed: window.occlusionState.contains(.visible))
    }
}

/// Where the benchmark window goes relative to the person's parked pointer, in screen coordinates.
enum BenchmarkWindowPlacement {
    /// How far past a frame the pointer must rest to be clear of it, beyond the window's resize edge.
    static let margin: CGFloat = 16

    static func covers(_ frame: CGRect, _ pointer: CGPoint) -> Bool {
        frame.insetBy(dx: -margin, dy: -margin).contains(pointer)
    }

    /// How far a dragged edge stays from the screen's edges and middle, where macOS tiling snaps it.
    static let snapClearance: CGFloat = 64

    /// The origin, at a corner of `visible`, that keeps a window of `size` farthest from the
    /// pointer, or nil when every corner covers it.
    static func origin(awayFrom pointer: CGPoint, size: CGSize, in visible: CGRect) -> CGPoint? {
        guard size.width <= visible.width, size.height <= visible.height else { return nil }
        return farthest(from: pointer, at: [visible.minX, visible.maxX - size.width], size: size, in: visible)
    }

    /// The origin that keeps a window of `size` farthest from the pointer while its right edge, dragged
    /// up to `inward` points in and back, stays `snapClearance` from the edges and middle of `visible`,
    /// or nil when there's no such place.
    static func origin(dragging size: CGSize, inward: CGFloat, awayFrom pointer: CGPoint,
                       in visible: CGRect) -> CGPoint? {
        guard size.height <= visible.height else { return nil }
        let lowest = visible.minX + snapClearance, highest = visible.maxX - snapClearance - size.width
        // The edge's whole travel stays left of the middle, or right of it.
        let spans = [(lowest, min(highest, visible.midX - snapClearance - size.width)),
                     (max(lowest, visible.midX + snapClearance + inward - size.width), highest)]
        return farthest(from: pointer, at: spans.filter { $0.0 <= $0.1 }.flatMap { [$0.0, $0.1] }, size: size,
                        in: visible)
    }

    /// The origin at one of `xs`, against the bottom or top of `visible`, that keeps a window of
    /// `size` farthest from the pointer, or nil when every one covers it.
    private static func farthest(from pointer: CGPoint, at xs: [CGFloat], size: CGSize,
                                 in visible: CGRect) -> CGPoint? {
        let origins = xs.flatMap { x in [visible.minY, visible.maxY - size.height].map { CGPoint(x: x, y: $0) } }
        func distance(_ origin: CGPoint) -> CGFloat {
            hypot(origin.x + size.width / 2 - pointer.x, origin.y + size.height / 2 - pointer.y)
        }
        return origins.filter { !covers(CGRect(origin: $0, size: size), pointer) }
            .max { distance($0) < distance($1) }
    }

    /// The origin that centers `target`, in window coordinates, under the pointer while a window of
    /// `size` stays inside `visible`, or nil when the pointer can't rest inside `target` there.
    static func origin(centering target: CGRect, under pointer: CGPoint, size: CGSize,
                       in visible: CGRect) -> CGPoint? {
        guard size.width <= visible.width, size.height <= visible.height else { return nil }
        let origin = CGPoint(x: min(max(pointer.x - target.midX, visible.minX), visible.maxX - size.width),
                             y: min(max(pointer.y - target.midY, visible.minY), visible.maxY - size.height))
        let placed = target.offsetBy(dx: origin.x, dy: origin.y)
        return placed.insetBy(dx: margin, dy: margin).contains(pointer) ? origin : nil
    }
}

/// Row tops in viewport coordinates, increasing downward, including nearby rows for handoffs.
struct BenchmarkScrollGeometry: Equatable, Sendable {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("--benchmark")

    var firstVisibleRow: String
    var rowTops: [String: CGFloat]

    @MainActor
    static func source(in scroll: NSScrollView) -> (any BenchmarkScrollGeometrySource)? {
        func find(in view: NSView) -> (any BenchmarkScrollGeometrySource)? {
            guard view === scroll || !(view is NSScrollView) else { return nil }
            if let source = view as? any BenchmarkScrollGeometrySource { return source }
            if let table = view as? NSTableView {
                return BenchmarkTableScrollGeometry(table: table, scroll: scroll)
            }
            for child in view.subviews {
                if let source = find(in: child) { return source }
            }
            return nil
        }
        return find(in: scroll)
    }
}

/// Every built message's frame in viewport coordinates.
struct BenchmarkPlace: Sendable {
    var rows: [String: CGRect]
    var viewportHeight: CGFloat

    var firstVisible: (id: String, top: CGFloat)? {
        rows.filter { $0.value.maxY > 0 && $0.value.minY < viewportHeight }
            .min { ($0.value.minY, $0.key) < ($1.value.minY, $1.key) }
            .map { ($0.key, $0.value.minY) }
    }
}

struct BenchmarkScrollDelivery: Equatable, Sendable {
    var postedEvents = 0
    var deliveredEvents = 0
    var postedDelta: CGFloat = 0
    var deliveredDelta: CGFloat = 0
    var creationFailures = 0
    var observationFailures = 0

    var matches: Bool {
        creationFailures == 0 && observationFailures == 0 && postedEvents > 0 && postedEvents == deliveredEvents
            && postedDelta.isFinite && postedDelta == deliveredDelta
    }

    func matchesNativeTravel(_ movement: CGFloat) -> Bool {
        matches && movement.isFinite && abs(movement - deliveredDelta) <= 0.000_001
    }
}

@MainActor
protocol BenchmarkScrollGeometrySource: AnyObject {
    func benchmarkScrollGeometry() -> BenchmarkScrollGeometry?
    func benchmarkPlaceSnapshot() -> BenchmarkPlace?
    var benchmarkInteraction: ChannelInteraction? { get }
}

extension BenchmarkScrollGeometrySource {
    func benchmarkPlaceSnapshot() -> BenchmarkPlace? { nil }
    var benchmarkInteraction: ChannelInteraction? { nil }
}

@MainActor
final class BenchmarkTableScrollGeometry: BenchmarkScrollGeometrySource {
    private weak var table: NSTableView?
    private weak var scroll: NSScrollView?
    private let rowCount: Int

    init(table: NSTableView, scroll: NSScrollView) {
        self.table = table
        self.scroll = scroll
        rowCount = table.numberOfRows
    }

    func benchmarkScrollGeometry() -> BenchmarkScrollGeometry? {
        // Scroll fixtures never reorder rows. A structural change invalidates their native indices.
        guard let table, let scroll, table.isFlipped, table.numberOfRows == rowCount else { return nil }
        let clip = table.convert(scroll.contentView.bounds, from: scroll.contentView)
        let top = clip.minY + scroll.contentInsets.top
        let height = clip.height - scroll.contentInsets.top - scroll.contentInsets.bottom
        guard top.isFinite, height.isFinite, height > 0 else { return nil }
        let nearby = CGRect(x: 0, y: top - height, width: table.bounds.width, height: height * 3)
        let range = table.rows(in: nearby)
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        var tops: [String: CGFloat] = [:]
        var first: String?
        for row in range.location..<min(rowCount, range.upperBound) {
            let rect = table.rect(ofRow: row)
            guard rect.minY.isFinite, rect.height.isFinite, rect.height > 0 else { return nil }
            let id = "table-row-\(row)"
            tops[id] = rect.minY - top
            if first == nil, rect.maxY > top, rect.minY < top + height { first = id }
        }
        guard let first else { return nil }
        return .init(firstVisibleRow: first, rowTops: tops)
    }
}

@MainActor
private final class BenchmarkNativeScrollControl: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let window: NSWindow
    private let rows: Int

    init(frame: CGRect, rows: Int) {
        self.rows = rows
        window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Native table scroll control"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: frame.size))
        scroll.hasVerticalScroller = true
        let table = NSTableView(frame: CGRect(x: 0, y: 0, width: frame.width, height: CGFloat(rows) * 400))
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.rowHeight = 400
        table.selectionHighlightStyle = .none
        let column = NSTableColumn(identifier: .init("message"))
        column.width = frame.width
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        window.contentView = scroll
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("control-row")
        let label = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField
            ?? NSTextField(labelWithString: "")
        label.identifier = identifier
        label.stringValue = "Native control row \(row + 1)"
        return label
    }
}

struct BenchmarkScrollDrift: Equatable, Sendable {
    private var previous: BenchmarkScrollGeometry?
    private var hasSampled = false
    private(set) var measuredFrames = 0
    private(set) var unmeasuredFrames = 0
    private(set) var exceedingFrames = 0
    private(set) var maximum = 0.0
    private(set) var total = 0.0

    /// A positive wheel delta moves a row downward. Input still queued for delivery is not included.
    mutating func sample(_ current: BenchmarkScrollGeometry?, scrollDelta: CGFloat) {
        defer {
            previous = current
            hasSampled = true
        }
        guard hasSampled else { return }
        guard let previous, let current, scrollDelta.isFinite,
              previous.rowTops[previous.firstVisibleRow]?.isFinite == true,
              current.rowTops[current.firstVisibleRow]?.isFinite == true else {
            unmeasuredFrames += 1
            return
        }
        let id = current.rowTops[previous.firstVisibleRow] != nil
            ? previous.firstVisibleRow : current.firstVisibleRow
        guard let before = previous.rowTops[id], let after = current.rowTops[id],
              before.isFinite, after.isFinite else {
            unmeasuredFrames += 1
            return
        }
        let drift = Double(abs(after - before - scrollDelta))
        measuredFrames += 1
        if drift > PerformanceBenchmark.Budget.scrollDrift { exceedingFrames += 1 }
        maximum = max(maximum, drift)
        total += drift
    }
}

/// One steady scroll over `scroll`, a step each display frame, of unphased wheel input through the
/// app-local queue. Each step covers the time since the last frame, so a late frame scrolls further,
/// as the coalesced events of a held-up gesture do.
@MainActor
private final class WheelGesture: NSObject {
    struct Frames {
        /// Display frames the gesture spanned, including the ones it dropped.
        var count = 0
        var dropped = 0
        var longest: CFTimeInterval = 0
        var seconds: CFTimeInterval = 0
        var duration: CFTimeInterval = 1.0 / 60
        var over50 = 0
        var longFrames: [(at: CFTimeInterval, ms: Double)] = []
        var drift = BenchmarkScrollDrift()
        var delivery = BenchmarkScrollDelivery()
    }

    private weak var window: NSWindow?
    private weak var scroll: NSScrollView?
    private let geometry: (any BenchmarkScrollGeometrySource)?
    /// Points a second. Positive scrolls toward the top.
    private let speed: Double
    private let distance: Double
    private let stop: @MainActor () -> Bool
    private(set) var scrolled = 0.0
    private var frames = Frames()
    private var link: CADisplayLink?
    private var first: CFTimeInterval?
    private var last: CFTimeInterval?
    private var carried = 0.0
    private var finished: CheckedContinuation<Void, Never>?
    private var endedAt: CFTimeInterval?
    private var pendingLateTime: CFTimeInterval?
    private var sampledScroll: CGFloat = 0
    private var finishAfterLateSample = false

    init(window: NSWindow, over scroll: NSScrollView, geometry: (any BenchmarkScrollGeometrySource)?,
         speed: Double, distance: Double, stop: @escaping @MainActor () -> Bool) {
        self.window = window
        self.scroll = scroll
        self.geometry = geometry
        self.speed = speed
        self.distance = distance
        self.stop = stop
    }

    func run() async -> Frames {
        guard let scroll else { return frames }
        let stopObserving = observeDelivery()
        defer { stopObserving() }
        if let geometry { frames.drift.sample(geometry.benchmarkScrollGeometry(), scrollDelta: 0) }
        let lateObserver: CFRunLoopObserver?
        if geometry != nil {
            let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
            guard let observer = CFRunLoopObserverCreateWithHandler(
                nil, activities, true, CFIndex.max - 1, { [weak self] _, _ in
                MainActor.assumeIsolated { self?.sampleAtEndOfLoop() }
            }) else {
                FileHandle.standardError.write(Data("Benchmark failed: couldn't install the end-of-loop sampler\n".utf8))
                exit(EXIT_FAILURE)
            }
            lateObserver = observer
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        } else {
            lateObserver = nil
        }
        defer {
            if let lateObserver { CFRunLoopRemoveObserver(CFRunLoopGetMain(), lateObserver, .commonModes) }
        }
        let link = scroll.displayLink(target: self, selector: #selector(tick(_:)))
        let rate = Float(scroll.window?.screen?.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        self.link = link
        await withCheckedContinuation { finished = $0 }
        link.invalidate()
        return frames
    }

    private func observeDelivery() -> () -> Void {
        guard let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window === self.window {
                    self.frames.delivery.deliveredEvents += 1
                    self.frames.delivery.deliveredDelta += event.scrollingDeltaY
                    if !event.phase.isEmpty { self.frames.delivery.observationFailures += 1 }
                }
            }
            return event
        }) else {
            FileHandle.standardError.write(Data("Benchmark failed: couldn't observe app-local wheel delivery\n".utf8))
            exit(EXIT_FAILURE)
        }
        return { NSEvent.removeMonitor(monitor) }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard finished != nil else { return }
        if geometry != nil { pendingLateTime = link.timestamp }
        let now = link.timestamp
        frames.duration = link.targetTimestamp - link.timestamp
        let elapsed = last.map { now - $0 } ?? frames.duration
        if last != nil {
            let spanned = max(1, Int((elapsed / frames.duration).rounded()))
            frames.count += spanned
            frames.dropped += spanned - 1
            frames.longest = max(frames.longest, elapsed)
            if elapsed > 0.05 { frames.over50 += 1 }
            if elapsed > 0.034 { frames.longFrames.append((now - (first ?? now), elapsed * 1000)) }
            frames.seconds = now - (first ?? now)
        } else {
            first = now
        }
        last = now
        if let endedAt {
            if frames.delivery.matches || now - endedAt >= 2 {
                if geometry != nil { finishAfterLateSample = true } else { finish() }
            }
            return
        }
        guard scrolled < distance, !stop() else {
            post(delta: 0)
            endedAt = now
            return
        }
        let step = speed * elapsed + carried
        let whole = min(abs(step.rounded(.towardZero)), distance - scrolled).rounded(.up)
        carried = step - whole * (speed < 0 ? -1 : 1)
        post(delta: Int32(whole * (speed < 0 ? -1 : 1)))
        scrolled += whole
    }

    private func finish() {
        finished?.resume()
        finished = nil
    }

    private func sampleAtEndOfLoop() {
        guard pendingLateTime != nil, let geometry else { return }
        pendingLateTime = nil
        frames.drift.sample(geometry.benchmarkScrollGeometry(), scrollDelta: frames.delivery.deliveredDelta - sampledScroll)
        sampledScroll = frames.delivery.deliveredDelta
        if finishAfterLateSample { finish() }
    }

    private func post(delta: Int32) {
        guard let window, let scroll,
              let posted = BenchmarkWheelEvent.make(
                  delta: delta,
                  location: scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil),
                  windowNumber: window.windowNumber) else {
            frames.delivery.creationFailures += 1
            return
        }
        frames.delivery.postedEvents += 1
        frames.delivery.postedDelta += posted.scrollingDeltaY
        NSApp.postEvent(posted, atStart: false)
    }
}

/// Presses the window's right edge and drags it through `steps` from the app-local event queue, one
/// step a display frame, so AppKit runs its own live-resize tracking. The real pointer never moves.
@MainActor
private final class LiveResizeDrag: NSObject {
    struct Frames {
        var count = 0
        var dropped = 0
        var longest: CFTimeInterval = 0
        var seconds: CFTimeInterval = 0
        var liveFrames = 0
        var widestGap = 0.0
    }

    private weak var window: NSWindow?
    private weak var scroll: NSScrollView?
    private let steps: [CGFloat]
    private let gap: @MainActor () -> Double
    private var frames = Frames()
    private var next = 0
    private var first: CFTimeInterval?
    private var last: CFTimeInterval?
    private var anchor = NSPoint.zero
    private var finished: CheckedContinuation<Frames, Never>?

    init(window: NSWindow, over scroll: NSScrollView, steps: [CGFloat], gap: @escaping @MainActor () -> Double) {
        self.window = window
        self.scroll = scroll
        self.steps = steps
        self.gap = gap
    }

    func run() async -> Frames {
        guard let window, let scroll else { return frames }
        anchor = NSPoint(x: window.frame.width - 1, y: window.frame.height / 2)
        post(.leftMouseDown, at: anchor)
        // AppKit's live resize starts on the first drag that moves the pointer and measures the edge
        // from there, so a 1 pt grab comes first and every step is relative to where it left the pointer.
        anchor.x -= 1
        post(.leftMouseDragged, at: anchor)
        let link = scroll.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        let frames = await withCheckedContinuation { finished = $0 }
        link.invalidate()
        return frames
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let finished else { return }
        let now = link.timestamp
        let duration = link.targetTimestamp - link.timestamp
        if let last {
            let spanned = max(1, Int(((now - last) / duration).rounded()))
            frames.count += spanned
            frames.dropped += spanned - 1
            frames.longest = max(frames.longest, now - last)
            frames.seconds = now - (first ?? now)
        } else {
            first = now
        }
        last = now
        if window?.inLiveResize == true { frames.liveFrames += 1 }
        frames.widestGap = max(frames.widestGap, gap())
        guard next < steps.count else {
            post(.leftMouseUp, at: NSPoint(x: anchor.x + (steps.last ?? 0), y: anchor.y))
            self.finished = nil
            finished.resume(returning: frames)
            return
        }
        post(.leftMouseDragged, at: NSPoint(x: anchor.x + steps[next], y: anchor.y))
        next += 1
    }

    private func post(_ type: NSEvent.EventType, at location: NSPoint) {
        guard let window, let event = NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1) else { return }
        NSApp.postEvent(event, atStart: false)
    }
}

enum BenchmarkWheelEvent {
    /// Quartz's scroll event can't name a window, so its fields move onto an AppKit event that does.
    static func make(delta: Int32, location: NSPoint, windowNumber: Int) -> NSEvent? {
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: delta, wheel2: 0, wheel3: 0),
              let event = NSEvent.mouseEvent(
                  with: .mouseMoved, location: location, modifierFlags: [],
                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                  context: nil, eventNumber: 0, clickCount: 0, pressure: 0)?.cgEvent else { return nil }
        event.type = .scrollWheel
        for field in Self.integerFields { event.setIntegerValueField(field, value: wheel.getIntegerValueField(field)) }
        for field in Self.fractionalFields { event.setDoubleValueField(field, value: wheel.getDoubleValueField(field)) }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
        return NSEvent(cgEvent: event)
    }

    /// Pixel delta fields consumed by AppKit. 101, 126 and 142 have no public names.
    private static let integerFields: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventIsContinuous,
                                                        .scrollWheelEventPointDeltaAxis1]
        + [101].compactMap { CGEventField(rawValue: $0) }
    private static let fractionalFields: [CGEventField] = [.scrollWheelEventFixedPtDeltaAxis1]
        + [126, 142].compactMap { CGEventField(rawValue: $0) }
}

/// Resumes one wait once, whether a change or its timeout comes first.
@MainActor
private final class Signal {
    var continuation: CheckedContinuation<Void, Never>?
    var timeout: Task<Void, Never>?

    func fire() {
        timeout?.cancel()
        continuation?.resume()
        continuation = nil
    }
}

/// Times each pass of the main run loop, from waking until it's about to sleep again, and each frame
/// gap, from waking or exiting until the next exit or sleep.
@MainActor
private final class MainRunLoopMeter {
    private(set) var busy: Double = 0
    private(set) var passes = 0
    /// The longest pass. Main can stay awake through many frames when work keeps arriving.
    private(set) var longestSpan: Double = 0
    /// The longest stretch without a chance to draw. Core Animation commits as the run loop exits
    /// and before it sleeps, and AppKit dispatches each event between an exit and the next entry.
    private(set) var longestGap: Double = 0
    /// When the last pass over a millisecond ended.
    private(set) var lastWorkEnded = CACurrentMediaTime()
    /// The meter starts partway through a pass, which counts from then.
    private var wokeAt: CFTimeInterval? = CACurrentMediaTime()
    private var gapStart: CFTimeInterval? = CACurrentMediaTime()
    private var callbacks: [(CFTimeInterval) -> Void] = []

    init() {
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, .min) {
            [weak self] _, _ in
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                self?.wokeAt = now
                self?.gapStart = now
            }
        }
        // The highest order runs after AppKit and SwiftUI have committed the pass's drawing.
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) {
            [weak self] _, _ in
            MainActor.assumeIsolated { self?.passEnded() }
        }
        // Also after Core Animation's commit, so a gap includes the commit that ends it.
        let exit = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.exit.rawValue, true, .max) {
            [weak self] _, _ in
            MainActor.assumeIsolated { self?.gapEnded(startingAnother: true) }
        }
        for observer in [wake, sleep, exit] { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
    }

    func reset() {
        busy = 0
        passes = 0
        longestSpan = 0
        longestGap = 0
    }

    /// When the current pass ends.
    func passEnd() async -> CFTimeInterval {
        await withCheckedContinuation { continuation in callbacks.append { continuation.resume(returning: $0) } }
    }

    private func gapEnded(startingAnother: Bool) {
        let now = CACurrentMediaTime()
        if let gapStart { longestGap = max(longestGap, now - gapStart) }
        gapStart = startingAnother ? now : nil
    }

    private func passEnded() {
        gapEnded(startingAnother: false)
        let now = CACurrentMediaTime()
        if let wokeAt {
            let duration = now - wokeAt
            busy += duration
            passes += 1
            longestSpan = max(longestSpan, duration)
            if duration > 0.001 { lastWorkEnded = now }
        }
        wokeAt = nil
        let pending = callbacks
        callbacks = []
        for callback in pending { callback(now) }
    }
}
#endif
