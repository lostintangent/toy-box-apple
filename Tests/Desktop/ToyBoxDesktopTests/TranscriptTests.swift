import AppKit
@testable import ToyBoxClient
import ToyBoxIntelligence
import ToyBoxKit
import Foundation
import ImageIO
import SwiftUI
import ToyBoxUI
import Synchronization
import Testing
import UniformTypeIdentifiers
import VisionKit
@testable import ToyBoxDesktop
import ToyBoxTesting

private let transcriptTimingTestsEnabled = ProcessInfo.processInfo.environment["TOY_BOX_TEST_TRANSCRIPT_TIMING"] == "1"

@Suite("Transcript rendering and visibility")
struct TranscriptTests {
    /// Every addressed agent message carries Show More, so an AppKit button there costs every arrival.
    @MainActor
    @Test func showMoreIsNoAppKitControl() throws {
        let lead = ChannelAgent.lead(id: "lead")
        let moss = ChannelAgent(id: "moss", name: "Moss")
        let long = "@moss " + Array(repeating: "A line that wraps across the bubble.", count: 30).joined(separator: "\n")
        let message = ChannelMessage(id: "m1", sequence: 1, timestamp: "2026-10-25T12:00:00Z",
                                     sender: .agent("lead"), content: .text(long))
        let rows = TranscriptRowBuilder().rows([message], lead: lead, members: [moss],
                                               calendar: Calendar(identifier: .gregorian))
        guard case .agent(_, let entries) = rows[0].content else { Issue.record("no agent row"); return }
        #expect(entries[0].collapsible)
        let api = try ChannelAPI(serverURL: "https://show-more.invalid")
        for expanded in [false, true] {
            let host = NSHostingView(rootView: TranscriptAgentMessage(
                entry: entries[0], agent: lead, agents: [lead, moss], channelID: "show-more", api: api, interaction: ChannelInteraction(),
                statusReactions: [], expanded: expanded, onSetExpanded: { _, _ in }).frame(width: 500))
            host.frame = NSRect(x: 0, y: 0, width: 500, height: 800)
            host.layoutSubtreeIfNeeded()
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            #expect(!all(host).contains { $0 is NSButton }, "expanded: \(expanded)")
        }
    }

    @MainActor
    @Test func onlyAStripOfMoreThanOneAttachmentBuildsAScrollView() {
        func platformViews(_ count: Int) -> [NSView] {
            let host = NSHostingView(rootView: TranscriptAttachmentStrip(count: count, alignment: .leading, presented: nil) { _ in
                Color.gray.frame(width: 240, height: 160)
            }.frame(width: 400))
            host.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
            host.layoutSubtreeIfNeeded()
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            return all(host)
        }
        #expect(!platformViews(1).contains { $0 is NSScrollView })
        #expect(platformViews(2).contains { $0 is NSScrollView })
    }

    @MainActor
    @Test func onlyACodeBlockTooWideToFitBuildsAScrollViewAndCopyCodeIsNoAppKitControl() {
        func platformViews(_ markdown: String) -> [NSView] {
            let host = NSHostingView(rootView: TranscriptMarkdown(content: markdown).frame(width: 400)
                .fixedSize(horizontal: false, vertical: true))
            host.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
            host.layoutSubtreeIfNeeded()
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            return all(host)
        }
        let fitting = platformViews("```swift\nlet total = messages.count\n```")
        #expect(!fitting.contains { $0 is NSScrollView })
        #expect(!fitting.contains { $0 is NSButton })
        let wide = platformViews("```swift\n" + String(repeating: "let total = messages.count; ", count: 6) + "\n```")
        #expect(wide.contains { $0 is NSScrollView })
    }

    /// Rows turn selection on when the pointer first reaches them, so it must not move or redraw any ink.
    @MainActor
    @Test func turningSelectionOnDrawsTheSameMarkdown() async throws {
        let markdown = "## Pass 4\n\nA paragraph with **bold**, `code` and a [link](https://example.com).\n\n"
            + "- One\n- Two that runs long enough to wrap onto a second line in a narrow lane\n\n"
            + "> A quote\n\n```swift\nlet total = messages.count\n```\n\n| A | B |\n| --- | --- |\n| 1 | 2 |"
        func pixels(selectable: Bool) async throws -> Data {
            let bitmap = try await renderedTranscriptBitmap(
                TranscriptMarkdown(content: markdown, selectable: selectable), size: CGSize(width: 320, height: 560),
                appearance: NSAppearance(named: .aqua))
            return Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        }
        let plain = try await pixels(selectable: false)
        let selectable = try await pixels(selectable: true)
        // The two text renderers round the edge of inline code's faint tint half a point apart. Any glyph
        // or line that moved would differ by far more.
        #expect(selectable.count == plain.count)
        #expect(zip(plain, selectable).allSatisfy { abs(Int($0) - Int($1)) <= 16 })
    }

    /// Each selectable `Text` adds a platform view, most of what a long message costs to scroll in, so a
    /// message builds them only once the pointer reaches it, and keeps them so a selection outlasts it.
    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled))
    func messagesBuildSelectableTextOnceThePointerArrives() async throws {
        let message = try await HoveredMessage(id: "arriving")
        defer { message.close() }
        let mounted = message.platformViews()

        message.host.mouseEntered(with: try message.hover())
        message.host.mouseMoved(with: try message.hover())
        try await message.waitUntil { message.platformViews() > mounted }
        try await message.settled()

        message.host.mouseExited(with: try message.hover())
        try await message.settled()
        #expect(message.platformViews() > mounted)
    }

    /// A message that scrolls under a still pointer builds nothing while the content moves, but turns
    /// selectable once it holds still, so a drag that starts without moving the pointer still selects.
    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled))
    func messagesUnderAStillPointerTurnSelectableOnceScrollingSettles() async throws {
        let message = try await HoveredMessage(id: "resting")
        defer { message.close() }
        let mounted = message.platformViews()
        var now: TimeInterval = 1
        var clockReads = 0
        message.pointer.uptime = {
            clockReads += 1
            return now
        }
        message.pointer.settleDelay = 0.05

        message.pointer.contentDidMove()
        message.host.mouseEntered(with: try message.hover())
        message.host.mouseMoved(with: try message.hover(x: 140))
        try await message.waitUntil { message.pointer.resting?.id == "resting" }
        try #require(message.pointer.resting?.id == "resting")
        try await message.waitUntil { clockReads >= 4 }
        #expect(message.platformViews() == mounted)

        now += 1
        try await message.waitUntil { message.platformViews() > mounted }
        #expect(message.pointer.resting?.id == nil)
    }

    /// Following a new message carries a row under a still pointer on every arrival, and mounting its
    /// selectable text there cost each arrival a second build, so only the reader's scroll arms it.
    @MainActor
    @Test func onlyTheReadersScrollArmsSelectionUnderAStillPointer() {
        let pointer = TranscriptPointer()
        pointer.location = { CGPoint(x: 10, y: 10) }

        pointer.contentDidMove(byReader: false)
        pointer.rest(on: "arrival") {}
        #expect(pointer.resting?.id == nil)

        pointer.contentDidMove(byReader: true)
        pointer.rest(on: "scrolled") {}
        #expect(pointer.resting?.id == "scrolled")

        pointer.contentDidMove(byReader: false)
        #expect(pointer.resting?.id == nil)
        #expect(!pointer.hasMovedSinceContentMoved)
    }

    @MainActor
    @Test func mentionInkKeepsItsIdentityHueAtTextContrastOnEverySurface() throws {
        let colors = ["#7fa171", "#ffffff", "#000000", "#ffff00", "#00ffff", "#ff0000", "#123"]
        let surfaces: [TranscriptSurface] = [.canvas, .agent, .pendingAgent, .user, .notSentUser]
        for (name, isDark, isIncreased) in [(NSAppearance.Name.aqua, false, false), (.darkAqua, true, false),
                                            (.accessibilityHighContrastAqua, false, true),
                                            (.accessibilityHighContrastDarkAqua, true, true)] {
            let appearance = try #require(NSAppearance(named: name))
            for surface in surfaces {
                let ink = TranscriptMentionInk(surface: surface, isDark: isDark, isContrastIncreased: isIncreased)
                for color in colors {
                    let agent = ChannelAgent(id: "moss", name: "Moss", avatar: .init(mark: "M4 12H20", color: color))
                    let rendered = transcriptInlineMarkdown("@moss and **@everyone**", agents: [agent],
                                                            textScale: 1.25, fontSize: 16, mentionInk: ink.color)
                    let mentions = rendered.runs.filter { $0.foregroundColor != nil }
                    #expect(mentions.map { String(rendered[$0.range].characters) } == ["@moss", "@everyone"])
                    for mention in mentions {
                        // Ink alone carries a mention, so it never sits on a tint that could clip a selection.
                        #expect(mention.backgroundColor == nil)
                        let bold = mention.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
                        #expect(mention.font == .system(size: 20, weight: bold ? .bold : .semibold))
                    }
                    appearance.performAsCurrentDrawingAppearance {
                        let canvases: [NSColor] = surface == .canvas
                            ? [.textBackgroundColor, .windowBackgroundColor] : [.textBackgroundColor]
                        for mention in mentions {
                            guard let foreground = mention.foregroundColor
                                .flatMap({ NSColor($0).usingColorSpace(.sRGB) }) else {
                                Issue.record("Mention ink must resolve to an sRGB color.")
                                continue
                            }
                            for canvas in canvases {
                                guard let canvas = canvas.usingColorSpace(.sRGB) else { continue }
                                var background = (Double(canvas.redComponent), Double(canvas.greenComponent),
                                                  Double(canvas.blueComponent))
                                for fill in surface.fills(isDark: isDark) {
                                    if let fill = NSColor(fill).usingColorSpace(.sRGB) {
                                        background = composite(fill, over: background)
                                    }
                                }
                                let a = luminance(composite(foreground, over: background)), b = luminance(background)
                                let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                                #expect(ratio >= (isIncreased ? 7 : 4.5),
                                        "\(color) on \(surface) in \(name.rawValue): \(ratio)")
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    @Test func systemLinkInkMeetsTextContrastInBothAppearancesAndIncreasedContrast() throws {
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua,
                               .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            let appearance = try #require(NSAppearance(named: appearanceName))
            appearance.performAsCurrentDrawingAppearance {
                guard let ink = NSColor(TranscriptSystemLinkLabel.ink).usingColorSpace(.sRGB),
                      let surface = NSColor.textBackgroundColor.usingColorSpace(.sRGB) else {
                    Issue.record("System link ink and transcript background must resolve to native sRGB colors.")
                    return
                }
                let background = composite(surface, over: (1, 1, 1))
                let foreground = composite(ink, over: background)
                let a = luminance(foreground), b = luminance(background)
                #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 4.5)
            }
        }
    }

    @MainActor
    @Test(arguments: [TranscriptSurface.user, .agent, .notSentUser])
    func bubblesGainAVisibleEdgeOnlyUnderIncreasedContrast(surface: TranscriptSurface) async throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            for contrast in [ColorSchemeContrast.standard, .increased] {
                let bubble = Color.clear.frame(width: 80, height: 40).transcriptBubble(surface)
                    .frame(width: 120, height: 60).background(Color(nsColor: .textBackgroundColor))
                    .environment(\._colorSchemeContrast, contrast)
                let bitmap = try await renderedTranscriptBitmap(bubble, size: CGSize(width: 120, height: 60),
                                                                appearance: NSAppearance(named: name))
                let scale = Double(bitmap.pixelsWide) / 120
                func sample(_ x: Double) throws -> (Double, Double, Double) {
                    let color = try #require(bitmap.colorAt(x: Int(x * scale), y: Int(30 * scale))?
                        .usingColorSpace(.sRGB))
                    return (color.redComponent, color.greenComponent, color.blueComponent)
                }
                let canvas = try sample(5), edge = try sample(20.5), inside = try sample(60)
                let a = luminance(edge), b = luminance(canvas)
                if contrast == .increased {
                    #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 3, "\(surface) in \(name.rawValue)")
                } else {
                    #expect(max(abs(edge.0 - inside.0), abs(edge.1 - inside.1), abs(edge.2 - inside.2)) < 0.02,
                            "\(surface) in \(name.rawValue)")
                }
            }
        }
    }

    @MainActor
    @Test func reactionChipsHaveAtLeastTwentyEightPointTargets() {
        let view = NSHostingView(rootView:
            TranscriptReactionChip(emoji: "\u{2705}", label: "Done", reactors: []))
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width >= 28)
        #expect(view.fittingSize.height >= 28)
    }

    @MainActor
    @Test func conversationLaneCapsMessageSurfacesWhileTheDockSpansIt() async throws {
        let widths: [(conversation: CGFloat, agent: CGFloat, mine: CGFloat)] = [
            (420, 328, 298), (720, 628, 538), (760, 668, 570), (1_000, 760, 640), (1_400, 760, 640),
        ]
        for (width, agentMaximum, mineMaximum) in widths {
            let capture = TranscriptLayoutCapture()
            // Greedy stand-ins take every point offered, so they measure each cap itself.
            let view = NSHostingView(rootView:
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 12) {
                        Color.clear.frame(width: 32, height: 20)
                            .transcriptMessageFrame(id: "avatar", sequence: 1, historyStart: 1)
                        Color.clear.frame(height: 20)
                            .transcriptMessageFrame(id: "agent", sequence: 2, historyStart: 1)
                            .transcriptWidthCap(TranscriptWidthCap.agentSurface)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .modifier(ConversationRail())
                    TranscriptUserLane(maxWidth: TranscriptUserLane.maximumWidth) {
                        Color.clear.frame(height: 20)
                            .transcriptMessageFrame(id: "mine", sequence: 3, historyStart: 1)
                    }
                    .modifier(ConversationRail())
                    Color.clear.frame(height: 20)
                        .transcriptMessageFrame(id: "dock", sequence: 4, historyStart: 1)
                        .modifier(ConversationRail())
                }
                .coordinateSpace(name: "transcript-viewport")
                .onPreferenceChange(TranscriptMessageFrames.self) { capture.frames = $0 }
                .frame(width: width, height: 60))
            view.frame = NSRect(x: 0, y: 0, width: width, height: 60)
            try await waitUntil(in: view) { capture.frames.count == 4 }

            let avatar = try #require(capture.frames["avatar"]).rect
            let agent = try #require(capture.frames["agent"]).rect
            let mine = try #require(capture.frames["mine"]).rect
            let dock = try #require(capture.frames["dock"]).rect
            #expect(abs(avatar.minX - 24) < 0.5)
            #expect(abs(agent.minX - avatar.minX - 44) < 0.5)
            #expect(abs(agent.width - agentMaximum) < 0.5, "Agent surface at \(width): \(agent.width)")
            #expect(abs(mine.maxX - (width - 24)) < 0.5)
            #expect(abs(mine.width - mineMaximum) < 0.5, "Your message at \(width): \(mine.width)")
            #expect(abs(dock.minX - avatar.minX) < 0.5)
            #expect(abs(dock.width - (width - 48)) < 0.5)
        }
    }

    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled), arguments: [false, true])
    func arrivalsFollowAtTheBottomAndJumpingBackFollowsASend(legacyScrollers: Bool) async throws {
        let openingGaps = TranscriptGapLog()
        let harness = try await TranscriptHarness(messages: (1...30).map(transcriptTestMessage),
                                                  legacyScrollers: legacyScrollers) { harness in
            if harness.capture.hasLanded, harness.scrollView.documentView != nil {
                openingGaps.values.append(harness.bottomGap)
            }
        }
        defer { await harness.close() }
        try #require(!openingGaps.values.isEmpty)
        #expect(openingGaps.values.allSatisfy { abs($0) < 2 }, "Opening gaps: \(openingGaps.values)")

        harness.push(transcriptTestMessage(31), revision: 2)
        try await harness.waitUntil { harness.capture.frames["m31"] != nil }
        try await harness.settled()
        #expect(abs(harness.bottomGap) < 2)
        #expect(harness.isVisible("m31"))

        // A reader who scrolled up keeps their place while the conversation continues below.
        try await harness.scrollUp(byWheel: TranscriptHarness.wheelEventsApply) { harness.bottomGap > 400 }
        let origin = harness.scrollView.contentView.bounds.minY
        let reading = harness.visibleFrames()
        try #require(reading.count >= 3)
        harness.push(transcriptTestMessage(32), revision: 3)
        try await harness.waitUntil { harness.store.state?.messages.last?.sequence == 32 }
        try await harness.settled()
        #expect(abs(harness.scrollView.contentView.bounds.minY - origin) < 1)
        for (id, rect) in reading {
            let after = harness.capture.frames[id]?.rect ?? .null
            #expect(abs(after.minY - rect.minY) < 1, "\(id) moved from \(rect) to \(after)")
        }
        #expect(!harness.isVisible("m32"))

        let gaps = TranscriptGapLog()
        let clip = harness.scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        let token = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in
            MainActor.assumeIsolated { gaps.values.append(harness.bottomGap) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        harness.interaction.jumpToLatest()
        await harness.send("Sent while scrolled up")
        try await harness.waitUntil { harness.store.sending.first?.state == .notSent && abs(harness.bottomGap) < 2 }
        try await harness.settled()
        let landed = try #require(gaps.values.firstIndex { abs($0) < 2 })
        #expect(gaps.values[landed...].allSatisfy { $0 <= 48 }, "Gaps after the jump: \(gaps.values[landed...])")
        #expect(abs(harness.bottomGap) < 2)
    }

    /// Rule 4. Your own new message, from any surface, moves the conversation to the end once when its
    /// row appears, wherever you were reading, and closes Find. Retry keeps your place.
    @MainActor
    @Test func yourOwnNewMessageMovesToTheEndFromAnywhereButRetryDoesNot() async throws {
        let find = TranscriptFind()
        let harness = try await TranscriptHarness(messages: transcriptFindTestMessages(1...40), find: find)
        defer { await harness.close() }
        func readEarlier() async throws {
            try await harness.scrollUp(byWheel: false) { harness.bottomGap > 400 }
        }
        try await readEarlier()
        harness.interaction.findInChannel()
        try await harness.waitUntil { find.isPresented }
        let id = await harness.send("Sent while reading earlier")
        try await harness.waitUntil { harness.store.sending.first?.state == .notSent && !find.isPresented }
        try await harness.settled()
        #expect(abs(harness.bottomGap) < 2)

        try await readEarlier()
        let origin = harness.scrollView.contentView.bounds.minY
        let posts = harness.sendRequests
        harness.store.outbox?.sendAgain(id)
        try await harness.waitUntil { harness.sendRequests > posts && harness.store.sending.first?.state == .notSent }
        try await harness.settled()
        #expect(abs(harness.scrollView.contentView.bounds.minY - origin) < 1, "Retry moved the reader")
    }

    /// While several requests are open, a choice already in the reply shows its check, and typing redraws
    /// a request's chips only when a choice comes or goes, and never a row.
    @MainActor
    @Test func typingRedrawsChoicesOnlyWhenAChoiceComesOrGoes() async throws {
        let requests = [31, 32].map { sequence in
            var message = transcriptTestMessage(sequence)
            message.request = true
            message.replies = ["Inter", "Plex"]
            return message
        }
        // Tests run in parallel, so each hook counts only this transcript's draws, by its draft and store.
        let draft = ComposerDraft()
        var chips = 0, drawn: [(store: ChannelStore, id: String)] = []
        TranscriptRequestActions.chipsDrew = { if $0 == 32 && $1 === draft { chips += 1 } }
        TranscriptRowContent.drew = { drawn.append(($0, $1)) }
        defer {
            TranscriptRequestActions.chipsDrew = { _, _ in }
            TranscriptRowContent.drew = { _, _ in }
        }
        let harness = try await TranscriptHarness(messages: (1...30).map(transcriptTestMessage) + requests,
                                                  replyDraft: draft)
        defer { await harness.close() }
        var rows: [String] { drawn.filter { $0.store === harness.store }.map(\.id) }
        try await harness.waitUntil { harness.store.requests.count == 2 && harness.store.phase.isConnected }
        // Settled means the layout and the draws both held still.
        func settled() async throws { try await harness.settled { "\(chips) \(rows.count)" } }
        try await settled()
        #expect(chips > 0 && !rows.isEmpty, "The counters never saw a draw")

        /// The chips' and rows' draws while the draft becomes `text`, as "chips rows".
        func type(_ text: String) async throws -> String {
            chips = 0
            drawn = []
            draft.text = text
            try await settled()
            return "\(chips) \(rows.count)\(rows.isEmpty ? "" : " \(rows)")"
        }
        func expect(_ text: String, _ draws: String) async throws {
            let drew = try await type(text)
            #expect(drew == draws, "Typing \(text.debugDescription)")
        }
        // On a loaded machine the chips can draw once more on the first keystroke with none of their inputs
        // changed, so counting starts after it.
        _ = try await type("S")
        try await expect("Su", "0 0")
        try await expect("Sure", "0 0")
        try await expect("Sure\n\nInter", "1 0")
        try await expect("Sure\n\nInter\n\nThanks", "0 0")
        try await expect("Sure\n\nThanks", "1 0")
        try await expect("Sure\n\nThanks!", "0 0")
    }

    /// While its page loads, the Load Older row is one line. A failure grows it to fit Retry, reaching
    /// the top again retries, and once history ends the row is gone, with no Beginning label or space left.
    // Quarantined after m31's frame went missing in CI 44954848528 (t1292). Owner: Transcript.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOY_BOX_TEST_TRANSCRIPT_LOAD_OLDER_FAILURE"] == "1",
                   "Quarantined pending cause identification (t1292). Opt in with TOY_BOX_TEST_TRANSCRIPT_LOAD_OLDER_FAILURE=1."))
    func theLoadOlderRowGrowsForAFailureRetriesAtTheTopAndLeavesNothingAtTheBeginning() async throws {
        let harness = try await TranscriptHarness(messages: (31...60).map(transcriptTestMessage),
                                                  history: (1...30).map(transcriptTestMessage), holdsHistory: true)
        defer { await harness.close() }
        func top(_ id: String) throws -> CGFloat { try #require(harness.capture.frames[id]).contentTop }
        try await harness.scrollUp(byWheel: false) { harness.store.isLoadingOlder }
        let loading = try top("m31")

        harness.failHistory()
        try await harness.waitUntil { harness.store.historyError != nil }
        try await harness.settled()
        let failed = try top("m31")
        #expect(failed > loading + 4, "The failure and Retry don't fit in the row")

        try await harness.scrollDown(byWheel: false) { harness.scrollView.contentView.bounds.minY > 200 }
        try await harness.scrollUp(byWheel: false) { harness.store.messages.first?.sequence == 1 }
        try #require(!harness.store.hasOlderMessages)
        try await harness.scrollUp(byWheel: false) { (harness.frames["m1"]?.rect.minY ?? -1) >= 0 }
        let beginning = try top("m1")
        #expect(abs(beginning - (loading - 32)) < 1, "The beginning sits at \(beginning), not \(loading - 32)")
    }

    /// The loading row is the button's height, so the rows below don't move when a page starts loading.
    @MainActor
    @Test func theRowsBelowLoadOlderHoldStillAsItsPageStartsLoading() async throws {
        let harness = try await TranscriptHarness(messages: (31...60).map(transcriptTestMessage),
                                                  history: (1...30).map(transcriptTestMessage), holdsHistory: true)
        defer { await harness.close() }
        func top(_ id: String) throws -> CGFloat { try #require(harness.capture.frames[id]).contentTop }
        let clip = harness.scrollView.contentView
        // With the button's top edge on screen, so the stack builds it rather than estimating it.
        try await harness.scrollUp(byWheel: false) { clip.bounds.minY + harness.scrollView.contentInsets.top < 80 }
        clip.scroll(to: NSPoint(x: 0, y: 60 - harness.scrollView.contentInsets.top))
        harness.scrollView.reflectScrolledClipView(clip)
        try await harness.settled()
        try #require(!harness.store.isLoadingOlder)
        let button = try top("m31")

        try await harness.scrollUp(byWheel: false) { harness.store.isLoadingOlder }
        let loading = try top("m31")
        #expect(abs(loading - button) < 0.5, "Loading moved the rows below from \(button) to \(loading)")
    }

    /// Your Messages keeps paging through a page it shows nothing from, so reaching the top still
    /// reaches older history, and the page that shows something keeps the reader's row in place.
    @MainActor
    @Test func yourMessagesPagesPastAPageItShowsNothingFrom() async throws {
        func message(_ sequence: Int) -> ChannelMessage {
            var message = transcriptTestMessage(sequence)
            if sequence == 1 || sequence > 60 {
                message.sender = .user
            } else {
                message.content = .text("@moss Update \(sequence) is between agents.")
            }
            return message
        }
        let harness = try await TranscriptHarness(messages: (61...90).map(message), history: (1...60).map(message),
                                                  members: [ChannelAgent(id: "moss", name: "Moss")])
        defer { await harness.close() }
        harness.interaction.messageView = .yours
        try await harness.settled()
        try await harness.scrollUp(byWheel: false) { harness.historyRequests > 0 }
        let reading = try #require(harness.frames["m61"]).rect
        try await harness.waitUntil { harness.store.messages.first?.sequence == 1 && harness.frames["m1"] != nil }
        try await harness.settled()
        #expect(harness.historyRequests == 2)
        let after = try #require(harness.frames["m61"]).rect
        #expect(abs(after.maxY - reading.maxY) < 1, "m61 moved from \(reading) to \(after)")
    }

    /// Rule 4. A message on its way is drawn exactly as it will be once sent, with the same bubble and
    /// gap, and the day divider when it's the first message today, so confirming it changes nothing on
    /// screen. The send is held at the server until the pending message has settled, then its event
    /// arrives on the stream.
    @Test(arguments: [false, true]) @MainActor
    func confirmingASendChangesNothingOnScreen(firstToday: Bool) async throws {
        let today = Date.now.ISO8601Format()
        let messages = (1...40).map { sequence in
            var message = transcriptTestMessage(sequence)
            if !firstToday { message.timestamp = today }
            return message
        }
        let harness = try await TranscriptHarness(messages: messages, slowSendDelay: .seconds(3600))
        defer { await harness.close() }
        harness.holdSends()
        let id = await harness.send("Ship it").uuidString
        try await harness.waitUntil { harness.heldSends == 1 && abs(harness.bottomGap) < 2 }
        try await harness.settled()
        let pending = try #require(harness.store.sending.first)
        let clip = harness.scrollView.contentView
        let drawn = (height: harness.scrollView.documentView?.bounds.height, top: clip.bounds.minY,
                     pixels: transcriptLayerPixels(of: harness.scrollView))

        let sent = ChannelMessage(id: id, sequence: 41, timestamp: pending.message.timestamp, sender: .user,
                                  content: .text("Ship it"))
        harness.push(sent, revision: 2)
        try harness.confirmSend(sent)
        try await harness.waitUntil { harness.store.sending.isEmpty && harness.capture.frames[id] != nil }
        try await harness.settled()
        #expect(harness.store.messages.last?.id == id)
        #expect((harness.capture.frames["divider-\(id)"] != nil) == firstToday)
        #expect(harness.scrollView.documentView?.bounds.height == drawn.height)
        #expect(clip.bounds.minY == drawn.top)
        let changed = transcriptChangedBounds(drawn.pixels, transcriptLayerPixels(of: harness.scrollView),
                                              width: Int(harness.scrollView.bounds.width))
        #expect(changed == nil, "Confirming redrew \(String(describing: changed))")
    }

    /// Thirty unread messages, each its own row, run well past one screen, so the first opens at the
    /// top. One run of five fits on the last screen, so the transcript opens at the bottom with it in
    /// view. A summary card above the first unread message then grows downward from where it's drawn.
    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled), arguments: [false, true], [false, true])
    func aLoadedChannelFirstDrawsItsFirstUnreadMessageWhereItLands(opensAtBottom: Bool, summarizes: Bool)
        async throws {
        let latest = opensAtBottom ? 35 : 60
        let messages = (1...latest).map {
            opensAtBottom && $0 > 30 ? catchUpTestMessage($0, repeats: 3)
                : catchUpTestMessage($0, sender: $0.isMultiple(of: 2) ? .user : .agent("lead"))
        }
        let ready = CatchUp(needsYou: nil, changes: (31...33).map {
            .init(text: "Update \($0) moved along, with enough detail to wrap the line.", sources: [$0])
        }, through: latest)
        let service = summarizes ? StubChannelIntelligence(results: [ready], holdsCatchUp: true)
            : StubChannelIntelligence(availability: .unavailable(.deviceNotEligible))
        let log = TranscriptOpeningLog()
        let harness = try await TranscriptHarness(messages: messages, seenThrough: 30,
                                                  height: opensAtBottom ? 1100 : 480, warm: true,
                                                  intelligence: service) { harness in
            guard !harness.capture.frames.isEmpty else { return }
            if harness.rowsOpacity > 0 {
                log.drawn.append(harness.capture.frames["divider-m31"]?.rect)
            } else {
                log.hiddenTurns += 1
            }
        }
        defer {
            service.releaseCatchUp()
            await harness.close()
        }
        try await harness.waitUntil { !log.drawn.isEmpty }
        try await harness.settled()

        // Only a summary card, which lays out a pass after the rows, holds them back.
        #expect(log.hiddenTurns <= (summarizes ? 1 : 0), "The rows hid for \(log.hiddenTurns) passes")
        let first = try #require(log.drawn.first ?? nil, "The first frame drawn has no divider")
        if !opensAtBottom {
            #expect(first.minY >= -0.5 && first.minY < 120, "The first frame drew the divider at \(first)")
        } else {
            #expect(first.minY >= -0.5 && harness.isVisible("divider-m31") && abs(harness.bottomGap) < 2,
                    "The first frame drew the divider at \(first)")
        }
        if summarizes {
            #expect(service.catchUpCount == 1)
            service.releaseCatchUp()
            try await harness.waitUntil { (harness.capture.frames["divider-m31"]?.rect.height ?? 0) > first.height + 40 }
            try await harness.settled()
        }
        // Ending the bottom anchor after a short tail lands can leave SwiftUI's scroll one pixel short.
        #expect(log.drawn.allSatisfy { $0.map { abs($0.minY - first.minY) <= 0.5 } == true },
                "The divider moved after the first frame: \(log.drawn.map { $0?.minY })")

        harness.interaction.jumpToLatest()
        try await harness.waitUntil { abs(harness.bottomGap) < 2 }
    }

    /// One sender's 31 unread messages run near 6,000 points. As one lazy child, the stack guessed that
    /// run thousands of points too tall, so the landing scrolled past it onto nothing and the channel
    /// opened blank. Each message is its own child, so the landing finds the New divider and draws it.
    /// The run is one row, so whether it's a short tail counts its messages.
    @MainActor
    @Test func aLongUnreadRunFromOneSenderOpensOnItsFirstMessage() async throws {
        let messages = (1...40).map { $0 > 9 ? catchUpTestMessage($0, repeats: 3) : catchUpTestMessage($0, sender: .user) }
        let service = StubChannelIntelligence(availability: .unavailable(.deviceNotEligible))
        let harness = try await TranscriptHarness(messages: messages, seenThrough: 9, height: 340,
                                                  intelligence: service)
        defer { await harness.close() }
        try await harness.waitUntil { harness.capture.hasLanded && harness.rowsOpacity > 0 }
        try await harness.settled()
        let divider = try #require(harness.frames["divider-m10"]?.rect, "No divider frame")
        #expect(divider.minY >= -0.5 && divider.minY < 120, "Landed with the divider at \(divider)")
        #expect(harness.frames["m10"] != nil)
        let pixels = transcriptLayerPixels(of: harness.scrollView)
        #expect(Set(pixels).count > 2, "The transcript drew nothing")
    }

    /// A channel opening cold at its first unread message hides its rows only until the landing places
    /// them, then draws the divider at the top on that pass and never moves it. SwiftUI can leave each
    /// row's viewport frame stale after the long `scrollTo`, so only content positions show it placed.
    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled))
    func aColdChannelFirstDrawsItsFirstUnreadMessageWhereItLands() async throws {
        let messages = (1...60).map { catchUpTestMessage($0, sender: $0.isMultiple(of: 2) ? .user : .agent("lead")) }
        let service = StubChannelIntelligence(availability: .unavailable(.deviceNotEligible))
        let log = TranscriptOpeningLog()
        let harness = try await TranscriptHarness(messages: messages, seenThrough: 30, intelligence: service) {
            harness in
            guard let scrollView = harness.scrollViewIfReady,
                  let frame = harness.capture.frames["divider-m31"] else { return }
            let top = scrollView.contentView.bounds.minY + scrollView.contentInsets.top
            let divider = TranscriptCoordinates.viewportFrame(frame, top: top).rect
            if harness.rowsOpacity > 0 {
                log.drawn.append(divider)
            } else if divider.minY >= -0.5 && divider.minY < 120 {
                log.hiddenTurns += 1
            }
        }
        defer { await harness.close() }
        try await harness.waitUntil { !log.drawn.isEmpty }
        try await harness.settled()

        // Showing the rows takes the pass after the one that places them.
        #expect(log.hiddenTurns <= 1, "The rows hid for \(log.hiddenTurns) passes after landing")
        let first = try #require(log.drawn.first ?? nil)
        #expect(first.minY >= -0.5 && first.minY < 120, "The first frame drew the divider at \(first)")
        #expect(log.drawn.allSatisfy { $0.map { abs($0.minY - first.minY) <= 0.5 } == true },
                "The divider moved after the first frame: \(log.drawn.map { $0?.minY })")
    }

    /// Reopening a channel that moved far ahead replays everything it missed, one event at a time, before
    /// `resumed`, and lands on the New divider or, once read elsewhere, the end. With timing tests on,
    /// every pass drawn shows either the cached conversation where it was left or the landing. None
    /// follows the replay on its way there.
    @MainActor
    @Test(arguments: [false, true])
    func reopeningAChannelThatMovedFarAheadLandsInOneStep(readElsewhere: Bool) async throws {
        let log = TranscriptReopenLog()
        // Only agents post while the reader is away, because a message you post reads its channel.
        let messages = (1...90).map { sequence in
            let other: ChannelMessageSender = sequence <= 30 ? .user : .agent("helper")
            return catchUpTestMessage(sequence, sender: sequence.isMultiple(of: 2) ? other : .agent("lead"))
        }
        let service = StubChannelIntelligence(availability: .unavailable(.deviceNotEligible))
        let harness = try await TranscriptHarness(messages: Array(messages.prefix(30)), intelligence: service) {
            harness in
            guard log.isRecording else { return }
            guard harness.rowsOpacity > 0 else { return log.hiddenTurns += 1 }
            let shown = harness.visibleFrames().keys.compactMap { harness.capture.frames[$0]?.sequence }
            guard let first = shown.min(), let last = shown.max() else { return }
            log.drawn.append(.init(first: first, last: last, divider: harness.frames["divider-m31"]?.rect.minY,
                                   bottomGap: harness.bottomGap))
        }
        defer { await harness.close() }

        var events = messages.dropFirst(30).enumerated().map { index, message in
            ChannelSubscriptionEvent.change(.message(message), revision: index + 2)
        }
        if readElsewhere { events.append(.change(.read(seenThrough: 90), revision: 62)) }
        log.isRecording = true
        try await harness.reopen(replaying: events + [.resumed])
        try await harness.waitUntil { harness.capture.hasLanded }
        try await harness.settled()
        log.isRecording = false

        if readElsewhere {
            #expect(abs(harness.bottomGap) < 2 && harness.isVisible("m90"))
        } else {
            let divider = try #require(harness.frames["divider-m31"]?.rect.minY)
            #expect(divider >= -0.5 && divider < 120, "Landed with the divider at \(divider)")
        }
        guard transcriptTimingTestsEnabled else { return }
        func landed(_ pass: TranscriptReopenLog.Pass) -> Bool {
            if readElsewhere { return abs(pass.bottomGap) < 2 && pass.last == 90 }
            guard let divider = pass.divider else { return false }
            return divider >= -0.5 && divider < 120
        }
        let stray = log.drawn.filter { $0.last > 30 && !landed($0) }
        #expect(stray.isEmpty, "Passes between the cached place and the landing: \(stray)")
        let firstLanded = try #require(log.drawn.firstIndex(where: landed))
        #expect(log.drawn[firstLanded...].allSatisfy(landed))
        #expect(log.hiddenTurns == 0, "Rows already on screen hid for \(log.hiddenTurns) passes")
    }

    @MainActor
    @Test(arguments: [false, true])
    func openingThreeHundredMessagesBehindUsesOnlyTheSnapshot(warm: Bool) async throws {
        let service = StubChannelIntelligence(results: [], holdsCatchUp: true)
        let harness = try await TranscriptHarness(
            messages: transcriptFindTestMessages(381...480), history: transcriptFindTestMessages(1...380),
            holdsHistory: true, seenThrough: 180, warm: warm, intelligence: service)
        defer {
            service.releaseCatchUp()
            await harness.close()
        }
        try await harness.settled()
        #expect(harness.historyRequests == 0)
        #expect(harness.store.messages.count == 100)
        #expect(harness.store.messages.first?.sequence == 381)
        #expect(abs(harness.bottomGap) < 2)
        #expect(harness.isVisible("m480"))
        #expect(service.catchUpCount == 0)
        let rows = TranscriptRowBuilder().rows(harness.store.messages, lead: .lead(id: "lead"), members: [], unreadAfter: 180)
        #expect(rows.allSatisfy { $0.divider?.unread != true })
    }

    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled), arguments: [false, true])
    func resizingKeepsTheBottomOrTheReadersPlace(atBottom: Bool) async throws {
        let harness = try await TranscriptHarness(messages: (1...40).map(transcriptTestMessage), resizable: true)
        defer { await harness.close() }

        if !atBottom {
            try await harness.scrollUp(byWheel: TranscriptHarness.wheelEventsApply) { harness.bottomGap > 400 }
            let reading = harness.visibleFrames()
            try #require(reading.count >= 3)
            for height in transcriptResizeSteps(by: 8, count: 20) {
                harness.resize(height: height)
                try await harness.frame()
            }
            try await harness.settled()
            for (id, rect) in reading {
                let after = harness.capture.frames[id]?.rect ?? .null
                #expect(abs(after.minY - rect.minY) < 1, "\(id) moved from \(rect) to \(after)")
            }
            #expect(harness.bottomGap > 300)
            return
        }
        // One size per display frame, as a live resize does: taller and back, shorter and back, then a zoom.
        let steps: [CGFloat] = transcriptResizeSteps(by: 8, count: 30) + transcriptResizeSteps(by: -8, count: 20)
            + [900, 480]
        var gaps: [(size: CGSize, drawn: CGFloat, nextFrame: CGFloat)] = []
        func step(width: CGFloat = 520, height: CGFloat = 480) async throws {
            harness.resize(width: width, height: height)
            let drawn = harness.bottomGap
            try await harness.frame()
            gaps.append((CGSize(width: width, height: height), drawn, harness.bottomGap))
        }
        for height in steps { try await step(height: height) }
        // Narrowing rewraps every message, so the content grows in the same pass as the window shrinks.
        for width in transcriptResizeSteps(by: -8, count: 20).map({ $0 + 40 }) { try await step(width: width) }
        for width in [360, 760, 520] as [CGFloat] { try await step(width: width, height: 600) }
        let worst = gaps.max { max(abs($0.drawn), abs($0.nextFrame)) < max(abs($1.drawn), abs($1.nextFrame)) }
        #expect(gaps.allSatisfy { abs($0.drawn) < 1 && abs($0.nextFrame) < 1 },
                "Worst step: \(String(describing: worst))")
    }

    /// A width change drops every measured height, and the new estimates can put the reader's place past
    /// the end, so one pass builds none of their rows. The hold scrolls the reader's row back where it was,
    /// and until the reader scrolls, SwiftUI keeps that scroll, so a second width change leaves it on screen.
    @MainActor
    @Test func changingTheWidthWhileReadingKeepsTheReadersRow() async throws {
        let harness = try await TranscriptHarness(messages: (1...40).map(transcriptTestMessage), resizable: true)
        defer { await harness.close() }
        try await harness.scrollUp(byWheel: TranscriptHarness.wheelEventsApply) { harness.bottomGap > 400 }
        let reading = try #require(harness.visibleFrames().filter { $0.value.minY >= 0 }
            .min { $0.value.minY < $1.value.minY })

        harness.resize(width: 400)
        try await harness.settled()
        let narrowed = harness.capture.frames[reading.key]?.rect ?? .null
        // The row's height at the new width, unknown until it's built, moves its top by a few points.
        #expect(abs(narrowed.minY - reading.value.minY) < 5, "\(reading.key) moved from \(reading.value) to \(narrowed)")

        harness.resize(width: 520)
        try await harness.settled()
        let widened = harness.capture.frames[reading.key]?.rect ?? .null
        #expect(widened.maxY > 0 && widened.minY < harness.scrollView.contentView.bounds.height,
                "\(reading.key) left the screen at \(widened)")
    }

    // Quarantined after widening lost the reader's row in CI 44977328314 (t1371). Owner: Transcript.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOY_BOX_TEST_TRANSCRIPT_WIDTH_DRAG"] == "1",
                   "Quarantined pending cause identification (t1371). Opt in with TOY_BOX_TEST_TRANSCRIPT_WIDTH_DRAG=1."))
    func draggingTheWidthWhileReadingKeepsTheReadersRow() async throws {
        let harness = try await TranscriptHarness(messages: (1...40).map(transcriptTestMessage), resizable: true)
        defer { await harness.close() }
        try await harness.scrollUp(byWheel: TranscriptHarness.wheelEventsApply) { harness.bottomGap > 400 }
        let reading = try #require(harness.visibleFrames().filter { $0.value.minY >= 0 }
            .min { $0.value.minY < $1.value.minY })

        try await harness.drag(throughWidths: [480, 440, 400])
        let dragged = harness.frames[reading.key]?.rect ?? .null
        #expect(abs(dragged.minY - reading.value.minY) < 1, "\(reading.key) moved from \(reading.value) to \(dragged)")

        harness.resize(width: 520)
        try await harness.settled()
        let resized = harness.frames[reading.key]?.rect ?? .null
        #expect(abs(resized.minY - reading.value.minY) < 5, "\(reading.key) moved from \(reading.value) to \(resized)")
    }

    // Quarantined after Page Up didn't move in CI 44408393445 (t1259). Owner: Transcript.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOY_BOX_TEST_TRANSCRIPT_DRAG_PAGING"] == "1",
                   "Quarantined pending cause identification (t1259). Opt in with TOY_BOX_TEST_TRANSCRIPT_DRAG_PAGING=1."))
    func pagingDownAfterADragHandsThePlaceBackToTheHold() async throws {
        let harness = try await TranscriptHarness(messages: (1...40).map(transcriptTestMessage), resizable: true)
        defer { await harness.close() }
        try await harness.scrollUp(byWheel: TranscriptHarness.wheelEventsApply) { harness.bottomGap > 400 }
        let held = try #require(harness.visibleFrames().filter { $0.value.minY >= 0 }
            .min { $0.value.minY < $1.value.minY })
        try await harness.drag(throughWidths: [460, 400])
        // Like a person, page once the reader's row is back in place.
        try await harness.waitUntil { abs((harness.frames[held.key]?.rect.minY ?? .infinity) - held.value.minY) < 1 }
        try await harness.settled()
        // SwiftUI puts a `scrollTo`'s target back over a later scroll, so each page must stay where it lands.
        for down in [true, false] {
            let top = harness.scrollView.contentView.bounds.minY
            if down { harness.scrollView.pageDown(nil) } else { harness.scrollView.pageUp(nil) }
            try await harness.settled()
            let paged = harness.scrollView.contentView.bounds.minY
            #expect(abs(paged - top) > 100, "Paging \(down ? "down" : "up") went from \(top) back to \(paged)")
        }
        let reading = try #require(harness.visibleFrames().filter { $0.value.minY >= 0 }
            .min { $0.value.minY < $1.value.minY })
        let sequence = try #require(Int(reading.key.dropFirst()))
        let above = try #require(harness.frames["m\(sequence - 1)"]?.rect)
        var grown = transcriptTestMessage(sequence - 1)
        grown.content = .text(Array(repeating: "This update grew another long line of words here.", count: 4)
            .joined(separator: "\n\n"))
        harness.push(grown, revision: 2)
        try await harness.waitUntil { (harness.frames["m\(sequence - 1)"]?.rect.height ?? 0) > above.height + 40 }
        try await harness.settled()
        let after = harness.frames[reading.key]?.rect ?? .null
        #expect(abs(after.minY - reading.value.minY) < 1, "\(reading.key) moved from \(reading.value) to \(after)")
    }

    @MainActor
    @Test(arguments: [false, true])
    func findOpeningProgressErrorsAndClosingLeaveTheReadersMessagesInPlace(atBottom: Bool) async throws {
        let find = TranscriptFind()
        let messages = transcriptFindTestMessages(61...90)
        let harness = try await TranscriptHarness(messages: messages,
                                                  history: (1...60).map(transcriptTestMessage),
                                                  holdsHistory: true, find: find)
        defer { await harness.close() }
        if !atBottom {
            let clip = harness.scrollView.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - 600))
            harness.scrollView.reflectScrolledClipView(clip)
            try await harness.settled()
        }
        let reading = harness.visibleWindowFrames()
        try #require(reading.count >= 3)
        func expectInPlace(_ step: String) async throws {
            try await harness.settled()
            for (id, rect) in reading {
                let after = harness.windowFrames[id] ?? .null
                #expect(abs(after.minY - rect.minY) < 0.5, "\(step) moved \(id) from \(rect) to \(after)")
            }
        }

        harness.interaction.findInChannel()
        try await harness.waitUntil { find.isPresented && harness.findField != nil }
        try await expectInPlace("Opening")
        find.query = "unmatched-find-progress"
        try await harness.waitUntil { find.isSearching }
        try await expectInPlace("Progress")
        await find.searchOlder { _ in throw ChannelAPIError.http(status: 503, message: "Unavailable") }
        try #require(find.error != nil)
        try await expectInPlace("Error")
        find.query = ""
        try await expectInPlace("Clearing")
        find.close()
        try await expectInPlace("Closing")
    }

    /// Rule 11: reading marks read only while you're looking, which on the Mac is the transcript's own
    /// key window. Quick Send's panel taking key resigns it, while the window stays main.
    @MainActor
    @Test func readsGoOutOnlyWhileTheTranscriptsWindowIsKey() async throws {
        let harness = try await TranscriptHarness(messages: (1...40).map(transcriptTestMessage), seenThrough: 38,
                                                  observesKeyWindow: true)
        defer { await harness.close() }
        try await harness.settled()
        #expect(harness.readRequests == 0, "Nothing is read before the window is key")
        harness.setKey(true)
        try await harness.waitUntil { harness.readRequests > 0 }
        let read = harness.readRequests
        harness.setKey(false)
        harness.push(transcriptTestMessage(41), revision: 2)
        try await harness.waitUntil { harness.store.messages.last?.sequence == 41 && harness.isVisible("m41") }
        try await harness.settled()
        #expect(harness.readRequests == read, "An arrival on screen isn't read while another window is key")
        harness.setKey(true)
        try await harness.waitUntil { harness.readRequests > read }
    }

    @MainActor
    @Test func findKeepsOwnershipOfTheReadingPositionWhenMessagesArrive() async throws {
        let find = TranscriptFind()
        let harness = try await TranscriptHarness(messages: transcriptFindTestMessages(1...90), find: find)
        defer { await harness.close() }
        harness.interaction.findInChannel()
        try await harness.waitUntil { find.isPresented && harness.findField != nil }
        try await harness.settled()
        let reading = harness.visibleWindowFrames()
        try #require(reading["m90"] != nil)
        try #require(reading.count >= 3)
        harness.push(transcriptTestMessage(91), revision: 2)
        try await harness.waitUntil { harness.store.messages.last?.sequence == 91 }
        try await harness.settled()
        for (id, rect) in reading {
            let after = harness.windowFrames[id] ?? .null
            #expect(abs(after.minY - rect.minY) < 0.5, "Arrival moved \(id) from \(rect) to \(after)")
        }
        harness.interaction.jumpToLatest()
        try await harness.waitUntil { abs(harness.bottomGap) < 2 }
    }

    @MainActor
    @Test(arguments: [false, true])
    func artifactViewerSuppressesFindUntilTheTranscriptIsVisible(startsOpen: Bool) async throws {
        let find = TranscriptFind()
        let harness = try await TranscriptHarness(messages: (1...30).map(transcriptTestMessage), find: find)
        defer { await harness.close() }
        if startsOpen {
            harness.interaction.findInChannel()
            try await harness.waitUntil { find.isPresented && harness.findField != nil }
        }
        try await harness.settled()
        let revealToken = harness.interaction.revealRequestToken
        harness.interaction.isArtifactViewerPresented = true
        try await harness.waitUntil { !find.isPresented && harness.findField == nil }
        harness.interaction.findInChannel()
        harness.interaction.findNext(1)
        try await harness.settled()
        #expect(!find.isPresented && harness.findField == nil)
        #expect(harness.interaction.revealRequestToken == revealToken)

        harness.interaction.isArtifactViewerPresented = false
        harness.interaction.findInChannel()
        try await harness.waitUntil { find.isPresented && harness.findField != nil }
    }

    @MainActor
    @Test func aRevealPutsItsMessagesTop32PointsBelowTheVisibleTop() async throws {
        let harness = try await TranscriptHarness(messages: (1...90).map(transcriptTestMessage))
        defer { await harness.close() }
        try await harness.settled()
        let token = harness.interaction.reveal(sequence: 20)
        #expect(harness.interaction.revealProgress?.outcome == .loading)
        try await harness.waitUntil { harness.interaction.revealProgress?.outcome != .loading }
        #expect(harness.interaction.revealProgress == RevealProgress(token: token, sequence: 20, outcome: .revealed))
        try await harness.settled()
        let top = try #require(harness.frames["m20"]).rect.minY
        #expect(abs(top - TranscriptReveal.margin) <= 1, "m20's top at \(top)")
    }

    @MainActor
    @Test func aRevealOfAMessageYoursHidesShowsAllAndPlacesIt() async throws {
        var messages = (1...90).map(transcriptTestMessage)
        messages[19] = ChannelMessage(id: "m20", sequence: 20, timestamp: "2026-10-22T12:00:00Z", sender: .system,
                                      content: .system(.init(type: "member_joined",
                                                             member: .init(id: "member", name: "Member"))))
        let harness = try await TranscriptHarness(messages: messages)
        defer { await harness.close() }
        harness.interaction.messageView = .yours
        try await harness.settled()
        let token = harness.interaction.reveal(sequence: 20)
        try await harness.waitUntil { harness.interaction.revealProgress?.outcome != .loading }
        #expect(harness.interaction.revealProgress == RevealProgress(token: token, sequence: 20, outcome: .revealed))
        try await harness.settled()
        #expect(harness.interaction.messageView == .all && harness.isVisible("m20"))
    }

    /// A reveal waits for its row's first frame from the history it paged. A reconnect's snapshot that
    /// replaces that history ends the wait, so the transcript can't stay revealing with nothing to place.
    @MainActor
    @Test func aRevealsFrameWaitEndsWhenItsHistoryIsReplaced() async throws {
        let geometry = TranscriptScrollGeometry()
        geometry.historyStart = 1
        var ended = false
        let wait = Task { @MainActor in
            await geometry.frame(of: "m20", historyStart: 1)
            ended = true
        }
        defer { wait.cancel() }
        geometry.historyStart = 61
        try await waitUntil("the wait to end once its history is gone") { ended }
    }

    /// Jump to Latest or a send ends a reveal still loading, so its page landing later leaves the
    /// reader at the end and pages no further.
    @MainActor
    @Test(arguments: [false, true])
    func jumpToLatestOrASendEndsARevealStillLoading(sends: Bool) async throws {
        let harness = try await TranscriptHarness(messages: (41...100).map(transcriptTestMessage),
                                                  history: (1...40).map(transcriptTestMessage), holdsHistory: true)
        defer { await harness.close() }
        try await harness.settled()
        harness.interaction.reveal(sequence: 5)
        try await harness.waitUntil { harness.heldSends == 1 }
        if sends { await harness.send("Sent while a reveal loads") } else { harness.interaction.jumpToLatest() }
        try await harness.settled()
        harness.releaseHistory(holdingMore: false)
        try await harness.waitUntil { (harness.store.messages.first?.sequence ?? 0) <= 11 && !harness.store.isLoadingOlder }
        try await harness.settled()
        #expect(harness.historyRequests - harness.sendRequests == 1)
        #expect(abs(harness.bottomGap) < 2 && harness.isVisible("m100"), "Pulled back \(harness.bottomGap) pt")
    }

    enum EndedReveal: CaseIterable { case opening, sameTurn, underTheViewer }

    /// Jump to Latest also ends a reveal that hasn't started, whether queued in the same turn or behind
    /// the viewer, and one that interrupted the opening, which then lands at the end, not on unread.
    @MainActor
    @Test(arguments: EndedReveal.allCases)
    func jumpToLatestEndsARevealThatHasntPlaced(_ reveal: EndedReveal) async throws {
        var jumped = false
        let opening = reveal == .opening
        let harness = try await TranscriptHarness(
            messages: (41...100).map(transcriptTestMessage), history: (1...40).map(transcriptTestMessage),
            holdsHistory: true, seenThrough: opening ? 70 : nil,
            onTurn: { harness in
                guard opening, !jumped else { return }
                if harness.heldSends == 1 {
                    jumped = true
                    harness.interaction.jumpToLatest()
                } else if harness.interaction.revealProgress == nil {
                    harness.interaction.reveal(sequence: 5)
                }
            })
        defer { await harness.close() }
        if !opening {
            harness.interaction.isArtifactViewerPresented = reveal == .underTheViewer
            harness.interaction.reveal(sequence: 5)
            if reveal == .underTheViewer { try await harness.settled() }
            harness.interaction.jumpToLatest()
            harness.interaction.isArtifactViewerPresented = false
        }
        try await harness.settled()
        harness.releaseHistory(holdingMore: false)
        try await harness.settled()
        let gap = harness.bottomGap
        #expect(!opening || jumped)
        #expect(harness.historyRequests <= 1)
        #expect(abs(gap) < 2 && harness.isVisible("m100"), "Pulled back \(gap) pt")
    }

    /// A request's notification can reveal a message that arrived while the channel was away. The store
    /// still holds what it had, so the reveal waits for the reconnect's replay instead of giving up.
    @MainActor
    @Test func aRevealNewerThanTheCachedHistoryWaitsForTheReconnectAndLandsOnIt() async throws {
        let harness = try await TranscriptHarness(messages: (1...40).map(transcriptTestMessage))
        defer { await harness.close() }
        try await harness.reopen(replaying: [])
        let token = harness.interaction.reveal(sequence: 41)
        try await harness.settled()
        #expect(harness.interaction.revealProgress?.outcome == .loading)
        harness.push(transcriptTestMessage(41), revision: 2)
        harness.deliver(.resumed)
        try await harness.waitUntil { harness.interaction.revealProgress?.outcome != .loading }
        #expect(harness.interaction.revealProgress == RevealProgress(token: token, sequence: 41, outcome: .revealed))
        #expect(harness.visibleWindowFrames()["m41"] != nil)
    }

    /// Messages are never deleted, so a caught-up channel without the message is a bug. The reader sees
    /// the usual landing, and no reveal says a message is unavailable.
    @MainActor
    @Test func aRevealOfAMessageTheServerNeverSentLandsAsUsualWithoutANotice() async throws {
        let harness = try await TranscriptHarness(messages: (1...40).map(transcriptTestMessage))
        defer { await harness.close() }
        try await harness.reopen(replaying: [])
        let token = harness.interaction.reveal(sequence: 99)
        harness.deliver(.resumed)
        try await harness.waitUntil {
            harness.capture.hasLanded && harness.interaction.revealProgress?.outcome != .loading
        }
        try await harness.settled()
        #expect(harness.interaction.revealProgress == RevealProgress(token: token, sequence: 99, outcome: .revealed))
        #expect(abs(harness.bottomGap) < 2 && harness.isVisible("m40"))
    }

    /// A reveal that interrupts the opening pages back and lands the transcript on its message, so the
    /// opening's hidden rows come back there.
    @MainActor
    @Test func aRevealThatInterruptsTheOpeningLandsOnItsMessage() async throws {
        var turn = 0
        var interrupted = false
        // The harness returns once the transcript lands.
        let harness = try await TranscriptHarness(
            messages: (41...100).map(transcriptTestMessage), history: (1...40).map(transcriptTestMessage),
            holdsHistory: true, seenThrough: 70,
            onTurn: { harness in
                turn += 1
                if turn == 2 { harness.interaction.reveal(sequence: 5) }
                guard harness.store.isLoadingOlder else { return }
                interrupted = interrupted || !harness.capture.hasLanded
                harness.releaseHistory()
            })
        defer { await harness.close() }
        // A reconnect would land it again, so the landing has to come from the one connection.
        #expect(interrupted && harness.streamRequests == 1)
        try await harness.waitUntil { harness.interaction.revealProgress?.outcome == .revealed }
        try await harness.settled()
        #expect(harness.rowsOpacity == 1 && harness.isVisible("m5"))
    }

    @MainActor
    @Test func closingFindAtTheBottomRestoresFollowing() async throws {
        let find = TranscriptFind()
        let harness = try await TranscriptHarness(messages: transcriptFindTestMessages(1...90), find: find)
        defer { await harness.close() }
        try #require(harness.visibleWindowFrames()["m90"] != nil)
        harness.interaction.findInChannel()
        try await harness.waitUntil { find.isPresented && harness.findField != nil }
        find.close()
        try await harness.settled()
        harness.push(transcriptTestMessage(91), revision: 2)
        try await harness.waitUntil { harness.store.messages.last?.sequence == 91 && abs(harness.bottomGap) < 2 }
    }

    @MainActor
    @Test(arguments: [false, true])
    func clearingFindKeepsRevealedMembershipLinesAndTheReadersPlace(closes: Bool) async throws {
        let memberships = (1...8).map { sequence in
            ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-22T12:00:00Z",
                           sender: .system, content: .system(.init(type: "member_joined",
                               member: .init(id: "member\(sequence)", name: "Member \(sequence)"))))
        }
        let messages = memberships + transcriptFindTestMessages(9...30)
        let find = TranscriptFind()
        let harness = try await TranscriptHarness(messages: messages, find: find)
        defer { await harness.close() }
        harness.interaction.findInChannel()
        try await harness.waitUntil { find.isPresented && harness.findField != nil }
        find.query = "joined"
        try await harness.waitUntil { memberships.allSatisfy { harness.capture.frames[$0.id]?.sequence == $0.sequence } }
        try await harness.settled()
        let reading = harness.visibleWindowFrames()
        try #require(reading.count >= 3)
        let first = try #require(harness.windowFrames["m1"])
        #expect(first.minY >= 57, "The oldest matching line is hidden beneath Find's status row: \(first)")
        if closes { find.close() } else { find.query = "" }
        try await harness.settled()
        for (id, rect) in reading {
            let after = harness.windowFrames[id] ?? .null
            #expect(abs(after.minY - rect.minY) < 0.5, "Clearing Find moved \(id) from \(rect) to \(after)")
        }
        #expect(find.highlights(TranscriptFindHighlight.mac).isEmpty)
        #expect(memberships.allSatisfy { harness.capture.frames[$0.id]?.sequence == $0.sequence })
    }

    @MainActor
    // Quarantined after main CI 40148398608 failed on README-only 43d015a, with no identified code cause.
    // History reached sequence 1, but m2 stayed offscreen: landed true, gap 2914,
    // clip (0, 1890, 503, 480), document (0, 0, 503, 5148).
    // Owner: Transcript. Follow-up t255: diagnose older-match reveal and add deterministic coverage.
    // The merge gate now covers unmeasured, stale and shifting reveal layouts with deterministic inputs.
    // Opt in with TOY_BOX_TEST_OLDER_FIND_REVEAL=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOY_BOX_TEST_OLDER_FIND_REVEAL"] == "1"))
    func findingOlderMessagesDoesNotPageTheTranscriptUntilNavigation() async throws {
        var history = (1...60).map(transcriptTestMessage)
        history[1].content = .text("An older-only targetneedle for Find.")
        history[1].sender = .agent("helper")
        let find = TranscriptFind()
        let harness = try await TranscriptHarness(messages: (61...90).map(transcriptTestMessage),
                                                  history: history, find: find)
        defer { await harness.close() }
        harness.interaction.messageView = .yours
        harness.interaction.findInChannel()
        func searchField(in view: NSView) -> NSSearchField? {
            view as? NSSearchField ?? view.subviews.lazy.compactMap(searchField(in:)).first
        }
        try await harness.waitUntil { harness.scrollView.window?.contentView.flatMap(searchField(in:)) != nil }
        let field = try #require(harness.scrollView.window?.contentView.flatMap(searchField(in:)))
        field.stringValue = "targetneedle"
        NSApp.sendAction(try #require(field.action), to: field.target, from: field)
        try await harness.waitUntil { !find.isSearching && find.countLabel == "1 of 1" }
        try await harness.settled()
        #expect(harness.store.messages.map(\.sequence) == Array(61...90))

        harness.interaction.findNext(1)
        try await harness.waitUntil { harness.store.messages.first?.sequence == 1 && harness.isVisible("m2") }
        #expect(harness.interaction.messageView == .all)
    }

    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled))
    func scrollingIntoOlderHistoryKeepsTheReaderInPlace() async throws {
        let harness = try await TranscriptHarness(messages: (61...90).map(transcriptTestMessage),
                                                  history: (1...60).map(transcriptTestMessage),
                                                  holdsHistory: true)
        defer { await harness.close() }

        let wheel = TranscriptHarness.wheelEventsApply
        for (oldest, keepsScrolling) in [(31, true), (1, false)] {
            try await harness.scrollUp(byWheel: wheel) { harness.store.isLoadingOlder }
            if keepsScrolling {
                // A new scroll while the page loads, like one the triggering notch starts late, moves
                // the place to keep rather than abandoning it.
                let origin = harness.scrollView.contentView.bounds.minY
                try await harness.scrollDown(byWheel: wheel) {
                    harness.scrollView.contentView.bounds.minY > origin + 40
                }
            }
            let reading = harness.visibleFrames()
            try #require(reading.count >= 3)
            harness.releaseHistory()
            try await harness.waitUntil {
                harness.store.state?.messages.first?.sequence == oldest && !harness.store.isLoadingOlder
            }
            try await harness.waitUntil {
                reading.allSatisfy { id, rect in
                    guard let restored = harness.frames[id], restored.historyStart == oldest else { return false }
                    return abs(restored.rect.maxY - rect.maxY) < 1
                }
            }
            try await harness.settled()
            for (id, rect) in reading {
                let after = harness.frames[id]?.rect ?? .null
                #expect(abs(after.maxY - rect.maxY) < 1, "Page from \(oldest): \(id) moved from \(rect) to \(after)")
                if id == "m\(oldest + 30)" {
                    // The page's last message has the same sender, so this row joins its run and drops
                    // only the header above its text.
                    #expect(after.height < rect.height - 10)
                } else {
                    #expect(abs(after.minY - rect.minY) < 1, "Page from \(oldest): \(id) moved from \(rect) to \(after)")
                }
            }
            #expect(harness.scrollView.contentView.bounds.minY > 400)
        }
        #expect(!harness.store.hasOlderMessages)
    }

    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled))
    func floatingBarsBoundTheReadViewportAndBottomDistance() async throws {
        let capture = TranscriptLayoutCapture()
        let view = NSHostingView(rootView:
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(1...40, id: \.self) { sequence in
                            Color.clear.frame(height: 40)
                                .transcriptMessageFrame(id: "m\(sequence)", sequence: sequence, historyStart: 1)
                                .id(sequence)
                        }
                    }
                }
                .coordinateSpace(name: "transcript-viewport")
                .onScrollGeometryChange(for: TranscriptViewport.self) { TranscriptViewport($0) } action: {
                    capture.viewport = $1
                }
                .onPreferenceChange(TranscriptMessageFrames.self) { capture.frames = $0 }
                .safeAreaBar(edge: .top, spacing: 0) { Color.clear.frame(height: 50) }
                .safeAreaBar(edge: .bottom, spacing: 0) { Color.clear.frame(height: 100) }
                .onAppear { capture.proxy = proxy }
            }
            .frame(width: 400, height: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        func settle() async throws {
            try await transcriptSettled(in: view) { capture.viewport }
        }
        try await settle()
        let proxy = try #require(capture.proxy)

        proxy.scrollTo(40, anchor: .bottom)
        try await settle()
        #expect(abs(capture.viewport.height - 450) < 0.5)
        #expect(capture.viewport.bottomGap < 0.5)
        #expect(abs(try #require(capture.frames["m40"]).rect.maxY - 450) < 0.5)

        // Three rows sit beneath the bottom bar, and they still count as distance from the end.
        proxy.scrollTo(37, anchor: .bottom)
        try await settle()
        #expect(abs(capture.viewport.bottomGap - 120) < 0.5)

        // A row tucked under the toolbar isn't the paging anchor.
        proxy.scrollTo(10, anchor: .top)
        try await settle()
        #expect(abs(try #require(capture.frames["m10"]).rect.minY) < 0.5)
        #expect(capture.viewport.topVisibleFrame(in: capture.frames)?.id == "m10")
    }

    @MainActor
    @Test func findStatusSwapsNeverMoveTheSearchField() async throws {
        let states: [TranscriptFindStatus] = [.hidden, .blank, .progress, .result("7 of 13"), .result("No matches"),
                                              .incomplete(error: "The connection was lost.")]
        for status in states {
            let slot = NSHostingView(rootView: TranscriptFindStatusView(status: status, found: "", showsError: .constant(false)) {})
            #expect(slot.fittingSize.width == TranscriptFindStatusView.width, "\(status)")
        }
        let find = TranscriptFind()
        find.prepare(messages: [.init(id: "five", sequence: 5, timestamp: "2026-10-25T12:00:00Z", sender: .user,
                                      content: .text("target"))], agents: [], hasOlder: true)
        find.present()
        let bar = NSHostingView(rootView: TranscriptFindBar(find: find, channelName: "Studio demo", focusRequest: UUID(),
                                                            navigate: { _ in }, close: {}, announce: { _ in }))
        bar.frame = CGRect(x: 0, y: 0, width: 600, height: 40)
        func fieldWidth() throws -> CGFloat {
            func search(_ view: NSView) -> NSSearchField? {
                view as? NSSearchField ?? view.subviews.lazy.compactMap(search).first
            }
            bar.layoutSubtreeIfNeeded()
            return try #require(search(bar)).frame.width
        }
        let empty = try fieldWidth()
        find.query = "target"
        #expect(find.isSearching)
        #expect(try fieldWidth() == empty)
        await find.searchOlder { _ in throw ChannelAPIError.http(status: 503, message: "Try later") }
        #expect(find.error != nil)
        #expect(try fieldWidth() == empty)
        find.retryHistory()
        await find.searchOlder { _ in [.init(id: "one", sequence: 1, timestamp: "2026-10-25T11:00:00Z", sender: .user,
                                              content: .text("target"))] }
        #expect(find.countLabel == "2 of 2")
        #expect(try fieldWidth() == empty)
    }

    @Test func requestAnnouncementsSkipInitialStateAndAnnounceNewSequencesOnce() {
        var announcements = TranscriptRequestAnnouncements()
        let updates: [(Int?, Bool)] = [
            (480, false), (481, true), (481, false), (nil, false),
            (481, false), (479, false), (482, true)
        ]
        for (sequence, expected) in updates {
            let announced = announcements.receive(sequence, isEligible: true)
            #expect(announced == expected)
        }
        announcements = TranscriptRequestAnnouncements()
        let activation: [(Int?, Bool, Bool)] = [
            (nil, false, false), (10, false, false), (10, true, false), (11, true, true)
        ]
        for (sequence, eligible, expected) in activation {
            let announced = announcements.receive(sequence, isEligible: eligible)
            #expect(announced == expected)
        }
    }

    @MainActor
    @Test func imageHeadersGiveInlineAndCachedImagesTheirFinalSizeOnTheFirstPass() throws {
        let payload = try encodedImage(width: 600, height: 300, type: .png)
        let attachment = ChannelAttachment(name: "wide.png", mimeType: "image/png", base64: payload)
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        #expect(ChannelThumbnails.remembered(for: attachment, api: api) == nil)
        let view = NSHostingView(rootView: TranscriptAttachments(attachments: [attachment], api: api)
            .fixedSize())
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize == CGSize(width: 240, height: 120))
        do {
            // Every test process shares the cache folder, so each run uses its own path.
            let remote = ChannelAttachment(name: "wide.png", url: "/files/\(UUID().uuidString).png",
                                           mimeType: "image/png")
            #expect(ChannelImageDecoder.pixelSize(for: remote, api: api) == nil)
            let file = try #require(ChannelAttachmentCache.destination(for: remote, api: api))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try #require(Data(base64Encoded: payload)).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            #expect(ChannelImageDecoder.pixelSize(for: remote, api: api) == CGSize(width: 600, height: 300))
            let cached = NSHostingView(rootView: TranscriptAttachments(attachments: [remote], api: api).fixedSize())
            cached.layoutSubtreeIfNeeded()
            #expect(cached.fittingSize == CGSize(width: 240, height: 120))
        }
    }

    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled))
    func imageFilmstripHasNoCaptionHeightAndDoesNotStackAtNarrowWidths() async throws {
        let context = try #require(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let image = try #require(context.makeImage())
        let payload = try encodedImage(width: 120, height: 80, type: .png)
        let attachments = ["A long image filename.png", "Another image.png"].map {
            ChannelAttachment(name: $0, mimeType: "image/png", base64: payload)
        }
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        for attachment in attachments {
            let thumbnail = ChannelThumbnails.remember(image, for: attachment, api: api)
            #expect(CGSize(width: thumbnail.width, height: thumbnail.height) == CGSize(width: 120, height: 80))
        }

        for width: CGFloat in [160, 328] {
            let capture = TranscriptLayoutCapture()
            let view = NSHostingView(rootView:
                TranscriptAttachments(attachments: attachments, api: api, alignment: .trailing)
                    .transcriptMessageFrame(id: "strip", sequence: 1, historyStart: 1)
                    .frame(width: width, alignment: .trailing)
                    .coordinateSpace(name: "transcript-viewport")
                    .onPreferenceChange(TranscriptMessageFrames.self) { capture.frames = $0 }
                    .fixedSize(horizontal: false, vertical: true))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 200),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            defer { window.close() }
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            #expect(abs(view.fittingSize.height - 80) < 0.5, "\(scrollGeometry(in: view, width: width))")
            #expect(abs(view.fittingSize.width - width) < 0.5)
            let strip = try #require(capture.frames["strip"]).rect
            #expect(abs(strip.width - width) < 0.5)
            #expect(abs(strip.maxX - width) < 0.5)
        }
    }

    /// The measured size and every scroll view's geometry, for a failure on another machine.
    @MainActor
    private func scrollGeometry(in view: NSView, width: CGFloat) -> String {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let scrollers = NSScroller.preferredScrollerStyle == .legacy ? "legacy" : "overlay"
        let scale = view.window?.backingScaleFactor ?? 0
        let scrollViews = descendants(view).compactMap { $0 as? NSScrollView }.map { scrollView in
            let style = scrollView.scrollerStyle == .legacy ? "legacy" : "overlay"
            let horizontal = scrollView.hasHorizontalScroller
                ? "\(scrollView.horizontalScroller?.frame ?? .zero)\(scrollView.horizontalScroller?.isHidden == true ? " hidden" : "")"
                : "none"
            return "\(scrollView.frame) \(style), content \(scrollView.contentView.frame), document "
                + "\(scrollView.documentView?.frame ?? .zero), horizontal scroller \(horizontal)"
        }
        return "\(view.fittingSize) at \(width) wide, \(scale)x, \(scrollers) scrollers. Scroll views: \(scrollViews)"
    }

    @MainActor
    @Test func artifactSharesStayInlineWhenTheyFitAndKeepIndividualReadFrames() async throws {
        let wide = try await artifactShareLayout(width: 600, titles: ["Build notes", "Design direction"])
        let narrow = try await artifactShareLayout(width: 160, titles: ["Build notes", "Design direction"])
        let first = try #require(wide.frames["share-1"])
        let second = try #require(wide.frames["share-2"])
        #expect(abs(first.rect.minY - second.rect.minY) < 1)
        #expect(second.rect.minX > first.rect.maxX)
        #expect(first.sequence == 1 && second.sequence == 2)
        #expect(first.historyStart == 1 && second.historyStart == 1)
        #expect(narrow.height > wide.height + 12)
        let narrowFirst = try #require(narrow.frames["share-1"])
        let narrowSecond = try #require(narrow.frames["share-2"])
        #expect(narrowSecond.rect.minY >= narrowFirst.rect.maxY)
        #expect(narrow.frames.count == 2)
        let layout = try await artifactShareLayout(
            width: 160, titles: ["Implementation direction and detailed reading experience notes"])
        let title = try #require(layout.frames["share-1"])
        #expect(title.rect.width <= 160)
        #expect(title.rect.height > 24)
    }

    @Test func artifactShareJoinersMatchThePane() {
        func sentence(_ titles: [String]) -> String {
            titles.indices.map { index in
                let joiners = transcriptListJoiners(index: index, count: titles.count)
                return [joiners.before, titles[index] + (joiners.after ?? "")]
                    .compactMap { $0 }.joined(separator: " ")
            }.joined(separator: " ")
        }
        #expect(sentence(["Notes"]) == "Notes")
        #expect(sentence(["Notes", "Plan"]) == "Notes and Plan")
        #expect(sentence(["Notes", "Plan", "Spec"]) == "Notes, Plan, and Spec")
    }

    @Test func consecutiveSystemRowsStackAsOneGroupUntilADividerOrMessage() throws {
        func message(_ sequence: Int, day: Int = 1, system kind: String? = nil) -> ChannelMessage {
            ChannelMessage(id: "m\(sequence)", sequence: sequence,
                           timestamp: String(format: "2026-10-%02dT10:%02d:00Z", day, sequence),
                           sender: kind == nil ? .agent("lead") : .system,
                           content: kind.map { .system(.init(type: $0)) } ?? .text("Progress"))
        }
        let rows = TranscriptRowBuilder().rows([
            message(1), message(2, system: "member_joined"), message(3, system: "member_left"),
            message(4, day: 2, system: "tasks_completed"), message(5, day: 2, system: "channel_renamed"),
            message(6, day: 2), message(7, day: 2, system: "tasks_completed"),
        ], lead: .lead(id: "lead"), members: [])
        try #require(rows.count == 7)
        #expect(rows[3].divider?.day != nil)
        #expect(TranscriptItem.items(rows).dropFirst().map(\.spacing) == [20, 4, 16, 4, 20, 20])
    }

    @Test func coincidingDayAndUnreadDividersReadAsOneHeader() throws {
        func message(_ sequence: Int, day: Int) -> ChannelMessage {
            ChannelMessage(id: "m\(sequence)", sequence: sequence,
                           timestamp: String(format: "2026-10-%02dT10:00:00Z", day),
                           sender: .agent("lead"), content: .text("Progress"))
        }
        let rows = TranscriptRowBuilder().rows([message(1, day: 1), message(2, day: 2)],
                                               lead: .lead(id: "lead"), members: [], unreadAfter: 1)
        let divider = try #require(rows.last?.divider)
        let day = try #require(divider.day)
        #expect(divider.accessibilityLabel(now: day) == "Today, New messages")
    }

    @MainActor
    @Test func centeredFlowCentersEachLineAndWrapsWholeItems() async throws {
        let capture = TranscriptLayoutCapture()
        let view = NSHostingView(rootView:
            TranscriptCenteredFlow(spacing: 4, lineSpacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    Color.clear.frame(width: 100, height: 10)
                        .transcriptMessageFrame(id: "item-\(index)", sequence: index + 1, historyStart: 1)
                }
            }
            .frame(width: 250)
            .coordinateSpace(name: "transcript-viewport")
            .onPreferenceChange(TranscriptMessageFrames.self) { capture.frames = $0 })
        view.frame = NSRect(x: 0, y: 0, width: 250, height: 100)
        try await waitUntil(in: view) { capture.frames.count == 3 }
        let first = try #require(capture.frames["item-0"]?.rect)
        let second = try #require(capture.frames["item-1"]?.rect)
        let third = try #require(capture.frames["item-2"]?.rect)
        #expect(abs(first.minX - 23) < 0.5 && abs(second.minX - 127) < 0.5)
        #expect(abs(first.minY - second.minY) < 0.5)
        #expect(abs(third.minX - 75) < 0.5)
        #expect(abs(third.minY - (first.maxY + 2)) < 0.5)
    }

    @MainActor
    @Test(.enabled(if: transcriptTimingTestsEnabled))
    func systemLinksAcceptClicksWithinATwentyEightPointTarget() async throws {
        var opened = 0
        let capture = TranscriptLayoutCapture()
        let message = ChannelMessage(id: "share-1", sequence: 1, timestamp: "2026-10-22T12:00:00Z",
                                     sender: .init(type: "system"),
                                     content: .system(.init(type: "artifact_shared", actor: .agent("lead"),
                                                            artifact: .init(id: "artifact",
                                                                            file: .init(kind: "machine", path: "/notes.md"),
                                                                            title: "Build notes"))))
        let group = try #require(ChannelArtifactGroup([message], agents: [ChannelAgent(id: "lead", name: "Lead")]))
        let view = NSHostingView(rootView:
            TranscriptArtifactGroupLine(group: group, historyStart: 1, onOpen: { _ in opened += 1 })
                .font(.system(size: 11))
                .frame(width: 300, height: 80)
                .coordinateSpace(name: "transcript-viewport")
                .onPreferenceChange(TranscriptMessageFrames.self) { capture.frames = $0 })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.orderFrontRegardless()
        defer { window.close() }
        try await waitUntil(in: view) { capture.frames["share-1"] != nil }
        let link = try #require(capture.frames["share-1"]?.rect)
        #expect(link.height < 20)

        func click(atY y: CGFloat) async throws {
            let point = NSPoint(x: link.midX, y: 80 - y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await transcriptFrame(in: view)
        }
        try await click(atY: link.midY)
        #expect(opened == 1)
        try await click(atY: link.minY - 6)
        try await click(atY: link.maxY + 6)
        #expect(opened == 3)
        try await click(atY: link.minY - 12)
        #expect(opened == 3)
    }

    @MainActor
    @Test func hoverActionsStayOverAShortBubbleClearOfItsFirstLineAndHeader() async throws {
        func actionsMinX(bubbleWidth: CGFloat, edge: HorizontalEdge = .trailing,
                         headerWidth: CGFloat? = nil) async throws -> CGFloat {
            let capture = TranscriptLayoutCapture()
            let view = NSHostingView(rootView:
                Color.clear.frame(width: bubbleWidth, height: 40)
                    .overlay {
                        TranscriptBubbleCorner(edge: edge) {
                            Color.clear.frame(width: 60, height: 24)
                                .transcriptMessageFrame(id: "actions", sequence: 1, historyStart: 1)
                            if let headerWidth { Color.clear.frame(width: headerWidth, height: 14) }
                        }
                    }
                    .padding(20)
                    .coordinateSpace(name: "transcript-viewport")
                    .onPreferenceChange(TranscriptMessageFrames.self) { capture.frames = $0 })
            view.frame = NSRect(x: 0, y: 0, width: bubbleWidth + 40, height: 80)
            try await waitUntil(in: view) { capture.frames["actions"] != nil }
            let actions = try #require(capture.frames["actions"]?.rect)
            // They end 8 points into the bubble's 10-point top padding.
            #expect(abs(actions.maxY - 28) < 0.5)
            return actions.minX - 20
        }
        #expect(abs(try await actionsMinX(bubbleWidth: 300) - 232) < 0.5)
        #expect(abs(try await actionsMinX(bubbleWidth: 40)) < 0.5)
        // Your messages mirror them to the leading corner, never past the bubble's trailing edge.
        #expect(abs(try await actionsMinX(bubbleWidth: 300, edge: .leading) - 8) < 0.5)
        #expect(abs(try await actionsMinX(bubbleWidth: 40, edge: .leading) + 20) < 0.5)
        // A header wider than the room beside them pushes them 8 points past its text.
        #expect(abs(try await actionsMinX(bubbleWidth: 300, headerWidth: 120) - 232) < 0.5)
        #expect(abs(try await actionsMinX(bubbleWidth: 100, headerWidth: 120) - 128) < 0.5)
        #expect(abs(try await actionsMinX(bubbleWidth: 300, edge: .leading, headerWidth: 120) - 8) < 0.5)
        #expect(abs(try await actionsMinX(bubbleWidth: 100, edge: .leading, headerWidth: 120) + 88) < 0.5)
    }

    /// A row first drawn while the channel connects must enable its bookmarks once it's connected.
    @MainActor
    @Test func aRowRedrawsWhenItsBookmarksBecomeChangeable() throws {
        let lead = ChannelAgent.lead(id: "lead")
        let store = ChannelStore(id: "bookmarks", api: try ChannelAPI(serverURL: "https://bookmarks.invalid"))
        let message = ChannelMessage(id: "m1", sequence: 1, timestamp: "2026-10-22T10:00:00Z",
                                     sender: .agent("lead"), content: .text("Hello"))
        let item = try #require(TranscriptItem.items(TranscriptRowBuilder().rows([message], lead: lead, members: [])).last)
        let channel = TranscriptRowChannel(agents: [lead], id: "bookmarks", historyStart: 1, api: store.api)
        func content(bookmarks: Set<Int>, isConnected: Bool) -> TranscriptRowContent {
            TranscriptRowContent(item: item, channel: channel, statusReactions: [:], highlightedSequence: nil,
                                 catchUp: nil, store: store, expandedMessageIds: [], bookmarks: bookmarks,
                                 isConnected: isConnected, onSetExpanded: { _, _ in })
        }
        #expect(content(bookmarks: [], isConnected: false) != content(bookmarks: [], isConnected: true))
    }

    private func encodedImage(width: Int, height: Int, type: UTType, orientation: Int = 1) throws -> String {
        var generator = SystemRandomNumberGenerator()
        let count = width * height * 4
        let words = (0..<((count + 7) / 8)).map { _ in generator.next() }
        let data = words.withUnsafeBytes { Data($0.prefix(count)) }
        let provider = try #require(CGDataProvider(data: data as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false,
                                         intent: .defaultIntent))
        let encoded = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return (encoded as Data).base64EncodedString()
    }

    private func composite(_ color: NSColor, over background: (Double, Double, Double))
        -> (Double, Double, Double) {
        let alpha = color.alphaComponent
        return (color.redComponent * alpha + background.0 * (1 - alpha),
                color.greenComponent * alpha + background.1 * (1 - alpha),
                color.blueComponent * alpha + background.2 * (1 - alpha))
    }

    private func luminance(_ color: (Double, Double, Double)) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.0) + 0.7152 * linear(color.1) + 0.0722 * linear(color.2)
    }

    @MainActor
    private func artifactShareLayout(width: CGFloat, titles: [String]) async throws
        -> (height: CGFloat, frames: [String: TranscriptMessageFrame]) {
        let messages = titles.enumerated().map { index, title in
            ChannelMessage(id: "share-\(index + 1)", sequence: index + 1,
                           timestamp: "2026-10-22T12:00:00Z", sender: .init(type: "system"),
                           content: .system(.init(type: "artifact_shared", actor: .agent("lead"),
                                                  artifact: .init(id: "artifact-\(index)",
                                                                  file: .init(kind: "machine", path: "/notes-\(index).md"),
                                                                  title: title))))
        }
        let group = try #require(ChannelArtifactGroup(messages, agents: [ChannelAgent(id: "lead", name: "Lead")]))
        let capture = TranscriptLayoutCapture()
        let view = NSHostingView(rootView:
            TranscriptArtifactGroupLine(group: group, historyStart: 1, onOpen: { _ in })
                .font(.system(size: 12))
                .coordinateSpace(name: "transcript-viewport")
                .onPreferenceChange(TranscriptMessageFrames.self) { capture.frames = $0 }
                .frame(width: width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true))
        view.frame = NSRect(x: 0, y: 0, width: width, height: 200)
        try await waitUntil(in: view) { capture.frames.count == messages.count }
        return (view.fittingSize.height, capture.frames)
    }

    @MainActor
    @Test(arguments: [CGFloat(16), 20])
    func overlappingAvatarsCutATransparentGapAroundTheFaceInFront(size: CGFloat) async throws {
        let agents = stackTestAgents(["#ff0000", "#0000ff"])
        let bitmap = try await renderedTranscriptBitmap(AgentAvatarStack(agents: agents, size: size),
                                                        size: CGSize(width: size * 2 - 4, height: size))
        let scale = CGFloat(bitmap.pixelsWide) / (size * 2 - 4)
        func color(atX x: CGFloat, y: CGFloat) throws -> NSColor {
            try #require(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
        }
        // The front face ends at `size`, the next starts 1.5 points later, and nothing is drawn between.
        // Faces are sampled above the mark's center stroke.
        let front = try color(atX: size / 2, y: size * 0.3)
        let gap = try color(atX: size + 0.75, y: size / 2)
        let next = try color(atX: size * 1.5 - 4, y: size * 0.3)
        #expect(front.alphaComponent > 0.95 && front.redComponent - front.blueComponent > 0.4)
        #expect(gap.alphaComponent < 0.1, "Gap alpha \(gap.alphaComponent) at \(size) points")
        #expect(next.alphaComponent > 0.95 && next.blueComponent - next.redComponent > 0.4)
    }

    @MainActor
    @Test func avatarStacksLimitFacesAndOptionallyCountTheRest() {
        let five = stackTestAgents(Array(repeating: "#7fa171", count: 5))
        func width(_ stack: AgentAvatarStack) -> CGFloat { NSHostingView(rootView: stack).fittingSize.width }
        #expect(width(AgentAvatarStack(agents: five, size: 20, limit: 1, showsOverflow: false)) == 20)
        #expect(width(AgentAvatarStack(agents: five, size: 20, showsOverflow: false)) == 52)
        #expect(width(AgentAvatarStack(agents: Array(five.prefix(3)), size: 20)) == 52)
        #expect(width(AgentAvatarStack(agents: five, size: 20, limit: 1)) > 27)
        #expect(width(AgentAvatarStack(agents: five, size: 20)) > 59)
    }

    @MainActor
    @Test func theWorkingCapsuleKeepsTheFirstFaceInFrontWithTheStackGap() async throws {
        let agents = stackTestAgents(["#ff0000", "#0000ff"])
        let state = ChannelState(
            revision: 1,
            channel: Channel(id: "capsule", name: "Capsule", model: .init(provider: "test", name: "test"),
                             latestSequence: 0, seenThrough: 0, updatedAt: "2026-10-22T12:00:00Z"),
            lead: agents[0], members: [agents[1]])
        let bitmap = try await renderedTranscriptBitmap(
            TranscriptWorkingRow(agents: state.agents,
                                 presence: [agents[0].id: .init(state: "working"), agents[1].id: .init(state: "working")])
                .frame(width: 240, height: 28, alignment: .leading),
            size: CGSize(width: 240, height: 28))
        let scale = CGFloat(bitmap.pixelsWide) / 240
        func color(atX x: CGFloat) throws -> NSColor {
            try #require(bitmap.colorAt(x: Int(x * scale), y: Int(14 * scale))?.usingColorSpace(.sRGB))
        }
        // Faces start inside the capsule's 4-point inset. The first ends at 24 and the gap runs to 25.5.
        let front = try color(atX: 23)
        let gap = try color(atX: 24.75)
        #expect(front.redComponent - front.blueComponent > 0.4)
        #expect(!(gap.alphaComponent > 0.5 && gap.blueComponent - gap.redComponent > 0.4),
                "The second face covers the gap: \(gap)")
    }
}

@MainActor
@Suite("Image viewer")
struct ImageViewerTests {
    /// A 1000 x 800 canvas under a 52-point toolbar.
    private static let layout = ImageViewer.Layout(size: CGSize(width: 1000, height: 800), topInset: 52)
    private static let screenshot = CGSize(width: 800, height: 600)
    private static let photo = CGSize(width: 2400, height: 1800)

    @Test func imagesFitBelowTheToolbarAndNeverUpscale() throws {
        let viewer = try openViewer([Self.screenshot, Self.photo])
        defer { viewer.close(animated: false) }
        let layout = Self.layout
        // 16 points below the toolbar, and 80 above the bottom for the capsule.
        #expect(viewer.availableRect(in: layout) == CGRect(x: 24, y: 68, width: 952, height: 652))
        // A 2x screenshot shows at its point size, centered in that area.
        #expect(viewer.fitScale(at: 0, in: layout) == 1)
        #expect(viewer.frame(at: 0, in: layout) == CGRect(x: 300, y: 244, width: 400, height: 300))
        let photo = viewer.frame(at: 1, in: layout)
        #expect(abs(viewer.fitScale(at: 1, in: layout) - 652.0 / 900) < 0.0001)
        #expect(abs(photo.minY - 68) < 0.001 && abs(photo.maxY - 720) < 0.001)
        // Without the measured toolbar the image would center against the whole canvas.
        #expect(viewer.frame(at: 0, in: .init(size: layout.size, topInset: 0)).midY == 368)
        let single = try openViewer([Self.photo])
        defer { single.close(animated: false) }
        #expect(single.availableRect(in: Self.layout).height == 708)
        #expect(ChannelImageDecoder.pixelSize(for: try #require(single.session?.images.first),
                                           api: try #require(single.session?.api)) == Self.photo)
    }

    @Test func zoomStepsThroughTheLadderAndReturnsToFit() throws {
        let viewer = try openViewer([Self.photo])
        defer { viewer.close(animated: false) }
        #expect(!viewer.isZoomed && !viewer.canZoomOut && viewer.canZoomIn)
        viewer.zoomIn()
        #expect(viewer.zoom == 1 && viewer.isActualSize)
        viewer.zoomIn()
        #expect(viewer.zoom == 1.5)
        viewer.zoomOut()
        #expect(viewer.zoom == 1)
        // The next step down, 0.75, is below the fitted scale, so the image fits again.
        viewer.zoomOut()
        #expect(viewer.zoom == nil && viewer.pan == .zero)
        viewer.actualSize()
        #expect(viewer.zoom == 1)
        for _ in 0..<12 { viewer.zoomIn() }
        #expect(viewer.zoom == ImageViewer.maximumZoom && !viewer.canZoomIn)
        let fitted = try openViewer([Self.screenshot])
        defer { fitted.close(animated: false) }
        fitted.actualSize()
        #expect(fitted.zoom == nil && fitted.isActualSize)
        let area = fitted.availableRect(in: Self.layout)
        fitted.toggleZoom(at: CGPoint(x: area.midX, y: area.midY))
        #expect(fitted.zoom == 2)
    }

    @Test func aZoomedImagePansOnlyUntilItsEdgesMeetTheArea() throws {
        let viewer = try openViewer([Self.photo])
        defer { viewer.close(animated: false) }
        viewer.pan(by: CGSize(width: 50, height: 50))
        #expect(viewer.pan == .zero)
        viewer.actualSize()
        viewer.pan(by: CGSize(width: 10_000, height: -10_000))
        // At 1200 x 900 points in a 952 x 708 area, the edges meet 124 and 96 points out.
        #expect(viewer.pan == CGSize(width: 124, height: -96))
    }

    @Test func zoomingKeepsThePointUnderThePointerInPlace() throws {
        let viewer = try openViewer([Self.photo])
        defer { viewer.close(animated: false) }
        let area = viewer.availableRect(in: Self.layout)
        let point = CGPoint(x: area.midX + 60, y: area.midY - 40)
        let before = viewer.frame(at: 0, in: Self.layout)
        let relative = CGPoint(x: (point.x - before.minX) / before.width, y: (point.y - before.minY) / before.height)
        viewer.toggleZoom(at: point)
        #expect(viewer.zoom == 1)
        let after = viewer.frame(at: 0, in: Self.layout)
        #expect(abs(after.minX + relative.x * after.width - point.x) < 0.001)
        #expect(abs(after.minY + relative.y * after.height - point.y) < 0.001)
        // A pinch never shrinks the image below its fitted size.
        let base = try #require(viewer.magnificationBase)
        viewer.magnify(by: 0.2, from: base, at: point)
        #expect(viewer.zoom == nil && viewer.pan == .zero)
    }

    @Test func closingWithoutACanvasEndsTheSessionAndReturnsFocusToTheTile() throws {
        let viewer = try openViewer([Self.screenshot, Self.screenshot], at: 1)
        #expect(viewer.presentation != nil && viewer.index == 1)
        viewer.close()
        #expect(viewer.session == nil && viewer.presentation == nil)
        #expect(viewer.focusReturn?.messageID == "m1" && viewer.focusReturn?.index == 1)
    }

    @Test func aStaleCloseLeavesANewerSessionOpen() throws {
        let viewer = try openViewer([Self.screenshot, Self.screenshot])
        defer { viewer.close(animated: false) }
        let first = try #require(viewer.session)
        viewer.open(images: first.images, at: 1, source: first.source, api: first.api)
        let second = try #require(viewer.session?.id)
        viewer.finishClosing(first.id)
        #expect(viewer.session?.id == second && viewer.index == 1)
    }

    @Test func theImageStandsInForItsTileOnlyWhileItZoomsOutOfOrIntoIt() throws {
        // The canvas starts 300 points into the window, under a 52-point toolbar. The second tile
        // has scrolled mostly under the toolbar.
        let frames = ImageViewerThumbnailFrames()
        frames.frames = [0: CGRect(x: 400, y: 300, width: 120, height: 90),
                         1: CGRect(x: 530, y: 0, width: 120, height: 90)]
        let layout = ImageViewer.Layout(size: Self.layout.size, topInset: 52, origin: CGPoint(x: 300, y: 0))
        let viewer = try openViewer([Self.screenshot, Self.screenshot], thumbnails: frames)
        viewer.layout = layout
        #expect(viewer.standsInForTile)
        viewer.canvasAppeared()
        defer { viewer.canvasDisappeared() }
        viewer.close()
        #expect(viewer.isClosing && viewer.closingFrame == frames.frames[0] && viewer.standsInForTile)
        viewer.finishClosing(try #require(viewer.session?.id))
        #expect(viewer.session == nil && viewer.closingFrame == nil && !viewer.standsInForTile)

        // Less than half of the second tile shows, so the image fades in place and the tile stays.
        let images = try (0..<2).map { _ in
            ChannelAttachment(mimeType: "image/png", base64: try solidPNG(width: 800, height: 600))
        }
        let source = TranscriptImageSource(messageID: "m1", sender: "Lead", timestamp: "2026-10-22T17:23:00Z")
        let api = try ChannelAPI(serverURL: "http://localhost:3210")
        viewer.open(images: images, at: 1, source: source, api: api, thumbnails: frames)
        viewer.layout = layout
        #expect(viewer.standsInForTile)
        viewer.close()
        #expect(viewer.isClosing && viewer.closingFrame == nil && !viewer.standsInForTile)
        viewer.finishClosing(try #require(viewer.session?.id))

        // Without a tile frame the image crossfades both ways.
        viewer.open(images: images, at: 0, source: source, api: api)
        #expect(!viewer.standsInForTile)
        viewer.close(animated: false)
    }

    @Test func theViewerNamesUnnamedImagesByPosition() throws {
        let viewer = try openViewer([Self.screenshot, Self.screenshot], at: 1, names: ["plan.png", nil])
        defer { viewer.close(animated: false) }
        #expect(viewer.presentation?.filename == "Image 2 of 2")
        #expect(viewer.accessibilityLabel == "Image 2 of 2 from Lead")
        viewer.show(0)
        #expect(viewer.accessibilityLabel == "Image 1 of 2 from Lead, plan.png")
    }

    @Test func onlyTheCurrentImageItsNeighborsAndTheOneJustLeftKeepABitmap() async throws {
        let sizes = (0..<5).map { CGSize(width: 800 + $0, height: 600) }
        let viewer = try openViewer(sizes)
        defer { viewer.close(animated: false) }
        await finishLoads(viewer)
        let file = try #require(viewer.items[0]?.file)
        #expect(decoded(viewer) == [0, 1])
        // A jump keeps the image it left while that page fades out.
        viewer.show(3)
        await finishLoads(viewer)
        #expect(decoded(viewer) == [0, 2, 3, 4])
        // The next step drops it, and each image keeps its file and size.
        viewer.show(4)
        #expect(viewer.items[0]?.image == nil && viewer.items[0]?.bitmap == nil)
        #expect(viewer.items[0]?.file == file && viewer.items[0]?.pixelSize == sizes[0])
        await finishLoads(viewer)
        #expect(decoded(viewer) == [3, 4])
        // One step lands on an image that's already decoded, so it never flashes blank.
        viewer.show(3)
        #expect(viewer.items[3]?.image != nil)
        await finishLoads(viewer)
        #expect(decoded(viewer) == [2, 3, 4])
        // Coming back decodes again from the same cached file.
        viewer.show(0)
        await finishLoads(viewer)
        #expect(decoded(viewer) == [0, 1, 3])
        #expect(viewer.items[0]?.file == file)
    }

    @Test func aCanceledLoadNeverPublishes() async throws {
        let viewer = try openViewer((0..<5).map { CGSize(width: 800 + $0, height: 600) })
        defer { viewer.close(animated: false) }
        let canceled = try #require(viewer.loads[0])
        viewer.show(2)
        viewer.show(4)
        #expect(viewer.loads[0] == nil)
        await canceled.value
        await finishLoads(viewer)
        #expect(decoded(viewer) == [2, 3, 4])
        #expect(viewer.items[0]?.failure == nil)
    }

    @Test func aReplacedLoadLeavesTheNewerLoadAlone() async throws {
        let viewer = try openViewer([Self.screenshot])
        defer { viewer.close(animated: false) }
        await finishLoads(viewer)
        // Both loads decode the same file, so either can finish first. Repeating makes sure the
        // replaced one finishes first in some rounds, where it used to clear the newer handle.
        for _ in 0..<20 {
            viewer.retry()
            let replaced = try #require(viewer.loads[0])
            viewer.retry()
            let newer = try #require(viewer.loads[0])
            await replaced.value
            if let current = viewer.loads[0] { #expect(current == newer) }
            await newer.value
            #expect(viewer.loads[0] == nil && viewer.items[0]?.bitmap != nil)
        }
    }

    @Test func viewerBitmapsArriveInTheDisplaySpaceSoCommitHasNothingToConvert() throws {
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        let source = try #require(context.makeImage())

        let ready = ImageViewer.displayReady(source, in: p3)
        #expect(ready.width == 4 && ready.height == 2 && ready.colorSpace?.name == CGColorSpace.displayP3)
        #expect(ready.alphaInfo == .premultipliedFirst && ready.byteOrderInfo == .order32Little)
        let bgra = try #require(ready.dataProvider?.data as Data?)
        #expect(abs(Int(bgra[2]) - 234) <= 3 && abs(Int(bgra[1]) - 51) <= 3 && abs(Int(bgra[0]) - 35) <= 3)
        #expect(ImageViewer.displayReady(source, in: nil) === source)
    }

    private func finishLoads(_ viewer: ImageViewer) async {
        for load in viewer.loads.values { await load.value }
    }

    private func decoded(_ viewer: ImageViewer) -> [Int] {
        viewer.items.filter { $0.value.bitmap != nil }.keys.sorted()
    }

    /// Opens inline PNGs whose sizes come from their headers, so the fit is known before decoding.
    private func openViewer(_ sizes: [CGSize], at index: Int = 0, names: [String?]? = nil,
                            thumbnails: ImageViewerThumbnailFrames? = nil) throws -> ImageViewer {
        let images = try sizes.enumerated().map { position, size in
            ChannelAttachment(name: names?[position], mimeType: "image/png",
                              base64: try solidPNG(width: Int(size.width), height: Int(size.height)))
        }
        let viewer = ImageViewer()
        viewer.reducesMotion = true
        viewer.open(images: images, at: index,
                    source: .init(messageID: "m1", sender: "Lead", timestamp: "2026-10-22T17:23:00Z"),
                    api: try ChannelAPI(serverURL: "http://localhost:3210"), thumbnails: thumbnails)
        viewer.layout = Self.layout
        return viewer
    }

    private func solidPNG(width: Int, height: Int) throws -> String {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return (data as Data).base64EncodedString()
    }
}

@MainActor
@Suite("Image viewer Live Text", .serialized, .enabled(if: ImageAnalyzer.isSupported))
struct ImageViewerLiveTextTests {
    /// Waits on the viewer's own load and analysis tasks rather than a deadline, since VisionKit's
    /// out-of-process analysis can take tens of seconds on a loaded machine.
    // Quarantined after VisionKit found no text in the roadmap image in local full runs (t1429). Owner: Transcript.
    @Test(.readsTextInImages, .timeLimit(.minutes(2)),
          .enabled(if: ProcessInfo.processInfo.environment["TOY_BOX_TEST_LIVE_TEXT_PAGING"] == "1",
                   "Quarantined pending cause identification (t1429). Opt in with TOY_BOX_TEST_LIVE_TEXT_PAGING=1."))
    func onlyTheSettledCurrentImageIsAnalyzed() async throws {
        let viewer = try Self.openViewer([Self.textPNG("Release notes ship Friday"),
                                          Self.textPNG("Quarterly roadmap review"), Self.textPNG(nil)])
        defer { viewer.close(animated: false) }
        // The current image and its neighbor load, but nothing is analyzed during the opening motion.
        await viewer.loads[0]?.value
        await viewer.loads[1]?.value
        #expect(viewer.items[0]?.bitmap != nil && viewer.items[1]?.bitmap != nil)
        #expect(viewer.analysisTask == nil && viewer.liveText == nil)
        viewer.openingDidSettle()
        try await Self.analysis(viewer, at: 0)
        #expect(viewer.liveText?.transcript.contains("Release") == true)
        // An image paged past before it settles is never analyzed.
        viewer.show(1)
        let pagedPast = try #require(viewer.analysisTask)
        viewer.show(0)
        #expect(pagedPast.isCancelled && viewer.analysisTask == nil)
        // An image without text has an analysis but no Live Text.
        viewer.show(2)
        await viewer.loads[2]?.value
        try await Self.analysis(viewer, at: 2)
        #expect(viewer.items[1]?.analysis == nil)
        #expect(viewer.liveText == nil)
        viewer.show(1)
        let roadmap = try await Self.analysis(viewer, at: 1)
        // A miss says whether VisionKit reads the same bitmap on a second, fresh analysis.
        var reread = "not needed"
        if viewer.liveText == nil, let bitmap = viewer.items[1]?.bitmap {
            let again = try? await ImageAnalyzer().analyze(bitmap, orientation: .up,
                                                           configuration: ImageAnalyzer.Configuration([.text]))
            reread = again.map { "\"\($0.transcript)\"" } ?? "an error"
        }
        #expect(viewer.liveText?.transcript.contains("roadmap") == true,
                "VisionKit read \"\(roadmap.transcript)\", and a fresh analysis of the same bitmap read \(reread)")
    }

    @Test(.readsTextInImages,
          .enabled(if: ProcessInfo.processInfo.environment["TOY_BOX_TEST_LIVE_TEXT_INTERACTION"] == "1"))
    func pressesOnTextReachLiveTextAndEverythingElseReachesTheViewer() async throws {
        let viewer = try Self.openViewer([Self.textPNG("Release notes ship Friday")])
        let window = Self.host(viewer)
        defer {
            viewer.close(animated: false)
            window.close()
        }
        try await waitUntil { viewer.liveText != nil }
        let content = try #require(window.contentView)
        let view = try #require(Self.find(ImageViewerLiveTextView.self, in: content))
        func point(_ x: CGFloat, _ y: CGFloat) throws -> CGPoint {
            let image = viewer.frame(at: 0, in: try #require(viewer.layout))
            let point = CGPoint(x: image.minX + image.width * x, y: image.minY + image.height * y)
            return view.convert(point, to: nil)
        }
        func isOverLiveText(_ point: CGPoint) -> Bool { view.isOverLiveText(view.convert(point, from: nil)) }
        // The text runs along the top of the image, so this also proves the overlay isn't flipped.
        let word = try point(0.15, 0.26)
        let blank = try point(0.15, 0.74)
        try await waitUntil { isOverLiveText(word) && !view.overlay.isSupplementaryInterfaceHidden }
        try await transcriptSettled(in: content) { view.overlay.layer?.presentation()?.frame ?? view.overlay.frame }
        // VisionKit establishes its native text tracking when the pointer enters the image.
        Self.send([(.mouseMoved, word, 0)], to: window)
        try await transcriptFrame(in: content)
        #expect(isOverLiveText(word))
        #expect(!isOverLiveText(blank))
        #expect(!view.overlay.isSupplementaryInterfaceHidden)

        // Double-clicking a word selects it rather than zooming.
        Self.click(window, at: word, count: 2)
        try await waitUntil { viewer.selectedLiveText != nil }
        #expect(viewer.selectedLiveText == "Release")
        #expect(!viewer.isZoomed)
        // The viewer takes the keyboard back and the selection stays, so Copy copies the text.
        try await waitUntil { !((window.firstResponder as? NSView)?.isDescendant(of: view.overlay) ?? false) }
        #expect(!viewer.isPressingLiveText)
        #expect(viewer.selectedLiveText == "Release")
        #expect(viewer.copiedItems.first?.canLoadObject(ofClass: NSString.self) == true)
        // Escape lets go of the selection first, then closes.
        viewer.escape()
        #expect(viewer.selectedLiveText == nil && viewer.session != nil && !viewer.isClosing)
        #expect(viewer.copiedItems.first?.canLoadObject(ofClass: NSImage.self) == true)

        // Dragging across words selects them.
        Self.drag(window, from: word, to: try point(0.36, 0.26), clicks: 2)
        try await waitUntil { viewer.selectedLiveText?.contains("notes") == true }
        #expect(viewer.selectedLiveText?.contains("Release") == true)
        #expect(!viewer.isZoomed && viewer.session != nil)
        viewer.escape()

        // Double-clicking elsewhere zooms, which hides the button but keeps the text selectable.
        Self.click(window, at: blank, count: 2)
        try await waitUntil { viewer.isZoomed }
        let zoomedWord = try point(0.15, 0.26)
        try await waitUntil { view.overlay.isSupplementaryInterfaceHidden && isOverLiveText(zoomedWord) }
        try await transcriptSettled(in: content) { view.overlay.layer?.presentation()?.frame ?? view.overlay.frame }
        #expect(view.overlay.isSupplementaryInterfaceHidden)
        #expect(isOverLiveText(zoomedWord))
        Self.click(window, at: zoomedWord, count: 2)
        try await waitUntil { viewer.selectedLiveText != nil }
        #expect(viewer.isZoomed)
        // A click away from the text lets go of the selection.
        Self.click(window, at: try point(0.15, 0.74), count: 1)
        try await waitUntil { viewer.selectedLiveText == nil }

        // While zoomed, a drag on text selects instead of panning.
        let pan = viewer.pan
        let start = try point(0.1, 0.26)
        #expect(isOverLiveText(start))
        Self.drag(window, from: start, to: CGPoint(x: start.x + 120, y: start.y), clicks: 2)
        try await waitUntil { viewer.selectedLiveText != nil }
        #expect(viewer.pan == pan && viewer.isZoomed)
        viewer.escape()
        #expect(viewer.selectedLiveText == nil && !viewer.isClosing)
        viewer.escape()
        #expect(viewer.isClosing)
    }

    @Test(.readsTextInImages, .enabled(if: transcriptTimingTestsEnabled))
    func theSelectionHighlightCoversItsTextAndTheButtonStaysInTheImagesCorner() async throws {
        let page = try #require(Self.screenshotImage())
        let analysis = try await ImageAnalyzer().analyze(page.image, orientation: .up,
                                                         configuration: ImageAnalyzer.Configuration([.text]))
        let view = ImageViewerLiveTextView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        view.wantsLayer = true
        // The window stays deferred and never reaches WindowServer. An event from WindowServer that arrives
        // while a test awaits stops the test runner's run loop and ends the process, and VisionKit draws and
        // hit-tests without one.
        let window = KeyWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer {
            view.stop()
            window.close()
        }
        let line = 4

        // Fitted below a 52-point toolbar, the image sits 22 points below the canvas's center, and
        // zoomed and panned it can sit anywhere.
        let fitted = CGRect(x: 200, y: 218, width: 600, height: 408)
        let zoomed = CGRect(x: -20, y: -150, width: 1200, height: 816)
        for frame in [fitted, zoomed] {
            view.present(analysis: analysis, in: frame, animated: false)
            view.layoutSubtreeIfNeeded()
            view.overlay.resetSelection()
            try await waitUntil { view.overlay.text.contains(page.lines[line]) }
            try await transcriptSettled(in: view) { transcriptLayerPixels(of: view) }
            let unselected = transcriptLayerPixels(of: view)
            view.overlay.selectedRanges = [try #require(view.overlay.text.range(of: page.lines[line]))]
            #expect(view.overlay.selectedText == page.lines[line])
            var highlight: CGRect?
            try await waitUntil {
                highlight = transcriptChangedBounds(unselected, transcriptLayerPixels(of: view), width: 1000)
                return highlight != nil
            }
            let drawn = try #require(highlight)
            let text = page.bounds(of: line, in: frame)
            let tolerance = max(3, text.height / 4)
            #expect(abs(drawn.midY - text.midY) <= tolerance, "highlight \(drawn) over text \(text) in \(frame)")
            #expect(abs(drawn.minX - text.minX) <= tolerance, "highlight \(drawn) over text \(text) in \(frame)")
            #expect(abs(drawn.maxX - text.maxX) <= tolerance, "highlight \(drawn) over text \(text) in \(frame)")
        }

        // VisionKit's button sits 8 points inside the fitted image's bottom-trailing corner.
        view.overlay.resetSelection()
        view.present(analysis: analysis, in: fitted, animated: false)
        view.layoutSubtreeIfNeeded()
        let button = CGPoint(x: fitted.maxX - 21, y: fitted.maxY - 21)
        try await waitUntil { view.target(at: button).control }
        for point in [CGPoint(x: fitted.maxX - 21, y: fitted.maxY - 45), CGPoint(x: fitted.maxX - 45, y: fitted.maxY - 21),
                      CGPoint(x: fitted.maxX + 4, y: fitted.maxY - 21), CGPoint(x: fitted.maxX - 21, y: fitted.maxY + 4)] {
            #expect(!view.target(at: point).control, "button at \(point)")
        }
    }

    @Test func onlyPointerEventsOnWhatVisionKitDrawsAreRoutedToIt() {
        typealias Target = ImageViewerLiveTextView.Target
        let text = Target(text: true)
        let selected = Target(text: true, hasSelection: true)
        let control = Target(control: true)
        for type: NSEvent.EventType in [.leftMouseDown, .mouseMoved, .cursorUpdate] {
            #expect(ImageViewerLiveTextView.routes(type, to: text))
            #expect(ImageViewerLiveTextView.routes(type, to: control))
            #expect(!ImageViewerLiveTextView.routes(type, to: Target(hasSelection: true)))
        }
        // The text menu only opens on a selection. Everywhere else a right-click is unchanged.
        #expect(!ImageViewerLiveTextView.routes(.rightMouseDown, to: text))
        #expect(ImageViewerLiveTextView.routes(.rightMouseDown, to: selected))
        #expect(!ImageViewerLiveTextView.routes(.rightMouseDown, to: Target(control: true, hasSelection: true)))
        // Scrolling, pinching and swiping always reach the viewer.
        for type: NSEvent.EventType in [.scrollWheel, .magnify, .smartMagnify, .swipe, .gesture, .keyDown] {
            #expect(!ImageViewerLiveTextView.routes(type, to: selected))
        }
        #expect(!ImageViewerLiveTextView.routes(nil, to: selected))
    }

    @Test func theButtonMatchesTheImageCornerBeneathIt() throws {
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        /// A 600 x 400 image in `fill`, with its bottom-trailing or top-trailing 128-pixel square in `corner`.
        func image(_ fill: CGColor, corner: CGColor? = nil, top: Bool = false) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8,
                                                 bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(fill)
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
            if let corner {
                context.setFillColor(corner)
                // Core Graphics draws from the bottom-left.
                context.fill(CGRect(x: 472, y: top ? 272 : 0, width: 128, height: 128))
            }
            return try #require(context.makeImage())
        }
        func tone(_ image: CGImage) throws -> ImageViewerCornerTone {
            try #require(ImageViewerCornerTone(image, pixelsPerPoint: 2))
        }
        // Only the 64-point square under the button counts, at the display's scale.
        #expect(try tone(image(white)).isLight(over: 0))
        #expect(try !tone(image(white, corner: black)).isLight(over: 1))
        #expect(try tone(image(black, corner: white)).isLight(over: 0))
        #expect(try !tone(image(black, corner: white, top: true)).isLight(over: 1))
        #expect(try tone(image(white)).luminance > 0.99)
        // Where the image is transparent, the canvas behind it decides.
        let clear = try tone(image(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)))
        #expect(clear.coverage == 0)
        #expect(clear.isLight(over: 1) && !clear.isLight(over: 0))
        // Mid gray sits below the threshold, since relative luminance is linear.
        #expect(try !tone(image(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))).isLight(over: 1))

        let dark = try #require(NSAppearance(named: .darkAqua))
        let light = try #require(NSAppearance(named: .aqua))
        let paper = ImageViewerCornerTone(luminance: 1, coverage: 1)
        let night = ImageViewerCornerTone(luminance: 0.02, coverage: 1)
        let cutout = ImageViewerCornerTone(luminance: 1, coverage: 0)
        #expect(ImageViewerLiveTextView.overlayAppearance(for: paper, in: dark) == .aqua)
        #expect(ImageViewerLiveTextView.overlayAppearance(for: night, in: light) == .darkAqua)
        #expect(ImageViewerLiveTextView.overlayAppearance(for: cutout, in: dark) == .darkAqua)
        #expect(ImageViewerLiveTextView.overlayAppearance(for: cutout, in: light) == .aqua)
        #expect(ImageViewerLiveTextView.overlayAppearance(for: nil, in: dark) == nil)
    }

    @Test func aWhiteScreenshotInADarkWindowGetsALightButtonAndAWindowMenu() async throws {
        // The viewer measures each image once, as it decodes.
        let viewer = try Self.openViewer([Self.textPNG("Release notes ship Friday")])
        defer { viewer.close(animated: false) }
        try await waitUntil { viewer.items[0]?.cornerTone != nil }
        let tone = try #require(viewer.items[0]?.cornerTone)
        #expect(tone.isLight(over: 0))

        let view = ImageViewerLiveTextView()
        view.appearance = NSAppearance(named: .darkAqua)
        view.cornerTone = tone
        #expect(view.overlay.appearance?.name == .aqua)
        #expect(view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        // The text menu belongs to the window, not the image.
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
                                                    timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1))
        let menu = view.overlayView(view.overlay, updatedMenuFor: NSMenu(), for: event, at: .zero)
        #expect(menu.appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        // The window changing doesn't change what's under the button, unless the canvas shows through.
        view.appearance = NSAppearance(named: .aqua)
        #expect(view.overlay.appearance?.name == .aqua)
        view.cornerTone = ImageViewerCornerTone(luminance: 1, coverage: 0)
        #expect(view.overlay.appearance?.name == .aqua)
        view.appearance = NSAppearance(named: .darkAqua)
        #expect(view.overlay.appearance?.name == .darkAqua)
        // Until an image is measured, the overlay follows the window.
        view.cornerTone = nil
        #expect(view.overlay.appearance == nil)
    }

    @Test func theTextMenuDropsVisionKitsImageItems() {
        let menu = NSMenu()
        func item(_ title: String, _ tag: Int) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.tag = tag
            menu.addItem(item)
        }
        item("Copy Image", ImageAnalysisOverlayView.MenuTag.copyImage)
        menu.addItem(.separator())
        item("Copy", 0)
        item("Look Up", 0)
        item("Translate", 0)
        menu.addItem(.separator())
        item("Share Image", ImageAnalysisOverlayView.MenuTag.shareImage)
        item("Look Up Item", ImageAnalysisOverlayView.MenuTag.lookupItem)
        ImageViewerLiveTextView.removeImageItems(from: menu)
        #expect(menu.items.map(\.title) == ["Copy", "Look Up", "Translate"])
    }

    // MARK: Helpers

    private static let source = TranscriptImageSource(messageID: "m1", sender: "Lead", timestamp: "2026-10-22T17:23:00Z")

    private static func api() throws -> ChannelAPI { try ChannelAPI(serverURL: "http://localhost:3210") }

    private static func openViewer(_ images: [String]) throws -> ImageViewer {
        let viewer = ImageViewer()
        viewer.reducesMotion = true
        viewer.open(images: images.map { ChannelAttachment(mimeType: "image/png", base64: $0) }, at: 0,
                    source: source, api: try api())
        viewer.layout = ImageViewer.Layout(size: CGSize(width: 1000, height: 800), topInset: 52)
        return viewer
    }

    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    /// Opt-in WindowServer interaction, separate from the default in-process rendering checks.
    private static func host(_ viewer: ImageViewer) -> NSWindow {
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.contentView = NSHostingView(rootView: ImageViewerCanvas().environment(viewer)
            .frame(width: 1000, height: 800))
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.orderFrontRegardless()
        window.makeKey()
        return window
    }

    private static func click(_ window: NSWindow, at point: CGPoint, count: Int) {
        send((1...count).flatMap { clicks in
            [(NSEvent.EventType.leftMouseDown, point, clicks), (.leftMouseUp, point, clicks)]
        }, to: window)
    }

    /// The test app can't become active, so AppKit holds back a lone press as the click that would bring
    /// the window forward, and only lets it through once another press follows. A double-click drag gets
    /// both through, and is also how Mac text is dragged a word at a time.
    private static func drag(_ window: NSWindow, from start: CGPoint, to end: CGPoint, clicks: Int = 1) {
        let moves = (1...8).map { step in
            let progress = CGFloat(step) / 8
            let point = CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)
            return (NSEvent.EventType.leftMouseDragged, point, clicks)
        }
        let presses = (1..<clicks).flatMap { count in
            [(NSEvent.EventType.leftMouseDown, start, count), (.leftMouseUp, start, count)]
        }
        send(presses + [(.leftMouseDown, start, clicks)] + moves + [(.leftMouseUp, end, clicks)], to: window)
    }

    /// Posts mouse events stamped a frame apart to the app's queue and dispatches them, so hit-testing sees
    /// the current event and local monitors and gesture recognizers run, as they do for a real press.
    private static func send(_ events: [(type: NSEvent.EventType, point: CGPoint, clicks: Int)], to window: NSWindow) {
        let start = ProcessInfo.processInfo.systemUptime
        let events = events.enumerated().compactMap { index, event in
            NSEvent.mouseEvent(with: event.type, location: event.point, modifierFlags: [],
                               timestamp: start + Double(index) / 60, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: event.clicks,
                               pressure: event.type == .leftMouseUp ? 0 : 1)
        }
        // Posting an event stops whichever run of the main run loop is current, to wake anything waiting
        // for events, and AppKit posts more while it handles a click. Under Swift's async main the current
        // run is the test runner's own, and stopping it ends the process, so all of this happens in a nested run.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
            let app = NSApplication.shared
            for event in events { app.postEvent(event, atStart: false) }
            while let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.1), inMode: .default,
                                            dequeue: true) {
                app.sendEvent(event)
            }
        }
        CFRunLoopRunInMode(.defaultMode, 0, true)
    }

    private static func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
        if let match = view as? V { return match }
        for subview in view.subviews {
            if let match = find(type, in: subview) { return match }
        }
        return nil
    }

    /// Waits for the analysis the viewer started, however long VisionKit takes, and requires a result.
    @discardableResult
    private static func analysis(_ viewer: ImageViewer, at position: Int,
                                 sourceLocation: SourceLocation = #_sourceLocation) async throws -> ImageAnalysis {
        let task = try #require(viewer.analysisTask, "No analysis started for image \(position)",
                                sourceLocation: sourceLocation)
        await task.value
        return try #require(viewer.items[position]?.analysis, "VisionKit returned no analysis for image \(position)",
                            sourceLocation: sourceLocation)
    }

    private static var visionKitReadsText: Bool?

    /// Whether VisionKit itself finds the text in a plain text image, decided once per run.
    static func probeVisionKitReadsText() async -> Bool {
        if let visionKitReadsText { return visionKitReadsText }
        let probe = LiveTextProbe()
        probe.start(textImage("Release notes ship Friday"))
        let deadline = ContinuousClock.now + .seconds(20)
        while probe.result == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let reads = probe.result ?? false
        visionKitReadsText = reads
        return reads
    }

    /// A 1200 x 600 white image with one line of black text along its top, or blank.
    private static func textPNG(_ text: String?) throws -> String {
        let image = try #require(textImage(text))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return (data as Data).base64EncodedString()
    }

    private static func textImage(_ text: String?) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 1200, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 600))
        if let text {
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            let font = CTFontCreateWithName("Helvetica" as CFString, 64, nil)
            let string = NSAttributedString(string: text, attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
            context.textPosition = CGPoint(x: 60, y: 420)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        return context.makeImage()
    }

    private struct ScreenshotPage {
        var image: CGImage
        var lines: [String]
        /// Each line's glyph bounds in pixels from the image's top-left.
        var glyphBounds: [CGRect]

        /// A line's glyph bounds where the image is shown at `frame`.
        func bounds(of line: Int, in frame: CGRect) -> CGRect {
            let x = frame.width / CGFloat(image.width), y = frame.height / CGFloat(image.height)
            let glyphs = glyphBounds[line]
            return CGRect(x: frame.minX + glyphs.minX * x, y: frame.minY + glyphs.minY * y,
                          width: glyphs.width * x, height: glyphs.height * y)
        }
    }

    /// A 2x screenshot of 14-point text on 20-point lines, 1200 x 816 pixels.
    private static func screenshotImage() -> ScreenshotPage? {
        let lines = ["Launch week checklist", "Release notes ship Friday", "Quarterly roadmap review",
                     "Design sync moves to Tuesday", "Reconnect fix lands tonight", "Beta testers get builds first",
                     "Menu bar extra slips a release", "Sidebar polish wraps Thursday"]
        let width = 1200, height = 816
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        let font = CTFontCreateWithName("Helvetica" as CFString, 28, nil)
        var glyphBounds: [CGRect] = []
        for (index, text) in lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]))
            let baseline = CGFloat(60 + index * 40)
            context.textPosition = CGPoint(x: 60, y: CGFloat(height) - baseline)
            CTLineDraw(line, context)
            // Glyph bounds run up from the baseline.
            let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            glyphBounds.append(CGRect(x: 60 + glyphs.minX, y: baseline - glyphs.maxY,
                                      width: glyphs.width, height: glyphs.height))
        }
        guard let image = context.makeImage() else { return nil }
        return ScreenshotPage(image: image, lines: lines, glyphBounds: glyphBounds)
    }

}

/// Analyzes one image on the main actor and records whether VisionKit found text in it.
@MainActor
private final class LiveTextProbe {
    var result: Bool?

    func start(_ image: CGImage?) {
        guard let image else { result = false; return }
        Task {
            let analysis = try? await ImageAnalyzer().analyze(image, orientation: .up,
                                                              configuration: ImageAnalyzer.Configuration([.text]))
            result = analysis?.hasResults(for: .text) == true
        }
    }
}

extension Trait where Self == ConditionTrait {
    /// GitHub's macOS runners report Live Text as supported but never read text in an image, so CI
    /// asks VisionKit directly and skips. Locally it stays a requirement.
    static var readsTextInImages: Self {
        .disabled("This CI runner's VisionKit doesn't read text in images") {
            guard ProcessInfo.processInfo.environment["CI"] != nil else { return false }
            return await !ImageViewerLiveTextTests.probeVisionKitReadsText()
        }
    }
}

func stackTestAgents(_ colors: [String]) -> [ChannelAgent] {
    colors.enumerated().map { index, color in
        ChannelAgent(id: "agent-\(index)", name: "Agent \(index)", avatar: .init(mark: "M4 12H20", color: color))
    }
}

@MainActor
func renderedTranscriptBitmap(_ content: some View, size: CGSize,
                              appearance: NSAppearance? = nil) async throws -> NSBitmapImageRep {
    let view = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
    view.frame = NSRect(origin: .zero, size: size)
    view.appearance = appearance
    func pixels() throws -> Data {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }
    try await transcriptSettled(in: view, reading: pixels)
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return bitmap
}

@MainActor
private final class TranscriptLayoutCapture {
    var frames: [String: TranscriptMessageFrame] = [:]
    var viewport = TranscriptViewport()
    var proxy: ScrollViewProxy?
    var hasLanded = false
}

@MainActor
private final class TranscriptGapLog {
    var values: [CGFloat] = []
}

@MainActor
private func transcriptFrame(in view: NSView) async throws {
    view.layoutSubtreeIfNeeded()
    view.window?.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(16))
}

/// Waits for three unchanged display frames instead of assuming layout finishes in a fixed interval.
@MainActor
private func transcriptSettled<Value: Equatable>(in view: NSView, reading: () throws -> Value) async throws {
    var previous = try reading()
    var unchanged = 0
    let deadline = ContinuousClock.now + .seconds(60)
    while unchanged < 3, ContinuousClock.now < deadline {
        try await transcriptFrame(in: view)
        let current = try reading()
        unchanged = current == previous ? unchanged + 1 : 0
        previous = current
    }
    try #require(unchanged == 3, "The transcript kept changing between display frames")
}

@MainActor
@Suite("Catch-up summary")
struct TranscriptCatchUpTests {
    /// Each test uses its own server, so the session's dismissals never cross tests.
    let server = URL(string: "https://catch-up-\(UUID().uuidString.lowercased()).invalid")!

    func make(unreadAfter: Int = 10, availability: IntelligenceAvailability = .available) -> TranscriptCatchUp? {
        TranscriptCatchUp.make(server: server, state: catchUpTestState(), openRequests: [], unreadAfter: unreadAfter,
                               filter: .all, isOn: true, using: StubChannelIntelligence(availability: availability))
    }

    /// The shared session's own suite covers eligibility, results and updates. The Mac adds the hold.
    @Test func anEligibleLandingHoldsUntilTheReaderMovesOrItsSummaryCollapses() async throws {
        #expect(make(availability: .unavailable(.modelNotReady)) == nil)
        let catchUp = try #require(make())
        #expect(catchUp.session.phase == .loading)
        #expect(catchUp.holdsLanding)
        catchUp.isPinned = false
        #expect(!catchUp.holdsLanding)

        let collapsing = try #require(make(unreadAfter: 9))
        collapsing.session.dismiss()
        try await waitUntil { collapsing.session.phase == .collapsed }
        #expect(!collapsing.holdsLanding)
    }

    @Test(.enabled(if: transcriptTimingTestsEnabled), arguments: [false, true])
    func aCardGrowingAboveTheViewportLeavesTheReaderInPlace(legacyScrollers: Bool) async throws {
        let ready = CatchUp(needsYou: nil, changes: (11...16).map {
            .init(text: "Lead moved update \($0) along, with enough detail to wrap the line.", sources: [$0])
        }, through: 40)
        let service = StubChannelIntelligence(results: [ready], holdsCatchUp: true)
        let messages = (1...40).map { catchUpTestMessage($0, repeats: $0 > 9 ? 3 : 1) }
        let harness = try await TranscriptHarness(messages: messages, seenThrough: 9, height: 800,
                                                  legacyScrollers: legacyScrollers, intelligence: service)
        defer {
            service.releaseCatchUp()
            await harness.close()
        }
        let clip = harness.scrollView.contentView
        if legacyScrollers { #expect(harness.scrollView.scrollerStyle == .legacy) }
        try await harness.waitUntil { harness.capture.hasLanded && service.catchUpCount == 1 }
        let divider = try #require(harness.capture.frames["divider-m10"]?.rect)
        try #require(divider.minY >= -0.5 && divider.minY < 120, "Landed with the divider at \(divider)")
        // Until the card is above the viewport, with its message still built below it.
        try await harness.scrollDown(byWheel: false) { (harness.capture.frames["m10"]?.rect.minY ?? 0) < -10 }
        let reading = harness.visibleFrames()
        try #require(reading.count >= 2)
        let height = harness.scrollView.documentView?.bounds.height ?? 0

        service.releaseCatchUp()
        try await harness.waitUntil { (harness.scrollView.documentView?.bounds.height ?? 0) > height + 40 }
        try await harness.settled()
        for (id, rect) in reading {
            let after = harness.capture.frames[id]?.rect ?? .null
            #expect(abs(after.minY - rect.minY) < 1, "\(id) moved from \(rect) to \(after)")
        }
    }
}

@MainActor
private final class TranscriptOpeningLog {
    /// The unread divider's frame in each pass drawn with the rows showing.
    var drawn: [CGRect?] = []
    var hiddenTurns = 0
}

private final class TranscriptReopenLog {
    struct Pass: CustomStringConvertible {
        var first: Int
        var last: Int
        var divider: CGFloat?
        var bottomGap: CGFloat
        var description: String { "\(first)–\(last) divider \(divider.map { "\($0)" } ?? "none") gap \(bottomGap)" }
    }

    var isRecording = false
    var drawn: [Pass] = []
    var hiddenTurns = 0
}

private final class StubChannelIntelligence: ChannelIntelligenceService {
    let availability: IntelligenceAvailability
    private let results: Mutex<[CatchUp?]>
    private let calls = Mutex(0)
    private let hold: Mutex<(isHeld: Bool, waiting: [CheckedContinuation<Void, Never>])>

    /// `holdsCatchUp` keeps every catch-up answer waiting until `releaseCatchUp()`.
    init(availability: IntelligenceAvailability = .available, results: [CatchUp?] = [],
         holdsCatchUp: Bool = false) {
        self.availability = availability
        self.results = Mutex(results)
        hold = Mutex((holdsCatchUp, []))
    }

    func releaseCatchUp() {
        let waiting = hold.withLock { hold in
            hold.isHeld = false
            defer { hold.waiting = [] }
            return hold.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    var catchUpCount: Int { calls.withLock { $0 } }

    /// Answers with each result in turn, then keeps answering with the last.
    func catchUp(_ request: CatchUpRequest) async -> CatchUp? {
        calls.withLock { $0 += 1 }
        await withCheckedContinuation { continuation in
            let isHeld = hold.withLock { hold in
                if hold.isHeld { hold.waiting.append(continuation) }
                return hold.isHeld
            }
            if !isHeld { continuation.resume() }
        }
        return results.withLock { $0.count > 1 ? $0.removeFirst() : $0.first ?? nil }
    }

    func altText(_ request: AltTextRequest) async -> String? { nil }
}

func catchUpTestMessage(_ sequence: Int, sender: ChannelMessageSender = .agent("lead"),
                        repeats: Int = 1) -> ChannelMessage {
    let sentence = "Update \(sequence) moves the launch checklist forward, with the reconnect fix verified and "
        + "the badge holding at zero unread."
    return ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-22T12:00:00Z", sender: sender,
                          content: .text(Array(repeating: sentence, count: repeats).joined(separator: " ")))
}

func catchUpTestState(through latest: Int = 30, seenThrough: Int = 10) -> ChannelState {
    let channel = Channel(id: "catch-up", name: "Catch-up", model: .init(provider: "test", name: "test"),
                          latestSequence: latest, seenThrough: seenThrough, updatedAt: "2026-10-22T12:00:00Z")
    return ChannelState(revision: 1, channel: channel, lead: .lead(id: "lead"), messages: (1...latest).map {
        catchUpTestMessage($0, sender: .agent("lead"))
    })
}

/// The view's layer tree rendered at one pixel per point, in rows from its top.
@MainActor
func transcriptLayerPixels(of view: NSView) -> [UInt32] {
    let width = Int(view.bounds.width), height = Int(view.bounds.height)
    var pixels = [UInt32](repeating: 0, count: width * height)
    pixels.withUnsafeMutableBytes { buffer in
        guard let layer = view.layer, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        if view.isFlipped {
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
    }
    return pixels
}

/// The bounds of every pixel that differs between two renders, in points from the top-left.
func transcriptChangedBounds(_ before: [UInt32], _ after: [UInt32], width: Int) -> CGRect? {
    var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
    for pixel in 0..<min(before.count, after.count) where before[pixel] != after[pixel] {
        let x = pixel % width, y = pixel / width
        minX = min(minX, x)
        maxX = max(maxX, x)
        minY = min(minY, y)
        maxY = max(maxY, y)
    }
    guard maxX >= 0 else { return nil }
    return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
}

func transcriptTestMessage(_ sequence: Int) -> ChannelMessage {
    ChannelMessage(id: "m\(sequence)", sequence: sequence, timestamp: "2026-10-22T12:00:00Z",
                   sender: .agent("lead"),
                   content: .text("Update \(sequence) has enough words to wrap onto a second line here."))
}

/// Separate lazy rows keep this fixture's initial window-space measurements independently settled.
func transcriptFindTestMessages(_ sequences: ClosedRange<Int>) -> [ChannelMessage] {
    sequences.map { sequence in
        var message = transcriptTestMessage(sequence)
        if sequence.isMultiple(of: 2) { message.sender = .user }
        return message
    }
}

/// Heights from 480 out by `count` steps and back again, like dragging the bottom edge and returning.
func transcriptResizeSteps(by step: CGFloat, count: Int) -> [CGFloat] {
    let out = (1...count).map { 480 + CGFloat($0) * step }
    return out + out.dropLast().reversed() + [480]
}

/// A test app never becomes active, so AppKit never makes its windows key. This one reports key
/// as AppKit would, with the same notifications.
private final class TranscriptKeyableWindow: NSWindow {
    private var isKey = false
    override var isKeyWindow: Bool { isKey }

    func setKey(_ key: Bool) {
        isKey = key
        NotificationCenter.default.post(name: key ? NSWindow.didBecomeKeyNotification
                                            : NSWindow.didResignKeyNotification, object: self)
    }
}

/// Tells the transcript whether its window is key, as `RootView` does from Shell's observer, in an
/// active scene.
private struct TranscriptKeyWindow: ViewModifier {
    let isObserved: Bool
    @ViewState private var isKey = false

    func body(content: Content) -> some View {
        if isObserved {
            content.environment(\.isKeyWindow, isKey)
                .environment(\.scenePhase, .active)
                .background(WindowObserver(onAttach: { _ in }, onChange: { key, _, _ in isKey = key }))
        } else {
            content
        }
    }
}

/// Hosts the real transcript against an in-memory channel server. The window never becomes key unless
/// a test makes it, so the transcript must otherwise never acknowledge what it shows.
@MainActor
private final class TranscriptHarness {
    let store: ChannelStore
    let interaction: ChannelInteraction
    let capture: TranscriptLayoutCapture
    private(set) var scrollView = NSScrollView()
    private let server: TranscriptServer
    private let transport: MockTransport
    private let session: URLSession
    private let outbox: ChannelOutbox
    /// Delivers the outbox's messages to this server, as the app's catalog does.
    private let catalog: ChannelCatalogStore
    private let window: NSWindow
    private var turnObserver: CFRunLoopObserver?
    private var onTurn: (@MainActor (TranscriptHarness) -> Void)?
    private let makeView: () -> NSView

    /// Lands at the bottom unless `seenThrough` leaves messages unread, in which case it lands at the first.
    /// A `resizable` transcript fills the window, so `resize(height:)` reaches it the way a live resize does.
    /// A `warm` store is live before the transcript appears, as when switching back to a channel.
    /// `onTurn` runs after every layout and display pass from the first one on.
    init(messages: [ChannelMessage], history: [ChannelMessage] = [], members: [ChannelAgent] = [],
         holdsHistory: Bool = false,
         seenThrough: Int? = nil, height: CGFloat = 480, resizable: Bool = false, warm: Bool = false,
         legacyScrollers: Bool = false,
         intelligence: any ChannelIntelligenceService = LiveChannelIntelligence.shared,
         find: TranscriptFind = TranscriptFind(),
         slowSendDelay: Duration = .seconds(1),
         observesKeyWindow: Bool = false,
         replyDraft: ComposerDraft? = nil,
         onTurn: (@MainActor (TranscriptHarness) -> Void)? = nil) async throws {
        let latest = messages.last?.sequence ?? 0
        let channel = Channel(id: "harness", name: "Harness", model: .init(provider: "test", name: "test"),
                              latestSequence: latest, seenThrough: seenThrough ?? latest,
                              updatedAt: "2026-10-22T12:00:00Z")
        let snapshot = try TranscriptServer.event(.snapshot(ChannelState(
            revision: 1, channel: channel, lead: .lead(id: "lead"), members: members, messages: messages)))
        let server = TranscriptServer(snapshot: snapshot, history: history, holdsHistory: holdsHistory)
        let transport = MockTransport { request, _ in try server.response(to: request) }
        let session = MockTransport.session()
        let store = ChannelStore(id: "harness", api: try ChannelAPI(serverURL: transport.address(), session: session))
        let outbox = ChannelOutbox(folder: FileManager.default.temporaryDirectory
            .appending(path: "tbm-transcript-outbox-\(UUID())", directoryHint: .isDirectory), retryWindow: 120)
        let catalog = ChannelCatalogStore(api: store.api)
        catalog.outbox = outbox
        store.outbox = outbox
        let interaction = ChannelInteraction()
        let capture = TranscriptLayoutCapture()
        if warm {
            store.connect()
            try await ToyBoxTesting.waitUntil("the store to load and connect") { store.isLoaded && store.phase.isConnected }
        }
        let makeView = {
            let view = NSHostingView(rootView: ConversationTranscript(store: store, find: find,
                                                                      slowSendDelay: slowSendDelay)
                .onPreferenceChange(TranscriptMessageFrames.self) { capture.frames = $0 }
                .onPreferenceChange(TranscriptLanded.self) { capture.hasLanded = $0 }
                .safeAreaBar(edge: .bottom, spacing: 0) { Color.clear.frame(height: 100) }
                .environment(interaction)
                .environment(\.transcriptReplyDraft, replyDraft)
                .environment(ArtifactOpener())
                .environment(\.channelIntelligence, intelligence)
                .modifier(TranscriptKeyWindow(isObserved: observesKeyWindow))
                .frame(width: resizable ? nil : 520, height: resizable ? nil : height))
            if resizable { view.sizingOptions = [] }
            return view
        }
        let view = makeView()
        self.makeView = makeView
        let window = TranscriptKeyableWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: height),
                                             styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        (self.server, self.transport, self.store, self.interaction) = (server, transport, store, interaction)
        (self.capture, self.session, self.window, self.outbox, self.catalog) = (capture, session, window, outbox, catalog)
        if let onTurn {
            self.onTurn = onTurn
            // After Core Animation's commit, so it sees each pass as drawn.
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true,
                                                              CFIndex.max) { [weak self] _, _ in
                MainActor.assumeIsolated { if let self { self.onTurn?(self) } }
            }
            turnObserver = observer
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        if !warm { store.connect() }
        if legacyScrollers {
            try await waitUntil { Self.findScrollView(in: view) != nil }
            try #require(Self.findScrollView(in: view)).scrollerStyle = .legacy
        }
        try await waitUntil { Self.findScrollView(in: view)?.documentView.map { $0.bounds.height > 800 } == true }
        scrollView = try #require(Self.findScrollView(in: view))
        if let seenThrough, seenThrough < latest {
            try await waitUntil { capture.hasLanded }
        } else {
            try await waitUntil { capture.hasLanded && abs(self.bottomGap) < 2 }
            try await settled()
        }
    }

    var scrollViewIfReady: NSScrollView? { Self.findScrollView(in: window.contentView ?? NSView()) }

    private static func findScrollView(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap(findScrollView(in:)).first
    }

    /// Leaves the channel and opens it again, as switching back to one viewed a while ago does. The store
    /// kept its last state while disconnected, and its reconnect asks for everything after that, which the
    /// server replays one event at a time, a display frame apart, before `resumed`.
    func reopen(replaying events: [ChannelSubscriptionEvent]) async throws {
        store.disconnect()
        server.state.withLock { $0.snapshot = Data() }
        let previous = streamRequests
        capture.frames = [:]
        capture.hasLanded = false
        let view = makeView()
        window.contentView = view
        store.captureUnreadBoundary()
        store.connect()
        try await waitUntil {
            streamRequests > previous && transport.pendingCount(for: TranscriptServer.streamPath) == 1
        }
        try await waitUntil { Self.findScrollView(in: view)?.documentView != nil }
        try await waitUntil { !self.capture.frames.isEmpty }
        scrollView = try #require(Self.findScrollView(in: view))
        for event in events {
            deliver(event)
            try await frame()
        }
    }

    var bottomGap: CGFloat {
        (scrollView.documentView?.bounds.height ?? 0) - scrollView.contentView.bounds.maxY
            + scrollView.contentInsets.bottom
    }

    var streamRequests: Int { requests { $0.path == TranscriptServer.streamPath } }

    var readRequests: Int { requests { $0.path.hasSuffix("/read") } }

    private func requests(_ matching: (URL) -> Bool) -> Int {
        transport.requests.filter { $0.url.map(matching) ?? false }.count
    }

    /// Brings the window forward offscreen and reports it key or not, as AppKit does.
    func setKey(_ key: Bool) {
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        (window as? TranscriptKeyableWindow)?.setKey(key)
    }

    var sendRequests: Int {
        transport.requests.filter { $0.httpMethod == "POST" && $0.url?.path == TranscriptServer.messagesPath }.count
    }

    var historyRequests: Int { requests { $0.path == TranscriptServer.messagesPath } }

    var frames: [String: TranscriptMessageFrame] {
        let top = scrollView.contentView.bounds.minY + scrollView.contentInsets.top
        return capture.frames.mapValues { TranscriptCoordinates.viewportFrame($0, top: top) }
    }

    /// Each row's frame in the window, from the top of its content view.
    var windowFrames: [String: CGRect] {
        guard let content = window.contentView else { return [:] }
        let corner = scrollView.convert(NSPoint(x: 0, y: scrollView.isFlipped ? 0 : scrollView.bounds.height), to: nil)
        let top = content.frame.height - corner.y + scrollView.contentInsets.top
        return frames.mapValues { $0.rect.offsetBy(dx: corner.x, dy: top) }
    }

    var findField: NSSearchField? {
        func find(in view: NSView) -> NSSearchField? {
            view as? NSSearchField ?? view.subviews.lazy.compactMap(find(in:)).first
        }
        return window.contentView.flatMap(find(in:))
    }

    func visibleWindowFrames() -> [String: CGRect] {
        windowFrames.filter { id, rect in
            capture.frames[id]?.sequence ?? 0 > 0 && rect.minY >= 0 && rect.maxY <= window.contentLayoutRect.height - 100
        }
    }

    func isVisible(_ id: String) -> Bool {
        guard let rect = frames[id]?.rect else { return false }
        return isVisible(rect)
    }

    private func isVisible(_ rect: CGRect) -> Bool {
        return rect.minY >= 0 && rect.maxY <= scrollView.contentView.bounds.height - scrollView.contentInsets.bottom
    }

    /// Frames of the messages wholly inside the unobscured viewport. Dividers come and go as pages join runs.
    func visibleFrames() -> [String: CGRect] {
        frames.reduce(into: [:]) { result, entry in
            if entry.value.sequence > 0, isVisible(entry.value.rect) { result[entry.key] = entry.value.rect }
        }
    }

    /// The rows' opacity as drawn. SwiftUI applies it to the views hosting the rows' window probe.
    var rowsOpacity: CGFloat {
        func probe(in view: NSView) -> NSView? {
            view is TranscriptWindowProbe.ProbeView ? view : view.subviews.lazy.compactMap(probe(in:)).first
        }
        var view = window.contentView.flatMap(probe(in:))
        guard view != nil else { return 0 }
        var opacity: CGFloat = 1
        while let current = view {
            opacity *= current.isHidden ? 0 : current.alphaValue
            view = current.superview
        }
        return opacity
    }

    /// Waits up to a deadline rather than a count of cycles, since a starved runner stretches each cycle.
    func waitUntil(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        try await ToyBoxTesting.waitUntil(
            "the transcript's expected state. Landed: \(capture.hasLanded), gap: \(bottomGap), "
                + "clip: \(scrollView.contentView.bounds), "
                + "document: \(String(describing: scrollView.documentView?.bounds))",
            in: window.contentView, fileID: sourceLocation.fileID, line: sourceLocation.line, condition)
    }

    func frame() async throws {
        try await transcriptFrame(in: try #require(window.contentView))
    }

    func settled() async throws {
        struct Layout: Equatable {
            var frames: [String: TranscriptMessageFrame]
            var clip: CGRect
            var document: CGRect?
        }
        try await transcriptSettled(in: try #require(window.contentView)) {
            Layout(frames: capture.frames, clip: scrollView.contentView.bounds,
                   document: scrollView.documentView?.bounds)
        }
    }

    /// Settles, then waits until `value` also holds still across display frames.
    func settled<Value: Equatable>(holding value: () -> Value) async throws {
        try await settled()
        try await transcriptSettled(in: try #require(window.contentView), reading: value)
    }

    /// AppKit ignores synthesized wheel events while the screen is locked or the display sleeps.
    static var wheelEventsApply: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool != true && CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }

    /// Scrolls toward older messages one mouse wheel notch at a time, or by dragging the scroller: AppKit
    /// moves the clip view between live-scroll notifications, which SwiftUI reports as an interaction.
    func scrollUp(byWheel: Bool, until condition: () -> Bool) async throws {
        try await scroll(towardOlder: true, byWheel: byWheel, until: condition)
    }

    func scrollDown(byWheel: Bool, until condition: () -> Bool) async throws {
        try await scroll(towardOlder: false, byWheel: byWheel, until: condition)
    }

    private func scroll(towardOlder: Bool, byWheel: Bool, until condition: () -> Bool) async throws {
        let clip = scrollView.contentView
        let deadline = ContinuousClock.now + .seconds(60)
        if byWheel {
            while !condition(), ContinuousClock.now < deadline {
                let notch = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                                 wheel1: towardOlder ? 3 : -3, wheel2: 0, wheel3: 0))
                scrollView.scrollWheel(with: try #require(NSEvent(cgEvent: notch)))
                try await frame()
            }
        } else {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
            while !condition(), ContinuousClock.now < deadline {
                let y = towardOlder ? clip.bounds.minY - 30 : clip.bounds.minY + 30
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(-scrollView.contentInsets.top, y)))
                scrollView.reflectScrolledClipView(clip)
                NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
                try await frame()
            }
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        }
        try #require(condition(), "Stopped at \(clip.bounds.minY) with a gap of \(bottomGap)")
        try await settled()
    }

    /// Moves the bottom or right edge as dragging it does: AppKit lays out and draws the new size synchronously.
    func resize(width: CGFloat? = nil, height: CGFloat? = nil) {
        let frame = window.frame
        let size = CGSize(width: width ?? frame.width, height: height ?? frame.height)
        window.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height),
                        display: true)
    }

    /// Drags the right edge through each width, as the user does, with AppKit's live-resize notifications
    /// around it, then lets go.
    func drag(throughWidths widths: [CGFloat]) async throws {
        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        for width in widths {
            resize(width: width)
            try await frame()
        }
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        try await settled()
    }

    func push(_ message: ChannelMessage, revision: Int) {
        deliver(.change(.message(message), revision: revision))
    }

    func deliver(_ event: ChannelSubscriptionEvent) {
        if let data = try? TranscriptServer.event(event) {
            transport.sendPendingBody(data, path: TranscriptServer.streamPath)
        }
    }

    /// Sends through the outbox, as the composer does. Unless held, the server refuses it.
    @discardableResult
    func send(_ text: String) async -> UUID {
        await outbox.send(text, to: store.id, on: store.api.baseURL)
    }

    /// Holds every send until `confirmSend(_:)` answers it with the server's copy.
    func holdSends() {
        server.state.withLock { $0.holdsSends = true }
    }

    // A held send and a held page share a path, so no test holds both at once.
    var heldSends: Int { transport.pendingCount(for: TranscriptServer.messagesPath) }

    func confirmSend(_ message: ChannelMessage) throws {
        transport.sendPendingBody(try JSONEncoder().encode(message), path: TranscriptServer.messagesPath)
        transport.finishPendingResponses(path: TranscriptServer.messagesPath)
    }

    /// Answers the held page with the one it asked for. The store loads one page at a time. Unless
    /// `holdingMore`, every page after it is answered at once.
    func releaseHistory(holdingMore: Bool = true) {
        server.state.withLock { $0.holdsHistory = holdingMore }
        transport.sendPendingBody(server.state.withLock { $0.heldPage }, path: TranscriptServer.messagesPath)
        transport.finishPendingResponses(path: TranscriptServer.messagesPath)
    }

    /// Fails the held pages with an empty answer the store can't read, and answers every page after them.
    func failHistory() {
        server.state.withLock { $0.holdsHistory = false }
        transport.finishPendingResponses(path: TranscriptServer.messagesPath)
    }

    func close() async {
        if let turnObserver { CFRunLoopRemoveObserver(CFRunLoopGetMain(), turnObserver, .commonModes) }
        turnObserver = nil
        await store.close()
        catalog.outbox = nil
        try? FileManager.default.removeItem(at: outbox.folder)
        window.close()
        session.invalidateAndCancel()
    }
}

/// An in-memory channel server on `MockTransport`: a snapshot stream that stays open for pushed events,
/// history pages that can be held until released, sends that can be held until confirmed or are
/// otherwise refused, and a 503 for every other request, like an unavailable server.
private final class TranscriptServer: Sendable {
    struct State {
        var snapshot: Data
        var history: [ChannelMessage]
        var holdsHistory: Bool
        var holdsSends = false
        var heldPage = Data()
    }

    static let streamPath = "/api/v1/channels/harness"
    static let messagesPath = streamPath + "/messages"

    let state: Mutex<State>

    init(snapshot: Data, history: [ChannelMessage], holdsHistory: Bool) {
        state = Mutex(State(snapshot: snapshot, history: history, holdsHistory: holdsHistory))
    }

    static func event(_ event: ChannelSubscriptionEvent) throws -> Data {
        Data(("data: " + String(decoding: try JSONEncoder().encode(event), as: UTF8.self) + "\n\n").utf8)
    }

    func response(to request: URLRequest) throws -> MockResponse {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path
        let before = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }?
            .first { $0.name == "before" }?.value.flatMap { Int($0) }
        return try state.withLock { state in
            if method == "GET", request.value(forHTTPHeaderField: "Accept") == "text/event-stream" {
                return MockResponse(contentType: "text/event-stream", body: state.snapshot, keepOpen: true)
            }
            if method == "POST", path == Self.messagesPath {
                return state.holdsSends ? MockResponse(keepOpen: true)
                    : try .json(["error": "The message was refused."], status: 422)
            }
            guard method == "GET", path == Self.messagesPath, let before else {
                return try .json(["error": "The server is unavailable."], status: 503)
            }
            let messages = Array(state.history.filter { $0.sequence < before }.suffix(30))
            let page = Data(#"{"revision":1,"messages":"#.utf8) + (try JSONEncoder().encode(messages)) + Data("}".utf8)
            guard state.holdsHistory else { return MockResponse(body: page) }
            state.heldPage = page
            return MockResponse(keepOpen: true)
        }
    }
}

/// One long agent message, hovered by calling its tracking methods
/// directly, since a test's posted moves never reach SwiftUI's hover tracking.
@MainActor
private final class HoveredMessage {
    let host: NSView
    /// Its own, as each transcript has, so another test's scrolling never holds this message back.
    let pointer = TranscriptPointer()
    private let window: NSWindow

    init(id: String) async throws {
        pointer.location = { .zero }
        let lead = ChannelAgent.lead(id: "lead")
        let store = ChannelStore(id: "selection", api: try ChannelAPI(serverURL: "https://selection.invalid"))
        let message = ChannelMessage(id: id, sequence: 1, timestamp: "2026-10-22T10:00:00Z", sender: .agent("lead"),
                                     content: .text(String(repeating: "A paragraph long enough to wrap. ", count: 6)
                                         + "\n\nA second paragraph."))
        let item = try #require(TranscriptItem.items(TranscriptRowBuilder().rows([message], lead: lead, members: [])).last)
        let channel = TranscriptRowChannel(agents: [lead], id: "selection", historyStart: 1, api: store.api)
        host = NSHostingView(rootView:
            TranscriptRowContent(item: item, channel: channel, statusReactions: [:], highlightedSequence: nil,
                                 catchUp: nil, store: store, expandedMessageIds: [], onSetExpanded: { _, _ in })
                .padding(20)
                .frame(width: 600, height: 300, alignment: .topLeading)
                .coordinateSpace(name: "transcript-viewport")
                .environment(\.transcriptPointer, pointer)
                .environment(ChannelInteraction()))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.borderless],
                           backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        try await settled()
    }

    func platformViews() -> Int {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return all(host).count
    }

    /// Waits on the result rather than a fixed delay, which a starved test runner can outlast.
    func waitUntil(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        try await ToyBoxTesting.waitUntil(in: host, fileID: sourceLocation.fileID, line: sourceLocation.line, condition)
    }

    func settled() async throws {
        try await transcriptSettled(in: host, reading: platformViews)
    }

    /// A pointer event over the message's text. Each move needs its own point, since SwiftUI ignores
    /// a hover that doesn't move.
    func hover(x: CGFloat = 120) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: CGPoint(x: x, y: 300 - 92), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0))
    }

    func close() { window.close() }
}

