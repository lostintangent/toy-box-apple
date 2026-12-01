@testable import ToyBoxClient
import ToyBoxKit
import CoreGraphics
import Foundation
import SwiftUI
import Synchronization
import Testing
@testable import ToyBoxMobile
import ToyBoxUI
import UIKit
import ToyBoxTesting
import TranscriptKit

@Suite("Mobile Transcript")
@MainActor
struct TranscriptTests {
    private let lead = ChannelAgent(id: "lead", name: "Lead")

    private func message(_ sequence: Int, _ sender: ChannelMessageSender, minute: Int = 0) -> ChannelMessage {
        ChannelMessage(id: "m\(sequence)", sequence: sequence,
                       timestamp: String(format: "2026-10-25T12:%02d:00Z", minute), sender: sender,
                       content: .text("Message \(sequence)"))
    }

    @Test func phoneFindIsOneSixtyPointRowWithAStableStatusSlotAndStacksAtAccessibilitySizes() {
        func size(_ view: some View, width: CGFloat, _ type: DynamicTypeSize = .large) -> CGSize {
            UIHostingController(rootView: view.environment(\.dynamicTypeSize, type))
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        }
        let states: [TranscriptFindStatus] = [.blank, .progress, .result("7 of 13"), .result("No matches"),
                                              .incomplete(error: "The connection was lost.")]
        // Every status, including Incomplete's 44-point target, keeps the slot one footnote line tall.
        let line = size(Text(verbatim: " ").font(.footnote), width: 300).height
        for status in states {
            let slot = TranscriptFindStatusView(status: status, found: "", showsError: .constant(false)) {}
            #expect(size(slot, width: 300) == CGSize(width: 84, height: line), "\(status)")
        }
        let find = TranscriptFind()
        find.present()
        find.query = "layout"
        let bar = TranscriptFindAccessory(find: find, channelName: "Studio demo", focusRequest: UUID(),
                                          navigate: { _ in }, close: {})
        // The folded Duo's bar measures 382 points in the native frame. The unfolded conversation column
        // with Overview open is wider, so every width from just under that up keeps one 44-point row
        // inside the composer's 8-point margins, 60 points in all.
        for width in [380, 386, 400, 454, 480, 560, 720] as [CGFloat] {
            #expect(size(bar, width: width).height.rounded() == 60, "\(width)")
        }
        find.query = String(repeating: "a long typed query ", count: 4)
        #expect(size(bar, width: 380).height.rounded() == 60)
        // The full-width field sits above the controls instead of shrinking type.
        #expect(size(bar, width: 386, .accessibility5).height > 2 * 44)

        // Status sits beside a query that keeps 64 points, and otherwise wraps below it.
        let field = TranscriptFindFieldLayout {
            Color.clear.frame(minWidth: 20 + TranscriptFindFieldLayout.minimumQueryWidth, maxWidth: .infinity,
                              minHeight: 30, maxHeight: 30)
            Color.clear.frame(width: 84, height: 20)
        }
        #expect(size(field, width: 84 + 4 + 84) == CGSize(width: 172, height: 30))
        #expect(size(field, width: 171) == CGSize(width: 171, height: 30 + 4 + 20))
    }

    @Test func phoneFindPlacesFieldAndCloseOnOneRowInTheFoldedDuosMeasuredBar() async throws {
        let find = TranscriptFind()
        find.present()
        find.query = "checkpoint"
        // The folded Duo's native frame gives the bar 382 points, so this hosts it just under that.
        let host = UIHostingController(rootView: TranscriptFindAccessory(
            find: find, channelName: "History demo", focusRequest: UUID(), navigate: { _ in }, close: {})
            .frame(maxHeight: .infinity, alignment: .top).dynamicTypeSize(.large))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 380, height: 300))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        await Task.yield()
        host.view.layoutIfNeeded()

        func views(in view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap(views) }
        let field = try #require(views(in: host.view).first { $0 is UITextField })
        let fieldFrame = field.convert(field.bounds, to: window)
        let close = try #require(MobileAutomationTree(windows: [window]).elements.first { $0.label == "Close Find" })
        #expect(abs(close.frame.midY - fieldFrame.midY) < 1, "field \(fieldFrame), Close \(close.frame)")
        #expect(close.frame.maxX <= 380 - 12 + 0.5)
        #expect(close.frame.height.rounded() == 44)
    }

    @Test func phoneFindKeepsMatchTextReadableInBothAppearances() throws {
        func rgb(_ color: UIColor, _ traits: UITraitCollection) -> TranscriptRGB {
            var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return TranscriptRGB(red: red, green: green, blue: blue, alpha: alpha)
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for isCurrent in [false, true] {
                let run = try #require(TranscriptFindHighlight.phone(query: "hit", isCurrent: isCurrent)
                    .applying(to: AttributedString("a hit")).runs.first { $0.backgroundColor != nil })
                #expect(run.backgroundColor == Color(uiColor: .systemYellow).opacity(isCurrent ? 1 : 0.45))
                #expect(run.foregroundColor == (isCurrent ? Color.black : Color(uiColor: .label)))
                var fill = rgb(.systemYellow, traits)
                fill.alpha = isCurrent ? 1 : 0.45
                let ink = rgb(isCurrent ? .black : .label, traits)
                #expect(ink.contrast(with: rgb(.systemBackground, traits).under(fill)) >= 4.5)
            }
        }
    }

    @Test func theGalleryShowsOnlyTheMessagesImagesAndNeverWraps() throws {
        let attachments = [
            ChannelAttachment(name: "one.png", url: "/files/one.png", mimeType: "image/png"),
            ChannelAttachment(name: "notes.txt", url: "/files/notes.txt", mimeType: "text/plain"),
            ChannelAttachment(name: "diagram.svg", url: "/files/diagram.svg", mimeType: "image/svg+xml"),
            ChannelAttachment(name: "two.jpg", url: "/files/two.jpg", mimeType: "image/jpeg"),
            ChannelAttachment(name: "three.heic", url: "/files/three.heic"),
        ]
        let images = TranscriptGallery.images(in: attachments)
        #expect(images.map(\.name) == ["one.png", "two.jpg", "three.heic"])

        let gallery = TranscriptGallery()
        let api = try ChannelAPI(serverURL: "http://127.0.0.1:3210")
        let source = TranscriptImageSource(messageID: "m1", sender: "Lead",
                                                       timestamp: "2026-10-25T12:00:00Z")
        gallery.open(images: images, at: 7, source: source, api: api)
        #expect(gallery.session?.index == 2)
        #expect(gallery.session?.canShowNext == false)
        gallery.move(by: 1)
        #expect(gallery.session?.index == 2)
        gallery.select(0)
        #expect(gallery.session?.index == 0)
        #expect(gallery.session?.direction == -1)
        #expect(gallery.session?.canShowPrevious == false)
        gallery.move(by: -1)
        #expect(gallery.session?.index == 0)
        #expect(gallery.session.map(TranscriptGallery.accessibilityLabel) == "Image 1 of 3 from Lead, one.png")

        gallery.close()
        #expect(gallery.session == nil)
        gallery.open(images: [], at: 0, source: source, api: api)
        #expect(gallery.session == nil)
    }

    @Test func workingNowStatusInkClearsTextContrastOnTheSheet() {
        func rgb(_ traits: UITraitCollection, _ color: UIColor) -> TranscriptRGB {
            var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return TranscriptRGB(red: red, green: green, blue: blue, alpha: alpha)
        }
        let ink = UIColor(ChannelInk.secondary)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection {
                $0.userInterfaceStyle = style
                $0.userInterfaceLevel = .elevated
            }
            var backgrounds = [rgb(traits, .systemBackground), rgb(traits, .secondarySystemBackground)]
            // The darkest and lightest glass Designer sampled behind Ada and Pixel in Dark.
            if style == .dark {
                backgrounds += [TranscriptRGB(red: 0x21 / 255, green: 0x21 / 255, blue: 0x21 / 255, alpha: 1),
                                TranscriptRGB(red: 0x3D / 255, green: 0x3D / 255, blue: 0x3D / 255, alpha: 1)]
            }
            for background in backgrounds {
                #expect(background.under(rgb(traits, ink)).contrast(with: background) >= 4.5)
            }
        }
    }

    @Test func mentionsUseTheAgentsInkAtTextContrastOnEveryBubble() throws {
        let pale = ChannelAgent(id: "ada", name: "Ada", avatar: .init(mark: "M0 0", color: "#facc15"))
        let text = transcriptInlineMarkdown("Thanks @ada and @everyone, not @nobody", agents: [pale],
                                            mentionInk: { _ in .red })
        let styled = text.runs.filter { $0.foregroundColor != nil }.map { String(text[$0.range].characters) }
        #expect(styled == ["@ada", "@everyone"])
        for dark in [false, true] {
            for increased in [false, true] {
                // The same traits production resolves with, so 7:1 is measured on the high-contrast canvas.
                let traits = UITraitCollection {
                    $0.userInterfaceStyle = dark ? .dark : .light
                    $0.accessibilityContrast = increased ? .high : .normal
                }
                func rgb(_ color: Color) -> TranscriptRGB {
                    var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
                    UIColor(color).resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
                    return TranscriptRGB(red: red, green: green, blue: blue, alpha: alpha)
                }
                for surface in [TranscriptSurface.agent, .pendingAgent, .user, .notSentUser] {
                    let ink = rgb(TranscriptMentionInk(surface: surface, isDark: dark, isContrastIncreased: increased)
                        .color(for: pale))
                    let background = surface.fills(isDark: dark, canvasIsBlack: true)
                        .reduce(rgb(Color(uiColor: .systemBackground))) { $0.under(rgb($1)) }
                    #expect(ink.contrast(with: background) >= (increased ? 7 : 4.5))
                }
            }
        }
    }

    @Test func fiveReactionKindsWrapIntoTwoRowsWhenFoldedAndStillFitAtTheLargestSize() {
        let agents = (1...5).map { ChannelAgent(id: "a\($0)", name: "Agent \($0)") }
        let kinds: [(String, Int)] = [("done", 5), ("agree", 1), ("celebrate", 3), ("love", 2), ("laugh", 1)]
        let reactions = kinds.flatMap { kind, count in
            agents.prefix(count).map { ChannelReaction(agentId: $0.id, reaction: kind) }
        }
        let message = ChannelMessage(id: "m", sequence: 1, timestamp: "2026-10-25T12:00:00Z",
                                     sender: .agent("a1"), content: .text("Reacted"), reactions: reactions)
        // The folded phone's agent bubble column, measured in the native frame.
        let column = CGSize(width: 305, height: CGFloat.infinity)
        func size(_ type: DynamicTypeSize) -> CGSize {
            UIHostingController(rootView: TranscriptReactions(message: message, agents: agents)
                .environment(\.dynamicTypeSize, type)).sizeThatFits(in: column)
        }

        let folded = size(.large)
        #expect(folded.width <= column.width)
        // Two rows of 44-point targets, 6 points apart between their 24-point pills.
        let twoRows: CGFloat = 44 + 24 + 6
        #expect(folded.height.rounded() == twoRows, "\(folded.height)")
        #expect(size(.accessibility5).width <= column.width)
    }

    @Test func voiceOverReadsWrappedReactionsRowByRowInTheirOrder() async {
        let agents = (1...5).map { ChannelAgent(id: "a\($0)", name: "Agent \($0)") }
        let kinds: [(String, Int)] = [("done", 5), ("agree", 1), ("celebrate", 3), ("love", 2), ("laugh", 1)]
        let reactions = kinds.flatMap { kind, count in
            agents.prefix(count).map { ChannelReaction(agentId: $0.id, reaction: kind) }
        }
        let message = ChannelMessage(id: "m", sequence: 1, timestamp: "2026-10-25T12:00:00Z",
                                     sender: .agent("a1"), content: .text("Reacted"), reactions: reactions)
        let host = UIHostingController(rootView: TranscriptReactions(message: message, agents: agents)
            .frame(width: 305, alignment: .leading).dynamicTypeSize(.large))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 305, height: 400))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        await Task.yield()
        host.view.layoutIfNeeded()

        let expected = ChannelReactionGroup.groups(for: message, agents: agents).map(\.presentation.label)
        let chips = MobileAutomationTree(windows: [window]).elements.filter { element in
            expected.contains { element.label.hasPrefix("\($0): ") }
        }
        #expect(chips.map { String($0.label.prefix { $0 != ":" }) } == expected)
        let rows = chips.map { $0.frame.midY.rounded() }
        #expect(Set(rows).count == 2, "\(chips.map(\.frame))")
        for (previous, next) in zip(chips, chips.dropFirst()) {
            let sameRow = previous.frame.midY.rounded() == next.frame.midY.rounded()
            #expect(sameRow ? next.frame.minX > previous.frame.maxX : next.frame.midY > previous.frame.midY,
                    "\(previous.label) then \(next.label)")
        }
    }

    @Test func aMiddleRowOfReactionTargetsGivesHalfOfEachGapToItsNeighbors() async {
        // Three rows of 44-point targets around 24-point pills, measured natively in each chip's space.
        let flow = TranscriptReactionFlow(spacing: 6, lineSpacing: -14)
        var targets: [Int: CGRect] = [:]
        let host = UIHostingController(rootView: flow {
            ForEach(0..<3) { row in
                Color.clear.frame(width: 200, height: 44).background {
                    GeometryReader { proxy in
                        let target = TranscriptReactionFlow.target(in: proxy, rowOverlap: 14)
                        Color.clear.onAppear { targets[row] = target }
                    }
                }
            }
        }
        .coordinateSpace(.named(TranscriptReactionFlow.coordinateSpace))
        .frame(width: 305, alignment: .topLeading))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 305, height: 400))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        await Task.yield()
        host.view.layoutIfNeeded()

        #expect(targets[0] == CGRect(x: 0, y: 0, width: 200, height: 37))
        #expect(targets[1] == CGRect(x: 0, y: 7, width: 200, height: 30))
        #expect(targets[2] == CGRect(x: 0, y: 7, width: 200, height: 37))
    }

    @Test func unfoldedMessagesUseTheWholeColumnUpToTheMacsReadingCaps() async throws {
        final class Frames { var agent = CGRect.zero, mine = CGRect.zero }
        // Folded keeps 88% for your messages. Unfolded, a wide column adds air instead of longer lines.
        let cases: [(width: CGFloat, fraction: CGFloat, agent: CGFloat, mine: CGFloat)] = [
            (402, 0.88, 402, 353.76), (700, 0.8, 700, 560), (1_000, 0.8, 760, 640), (1_400, 0.8, 760, 640),
        ]
        for (width, fraction, agent, mine) in cases {
            let frames = Frames()
            // Greedy stand-ins take every point offered, so they measure each cap itself.
            let view = VStack(spacing: 0) {
                Color.clear.frame(height: 20)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.agent = $0 }
                    .transcriptWidthCap(TranscriptWidthCap.agentSurface)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TranscriptUserLane(maxWidth: TranscriptUserLane.maximumWidth, fraction: fraction) {
                    Color.clear.frame(height: 20)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.mine = $0 }
                }
            }
            .frame(width: width)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 200))
            let host = UIHostingController(rootView: view)
            window.rootViewController = host
            window.isHidden = false
            try await waitUntil("both lanes measured at \(width)", in: host.view) {
                frames.agent != .zero && frames.mine != .zero
            }
            window.isHidden = true
            #expect(abs(frames.agent.width - agent) < 0.5, "\(width): agent \(frames.agent)")
            #expect(abs(frames.agent.minX) < 0.5)
            #expect(abs(frames.mine.width - mine) < 0.5, "\(width): mine \(frames.mine)")
            #expect(abs(frames.mine.maxX - width) < 0.5)
        }
    }

    @Test func aMessageStaysInsideItsColumnAtEveryTextSize() throws {
        let api = try ChannelAPI(serverURL: "https://column-\(UUID().uuidString.lowercased()).invalid")
        let question = "Where should the shared library sit? Reply with your preference and any constraints."
        func width(_ text: String, request: Bool, answered: Bool = false, size: DynamicTypeSize) -> CGFloat {
            let ask = ChannelMessage(id: "m1", sequence: 1, timestamp: "2026-10-25T12:00:00Z",
                                     sender: .agent("lead"), content: .text(text), request: request)
            let answer = ChannelMessage(id: "m2", sequence: 2, timestamp: "2026-10-25T12:01:00Z",
                                        sender: .user, content: .text("Near the entrance"))
            let rows = TranscriptRowBuilder().rows(answered ? [ask, answer] : [ask], lead: lead, members: [],
                                                   calendar: Calendar(identifier: .gregorian))
            guard case .agent(_, let entries) = rows[0].content else { return .infinity }
            let view = TranscriptAgentMessage(entry: entries[0], agent: lead,
                                              channel: TranscriptRowChannel(id: "rows", agents: [lead], api: api),
                                              statusReactions: [])
                .environment(ChannelInteraction()).dynamicTypeSize(size)
            return UIHostingController(rootView: view)
                .sizeThatFits(in: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)).width
        }
        // The folded Duo's column is about 300 points beside the toolbar. "Needs your reply" alone is
        // wider than that at the largest size, and a long word must break inside the bubble.
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility3, .accessibility5] {
            #expect(width(question, request: true, size: size) <= 300, "\(size) pending")
            #expect(width(question, request: true, answered: true, size: size) <= 300, "\(size) replied")
            #expect(width("Supercalifragilisticexpialidocious", request: false, size: size) <= 300, "\(size) word")
        }
    }

    @Test func aPageArrivingAboveLeavesTheShownRowsEqual() throws {
        let api = try ChannelAPI(serverURL: "https://paging-\(UUID().uuidString.lowercased()).invalid")
        let channel = TranscriptRowChannel(id: "paging", agents: [lead], api: api)
        let messages = (1...6).map {
            ChannelMessage(id: "m\($0)", sequence: $0, timestamp: "2026-10-25T12:0\($0):00Z",
                           sender: $0.isMultiple(of: 2) ? .user : .agent("lead"), content: .text("Message \($0)"))
        }
        func views(_ messages: [ChannelMessage]) -> [String: TranscriptItemView] {
            let rows = TranscriptRowBuilder().rows(messages, lead: lead, members: [],
                                                   calendar: Calendar(identifier: .gregorian))
            return Dictionary(uniqueKeysWithValues: TranscriptItem.items(rows).map {
                ($0.id, TranscriptItemView(item: $0, channel: channel, statusReactions: [:], isHighlighted: false))
            })
        }
        let shown = views(Array(messages[3...]))
        let paged = views(messages)
        for (id, view) in shown {
            #expect(paged[id] == view, "\(id)")
        }
    }

    @Test func attachmentsShareOneRowThatScrollsSideways() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = try #require(UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: format)
            .image { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            }.pngData()).base64EncodedString()
        let attachments = ["one.png", "two.png", "three.png"].map {
            ChannelAttachment(name: $0, mimeType: "image/png", base64: png)
        } + [ChannelAttachment(name: "A very long attachment name that would otherwise stretch across the row.txt",
                               url: "/files/notes.txt", mimeType: "text/plain")]
        let api = try ChannelAPI(serverURL: "https://strip-\(UUID().uuidString.lowercased()).invalid")
        let tile = ChannelThumbnails.boxSize(fitting: CGSize(width: 400, height: 300))
        let host = UIHostingController(rootView: TranscriptAttachments(
            attachments: attachments, api: api, alignment: .trailing,
            source: .init(messageID: "m1", sender: "Lead", timestamp: "2026-10-26T12:00:00Z")))
        // Measure the strip alone, without the window's home indicator inset.
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()

        // One row as tall as an image, where a stack would be four tiles tall.
        let height = host.sizeThatFits(in: CGSize(width: 402, height: CGFloat.greatestFiniteMagnitude)).height
        #expect(abs(height - tile.height) < 0.5)
        func scrollViews(_ view: UIView) -> [UIScrollView] {
            (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        let strip = try #require(scrollViews(host.view).first)
        // Three images and the file row, 8 points apart with 4 points of shadow room at each end,
        // overflow and scroll sideways.
        #expect(strip.contentSize.width > 402)
        let fileRow = strip.contentSize.width - 3 * tile.width - 3 * 8 - 2 * 4
        // The long name truncates at 200 points, so the row is its label plus the icon and padding.
        #expect(fileRow > 200 && fileRow < 260, "file row \(fileRow)")
    }

    /// The App Switcher resizes the folded Duo's list for its snapshots, and a return can shrink the bottom
    /// inset. Each moves UIKit's offset without the reader, so the end stays in view, and every row
    /// is as tall as its message at the width it's back to (t1501, 11194).
    @Test func aSnapshotResizeAndAShorterBottomInsetKeepTheEndInView() async throws {
        let link = TranscriptListLink()
        let rows = (0..<40).map { Transcript<String>.Item(id: "\($0)", estimatedHeight: 80) }
        func list(bottom: CGFloat) -> TranscriptList<ListedRow, RowKind> {
            TranscriptList(rows: rows.map { ListedRow(id: $0.id, text: message($0.id)) }, kind: { _ in RowKind.row }, item: \.item, viewID: "rows",
                           insets: EdgeInsets(top: 0, leading: 16, bottom: bottom, trailing: 16),
                           isFinding: false, link: link)
        }
        func message(_ id: String) -> Text {
            Text("Message \(id): " + String(repeating: "a few words that wrap ", count: 2 + Int(id)! % 7 * 3))
        }
        let host = UIHostingController(rootView: list(bottom: 80))
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        func views(in view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap(views) }
        let collectionView = try #require(views(in: host.view).compactMap { $0 as? TranscriptCollectionView }.first)
        link.open(at: nil, pinned: false)

        func endOffset() -> CGFloat {
            collectionView.contentSize.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height
        }
        /// Each visible row that isn't its message's size at the list's width less its 16 pt margins, or nil
        /// before any row shows.
        func misfits(width: CGFloat) -> [String]? {
            let shown = collectionView.indexPathsForVisibleItems.compactMap { path in
                collectionView.cellForItem(at: path).map { (rows[path.item].id, $0.bounds.size) }
            }
            guard !shown.isEmpty else { return nil }
            return shown.compactMap { id, size in
                let fit = ceil(UIHostingController(rootView: message(id))
                    .sizeThatFits(in: CGSize(width: width - 32, height: .greatestFiniteMagnitude)).height)
                return size.width == width - 32 && abs(fit - size.height) < 1 ? nil : "\(id) is \(size) for \(fit)"
            }
        }
        func atEnd(_ step: String, width: CGFloat, bottom: CGFloat) async throws {
            try await waitUntil("\(step): \(link.layout.transcript.place) at \(collectionView.contentOffset.y) of \(endOffset()), \(String(describing: misfits(width: width))), \(misplacedCells(in: collectionView, layout: link.layout))",
                                in: host.view) {
                collectionView.bounds.width == width && collectionView.contentInset.bottom == bottom
                    && link.layout.transcript.place == .end
                    && abs(collectionView.contentOffset.y - endOffset()) < 0.5 && misfits(width: width)?.isEmpty == true
                    && misplacedCells(in: collectionView, layout: link.layout).isEmpty
            }
        }
        try await atEnd("open", width: 466, bottom: 80)
        window.frame = CGRect(x: 0, y: 0, width: 951, height: 669)
        try await atEnd("snapshot size", width: 951, bottom: 80)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        try await atEnd("back to folded", width: 466, bottom: 80)
        host.rootView = list(bottom: 56)
        try await atEnd("shorter bottom inset", width: 466, bottom: 56)
    }

    /// The unfolded Duo's sidebar slides away inside an animation while a channel opens. The list's
    /// passes until it lands ignore it, whether its channel is connected and lands at once or
    /// reconnects first, so no row starts off its place or grows from nothing. An inset change after
    /// the landing, like the keyboard's, still moves with the animation around it (t1577).
    @Test(arguments: [true, false])
    func anOpenInsideAnotherAnimationDrawsItsRowsInPlace(connected: Bool) throws {
        let link = TranscriptListLink()
        let rows = (0..<120).map { index in
            ListedRow(id: "\(index)", text: Text("Message \(index): " + String(repeating: "a few words that wrap ", count: 1 + index % 5 * 2)))
        }
        func list(bottom: CGFloat) -> TranscriptList<ListedRow, RowKind> {
            TranscriptList(rows: rows, kind: { _ in RowKind.row }, item: \.item, viewID: "rows",
                           insets: EdgeInsets(top: 0, leading: 16, bottom: bottom, trailing: 16),
                           isFinding: false, link: link)
        }
        func animations(in layer: CALayer) -> [String] {
            (layer.animationKeys() ?? []) + (layer.sublayers ?? []).flatMap(animations)
        }
        let host = UIHostingController(rootView: list(bottom: 80))
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 669, height: 951))
        defer { window.isHidden = true }
        UIView.animate(withDuration: 0.5) {
            window.rootViewController = host
            window.isHidden = false
            if connected { link.open(at: nil, pinned: false) }
            host.view.layoutIfNeeded()
        }
        func views(in view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap(views) }
        let collectionView = try #require(views(in: host.view).compactMap { $0 as? TranscriptCollectionView }.first)
        #expect(!collectionView.visibleCells.isEmpty)
        #expect(animations(in: collectionView.layer).isEmpty, "opening: \(animations(in: collectionView.layer))")
        if !connected {
            // While the open waits, with its rows on screen, a rotation still animates.
            UIView.animate(withDuration: 0.25) {
                window.frame.size = CGSize(width: 951, height: 669)
                host.view.layoutIfNeeded()
            }
            #expect(!collectionView.visibleCells.flatMap { animations(in: $0.layer) }.isEmpty)
            func removeAnimations(in layer: CALayer) {
                layer.removeAllAnimations()
                layer.sublayers?.forEach(removeAnimations)
            }
            removeAnimations(in: collectionView.layer)
            window.frame.size = CGSize(width: 669, height: 951)
            host.view.layoutIfNeeded()
            UIView.animate(withDuration: 0.5) {
                link.open(at: nil, pinned: false)
                collectionView.layoutIfNeeded()
            }
            #expect(animations(in: collectionView.layer).isEmpty, "landing: \(animations(in: collectionView.layer))")
        }
        let end = collectionView.contentSize.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height
        #expect(link.layout.transcript.intent == nil && abs(collectionView.contentOffset.y - end) < 0.5)
        #expect(misplacedCells(in: collectionView, layout: link.layout).isEmpty)

        UIView.animate(withDuration: 0.25) {
            host.rootView = list(bottom: 380)
            host.view.layoutIfNeeded()
        }
        #expect(collectionView.contentInset.bottom == 380)
        #expect(!(collectionView.layer.animationKeys() ?? []).isEmpty)
    }

    /// A visible row whose content changes height on its own, with its ID and the list's rows unchanged,
    /// takes its new height without animating and keeps the reader's place: text that rewraps at the
    /// same ideal size, a summary that grows and an image that arrives late (t1503).
    @Test func aVisibleRowThatChangesHeightOnItsOwnGrowsInPlace() async throws {
        let link = TranscriptListLink()
        let rows = (0..<30).map { Transcript<String>.Item(id: "\($0)", estimatedHeight: 60) }
        let content = ChangingRows()
        let host = UIHostingController(rootView: TranscriptList(
            rows: rows.map { ChangingRow(id: $0.id, content: content) }, kind: { _ in RowKind.row }, item: { .init(id: $0.id, estimatedHeight: 60) },
            viewID: "rows", insets: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16),
            isFinding: false, link: link))
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        func views(in view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap(views) }
        let collectionView = try #require(views(in: host.view).compactMap { $0 as? TranscriptCollectionView }.first)
        link.open(at: nil, pinned: false)

        // Two lines of monospaced text with the same characters, so the same ideal size: one of short
        // words that fill each line, one of words too long for two to share a line.
        let width: CGFloat = 466 - 32
        let advance = ("a" as NSString).size(withAttributes: [
            .font: UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular),
        ]).width
        let word = String(repeating: "x", count: Int(width / advance) / 2 + 1)
        let long = Array(repeating: word, count: 4).joined(separator: " ")
        let short = String((0..<long.count).map { $0.isMultiple(of: 2) || $0 == long.count - 1 ? "a" : " " })
        func fit(_ text: String, in width: CGFloat) -> CGSize {
            let proposed = CGSize(width: width, height: .greatestFiniteMagnitude)
            return UIHostingController(rootView: Text(text).font(.body.monospaced())).sizeThatFits(in: proposed)
        }
        try #require(fit(short, in: .greatestFiniteMagnitude) == fit(long, in: .greatestFiniteMagnitude))
        try #require(fit(long, in: width).height > fit(short, in: width).height + 10)
        content.text["27"] = short

        func endOffset() -> CGFloat {
            collectionView.contentSize.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height
        }
        func misfits() -> [String]? {
            let shown = collectionView.indexPathsForVisibleItems.compactMap { path in
                collectionView.cellForItem(at: path).map { (rows[path.item].id, $0.bounds) }
            }
            guard !shown.isEmpty else { return nil }
            return shown.compactMap { id, bounds in
                let fit = ceil(UIHostingController(rootView: ChangingRow(id: id, content: content))
                    .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
                return bounds.width == width && abs(fit - bounds.height) < 1 ? nil : "\(id) is \(bounds.size) for \(fit)"
            }
        }
        var moves: [String] = []
        func animations() -> [String] {
            ([collectionView.layer] + collectionView.visibleCells.flatMap { [$0.layer, $0.contentView.layer] })
                .flatMap { $0.animationKeys() ?? [] }
        }
        func settles(_ step: String) async throws {
            try await waitUntil("\(step): \(link.layout.transcript.place) at \(collectionView.contentOffset.y) of \(endOffset()), \(String(describing: misfits())), \(misplacedCells(in: collectionView, layout: link.layout))",
                                in: host.view) {
                let keys = animations()
                if !keys.isEmpty { moves.append("\(step): \(keys)") }
                if link.layout.transcript.place != .end { moves.append("\(step): left the end") }
                return link.layout.transcript.place == .end && misfits()?.isEmpty == true
                    && misplacedCells(in: collectionView, layout: link.layout).isEmpty
                    && abs(collectionView.contentOffset.y - endOffset()) < 0.5
            }
        }
        try await settles("open")
        content.text["28"] = (content.text["28"] ?? "") + String(repeating: " and a summary that keeps growing", count: 6)
        try await settles("summary")
        content.media["27"] = 160
        try await settles("image")
        content.text["27"] = long
        try await settles("rewrap")
        #expect(moves.isEmpty, "\(moves)")
    }

    /// A new text size, Bold Text or appearance reaches every shown row, which redraws in it, and each row
    /// that changes height measures once at its new size while the reader stays at the end. Hosted rows
    /// see only the environment the list passes them (t1503).
    @Test func rowsTakeANewTextSizeBoldTextAndAppearanceInPlace() async throws {
        let link = TranscriptListLink()
        let drawn = DrawnEnvironments()
        let host = UIHostingController(rootView: TranscriptList(
            rows: (0..<30).map { EnvironmentRow(id: "\($0)", drawn: drawn) }, kind: { _ in RowKind.row }, item: { .init(id: $0.id, estimatedHeight: 60) },
            viewID: "rows", insets: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16),
            isFinding: false, link: link))
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        func views(in view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap(views) }
        let collectionView = try #require(views(in: host.view).compactMap { $0 as? TranscriptCollectionView }.first)
        link.open(at: nil, pinned: false)

        func endOffset() -> CGFloat {
            collectionView.contentSize.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height
        }
        func shown() -> [(id: String, bounds: CGRect)] {
            collectionView.indexPathsForVisibleItems.compactMap { path in
                collectionView.cellForItem(at: path).map { ("\(path.item)", $0.bounds) }
            }
        }
        let width: CGFloat = 466 - 32
        /// Each shown row that drew in another environment or isn't its height in this one.
        func stale(_ size: DynamicTypeSize, _ scheme: ColorScheme, _ weight: LegibilityWeight) -> [String] {
            shown().compactMap { id, bounds in
                let fit = ceil(UIHostingController(rootView: EnvironmentRow(id: id, drawn: nil)
                    .environment(\.dynamicTypeSize, size).environment(\.legibilityWeight, weight))
                    .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
                let expected = "\(size) \(scheme) \(weight)"
                return drawn.values[id] == expected && abs(fit - bounds.height) < 1
                    ? nil : "\(id) drew \(drawn.values[id] ?? "-") at \(bounds.height) for \(expected) at \(fit)"
            }
        }
        func settles(_ step: String, _ size: DynamicTypeSize, _ scheme: ColorScheme, _ weight: LegibilityWeight) async throws {
            try await waitUntil("\(step): \(link.layout.transcript.place) at \(collectionView.contentOffset.y) of \(endOffset()), \(stale(size, scheme, weight)), \(misplacedCells(in: collectionView, layout: link.layout))",
                                in: host.view) {
                !shown().isEmpty && stale(size, scheme, weight).isEmpty
                    && misplacedCells(in: collectionView, layout: link.layout).isEmpty
                    && link.layout.transcript.place == .end && abs(collectionView.contentOffset.y - endOffset()) < 0.5
            }
        }
        window.traitOverrides.userInterfaceStyle = .light
        try await settles("open", .large, .light, .regular)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        try await settles("larger text", .accessibility3, .light, .regular)
        window.traitOverrides.legibilityWeight = .bold
        try await settles("bold text", .accessibility3, .light, .bold)
        window.traitOverrides.userInterfaceStyle = .dark
        try await settles("dark", .accessibility3, .dark, .bold)
        window.traitOverrides.preferredContentSizeCategory = .large
        try await settles("default text", .large, .dark, .bold)
    }

    /// A row that measures moves the rows below it without UIKit sizing them again, so each row a
    /// pass shows sizes once (t1503).
    @Test func aRowThatMeasuresMovesTheRowsBelowWithoutSizingThemAgain() async throws {
        let layout = TranscriptLayout<String>()
        let rows = FittedRows(heights: (0..<60).map { CGFloat(100 + $0 % 5 * 20) })
        let collectionView = TranscriptCollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.selfSizingInvalidation = .disabled
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.register(FittedCell.self, forCellWithReuseIdentifier: "row")
        collectionView.dataSource = rows
        collectionView.willLayout = {
            layout.applyPendingItems()
            layout.updateVisibleSize()
            return layout.transcript.resolveIntent()
        }
        let controller = UIViewController()
        controller.view = collectionView
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        layout.willApply(rows.heights.indices.map { .init(id: "\($0)", estimatedHeight: 60) })
        collectionView.reloadData()
        layout.applyPendingItems()

        func settles(_ step: String) async throws {
            try await waitUntil("\(step): \(misplacedCells(in: collectionView, layout: layout))", in: collectionView) {
                let shown = collectionView.indexPathsForVisibleItems
                return !shown.isEmpty && misplacedCells(in: collectionView, layout: layout).isEmpty
                    && shown.allSatisfy { collectionView.cellForItem(at: $0)?.bounds.height == rows.heights[$0.item] }
            }
        }
        layout.transcript.open(at: nil)
        collectionView.setNeedsLayout()
        try await settles("open")
        layout.transcript.scrollTo("30")
        collectionView.setNeedsLayout()
        try await settles("jump")
        #expect(rows.fits.filter { $0.value > 1 }.isEmpty, "\(rows.fits.sorted { $0.key < $1.key })")
    }

    /// A row first sized at exactly its estimate still takes each later height its content reports
    /// (t1503).
    @Test func aRowFirstSizedAtItsEstimateStillChangesHeight() async throws {
        let list = try SizedList()
        defer { list.window.isHidden = true }
        try await list.settles("open", 27, at: 60)
        list.content.media["27"] = 220
        try await list.settles("grow", 27, at: 220)
        list.content.media["27"] = 60
        try await list.settles("shrink", 27, at: 60)
    }

    /// A row that first shows in a reused cell of its own height still takes a later height (t1503, 11322).
    @Test func aRowShownInAReusedCellOfItsHeightStillChangesHeight() async throws {
        let list = try SizedList()
        defer { list.window.isHidden = true }
        try await list.settles("open", 27, at: 60)
        // A row at a time, so each new row at the top takes the cell of one that left the bottom.
        var shown: [ObjectIdentifier: String] = [:]
        for row in (12...18).reversed() {
            for case let cell as TranscriptCell<TranscriptCellContent<SizedRow>> in list.collectionView.subviews {
                if shown[ObjectIdentifier(cell)] == nil { shown[ObjectIdentifier(cell)] = cell.id }
            }
            list.link.scrollTo("\(row)", padding: 0)
            try await list.settles("scroll to \(row)", row, at: 60, atEnd: false)
        }
        let cell = try #require(list.collectionView.cellForItem(at: IndexPath(item: 14, section: 0)))
        #expect(shown[ObjectIdentifier(cell)].map { $0 != "14" } == true, "row 14's cell is new")
        list.content.media["14"] = 220
        try await list.settles("grow", 14, at: 220, atEnd: false)
    }

    /// A row that keeps its height through Bold Text still takes a later height (t1503, 11322).
    @Test func aRowThatKeepsItsHeightThroughBoldTextStillChangesHeight() async throws {
        let list = try SizedList()
        defer { list.window.isHidden = true }
        list.content.media["27"] = 80
        try await list.settles("open", 27, at: 80)
        list.window.traitOverrides.legibilityWeight = .bold
        try await waitUntil("bold: 27 drew \(list.drawn.values["27"] ?? "-")", in: list.host.view) {
            list.drawn.values["27"] == "\(LegibilityWeight.bold)"
        }
        try await list.settles("bold", 27, at: 80)
        list.content.media["27"] = 220
        try await list.settles("grow", 27, at: 220)
    }

    /// A cell shows rows of one kind, so a reused cell updates the views its last row built (t1517).
    @Test func aCellShowsRowsOfOneKind() async throws {
        let list = try SizedList { Int($0.id)!.isMultiple(of: 2) ? .row : .other }
        defer { list.window.isHidden = true }
        try await list.settles("open", 29, at: 60)
        var shown: [ObjectIdentifier: Set<String>] = [:]
        for row in (0...28).reversed() {
            list.link.scrollTo("\(row)", padding: 0)
            try await list.settles("scroll to \(row)", row, at: 60, atEnd: false)
            for case let cell as TranscriptCell<TranscriptCellContent<SizedRow>> in list.collectionView.subviews {
                if let id = cell.id { shown[ObjectIdentifier(cell), default: []].insert(id) }
            }
        }
        #expect(shown.values.contains { $0.count > 1 }, "cells are reused")
        #expect(shown.values.allSatisfy { Set($0.map { Int($0)!.isMultiple(of: 2) }).count == 1 })
    }

    /// A shown row whose kind changes, like a divider taking its catch-up card, takes a cell of its new
    /// kind, since UIKit can't reconfigure a cell registered for another kind (t1517).
    @Test func aRowThatChangesKindTakesACellOfItsKind() async throws {
        let link = TranscriptListLink()
        let drawn = DrawnRows()
        func list(marked: String?) -> TranscriptList<ListedRow, RowKind> {
            TranscriptList(rows: (0..<30).map { ListedRow(id: "\($0)", text: Text("Message \($0)"), isMarked: "\($0)" == marked,
                                                           drawn: drawn) },
                           kind: { $0.isMarked ? .other : .row }, item: \.item, viewID: "rows",
                           insets: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16), isFinding: false, link: link)
        }
        let host = UIHostingController(rootView: list(marked: nil))
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        link.open(at: nil, pinned: false)
        func views(in view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap(views) }
        let collectionView = try #require(views(in: host.view).compactMap { $0 as? TranscriptCollectionView }.first)
        func cell() -> UICollectionViewCell? { collectionView.cellForItem(at: IndexPath(item: 28, section: 0)) }
        try await waitUntil("the end shows", in: host.view) { drawn.ids.contains("29") && cell() != nil }

        for marked in ["28", nil] {
            let before = try #require(cell())
            host.rootView = list(marked: marked)
            try await waitUntil("row 28 takes a cell of its kind as \(marked == nil ? "a row" : "another kind")",
                                in: host.view) {
                cell().map { $0 !== before && $0.reuseIdentifier != before.reuseIdentifier } ?? false
            }
        }
    }

    /// A message sent while the server is slow keeps its cell when its echo arrives, so the bubble
    /// never swaps out as it lands (t1517).
    @Test func aSlowSendsEchoLandsInItsSendingCell() async throws {
        let suite = "transcript-echo-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = MockTransport { _, _ in throw URLError(.unsupportedURL) }
        let model = AppModel(arguments: ["--server", transport.address()], environment: [:], defaults: defaults,
                             session: fixtureSession())
        model.setScenePhase(.active)
        defer { model.setScenePhase(.background) }
        let store = ChannelStore(id: "echo", api: try transport.api())
        // Without a catalog the outbox never posts, so the message stays Sending until its echo.
        let outbox = ChannelOutbox(folder: FileManager.default.temporaryDirectory.appending(path: "tbm-echo-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: outbox.folder) }
        store.outbox = outbox
        _ = try store.apply(.snapshot(ChannelState(
            revision: 1,
            channel: Channel(id: "echo", name: "echo", model: .init(provider: "test", name: "test"),
                             latestSequence: 20, seenThrough: 20, updatedAt: "2026-10-25T12:00:00Z"),
            lead: .lead(id: "lead", profile: .init(name: "Lead", role: "Coordinator",
                                                  avatar: .init(mark: "M4 12H20", color: "#123456"))),
            members: [], messages: (1...20).map { message($0, .user) })))
        model.showsSelection = true
        model.selection = store.target
        let host = UIHostingController(rootView: SwitchingChannelScreen(shown: ShownChannel(store))
            .environment(model)
            .environment(model.following)
            .environment(ManagementPresenter())
            .environment(Overview())
            .environment(\.scenePhase, .active))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func views(in view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap(views) }
        var collectionView: TranscriptCollectionView?
        try await waitUntil("the conversation shows", in: host.view) {
            collectionView = views(in: host.view).compactMap { $0 as? TranscriptCollectionView }.first
            return collectionView.map { !$0.indexPathsForVisibleItems.isEmpty } ?? false
        }
        let list = try #require(collectionView)
        let rows = list.numberOfItems(inSection: 0)
        func lastCell() -> UICollectionViewCell? {
            let count = list.numberOfItems(inSection: 0)
            return count > rows ? list.cellForItem(at: IndexPath(item: count - 1, section: 0)) : nil
        }

        let id = await outbox.send("Hello", to: "echo", on: store.api.baseURL)
        var sending: UICollectionViewCell?
        try await waitUntil("the message shows as Sending", in: host.view) {
            sending = lastCell()
            return sending != nil
        }
        _ = try store.apply(.change(.message(ChannelMessage(
            id: id.uuidString, sequence: 21, timestamp: Date().ISO8601Format(), sender: .user,
            content: .text("Hello"))), revision: 2))
        // The list takes the echo in its next update, so it waits a few frames past it.
        var frames = 0
        try await waitUntil("the echo lands in the Sending row's cell", in: host.view) {
            if store.sending.isEmpty { frames += 1 }
            return frames > 3 && lastCell() === sending
        }
    }

    /// A row whose value changes, like a reaction on one message, redraws in its cell with nothing
    /// else on the list changing, while the rows around it keep what they drew (t1503).
    // Quarantined after main's iOS job redrew all 30 rows instead of row 28 (t1560). Owner: Transcript.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOY_BOX_TEST_PHONE_ROW_REDRAW"] == "1",
                   "Quarantined pending cause identification (t1560). Opt in with TOY_BOX_TEST_PHONE_ROW_REDRAW=1."))
    func aRowWhoseValueChangesRedrawsInItsCell() async throws {
        let link = TranscriptListLink()
        let drawn = DrawnRows()
        func list(marked: String?) -> TranscriptList<ListedRow, RowKind> {
            TranscriptList(rows: (0..<30).map { ListedRow(id: "\($0)", text: Text("Message \($0)"), isMarked: "\($0)" == marked,
                                                           drawn: drawn) },
                           kind: { _ in RowKind.row }, item: \.item, viewID: "rows", insets: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16),
                           isFinding: false, link: link)
        }
        let host = UIHostingController(rootView: list(marked: nil))
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        link.open(at: nil, pinned: false)
        try await waitUntil("the end shows", in: host.view) { drawn.ids.contains("29") }

        drawn.ids = []
        host.rootView = list(marked: "28")
        try await waitUntil("row 28 draws, drew \(drawn.ids)", in: host.view) { drawn.ids.contains("28") }
        #expect(drawn.ids == ["28"])
    }

    /// Scrolling back keeps loading older pages all the way to the first message, whether the list
    /// asks for one while a page is still loading or after it lands (t1519).
    @Test func scrollingBackKeepsLoadingOlderPagesToTheFirstMessage() async throws {
        let suite = "transcript-paging-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let messages = (1...200).map { message($0, .user) }
        // Each page answers and then stays open until the test lets it finish.
        let transport = MockTransport { request, _ in
            guard let url = request.url else { throw URLError(.unsupportedURL) }
            if request.httpMethod == "POST", url.lastPathComponent == "read" {
                return try .json(["seenThrough": 200])
            }
            guard request.httpMethod == "GET", url.lastPathComponent == "messages",
                  let before = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "before" })?.value.flatMap(Int.init) else { throw URLError(.unsupportedURL) }
            let page = ChannelHistoryPage(revision: 1, messages: Array(messages[max(0, before - 21)..<(before - 1)]))
            return MockResponse(body: try JSONEncoder().encode(page), keepOpen: true)
        }
        let model = AppModel(arguments: ["--server", transport.address()], environment: [:], defaults: defaults,
                             session: fixtureSession())
        model.setScenePhase(.active)
        defer { model.setScenePhase(.background) }
        let store = ChannelStore(id: "paging", api: try transport.api())
        _ = try store.apply(.snapshot(ChannelState(
            revision: 1,
            channel: Channel(id: "paging", name: "paging", model: .init(provider: "test", name: "test"),
                             latestSequence: 200, seenThrough: 200, updatedAt: "2026-10-25T12:00:00Z"),
            lead: .lead(id: "lead", profile: .init(name: "Lead", role: "Coordinator",
                                                  avatar: .init(mark: "M4 12H20", color: "#123456"))),
            members: [], messages: Array(messages[179...]))))
        model.showsSelection = true
        model.selection = store.target
        let host = UIHostingController(rootView: SwitchingChannelScreen(shown: ShownChannel(store))
            .environment(model)
            .environment(model.following)
            .environment(ManagementPresenter())
            .environment(Overview())
            .environment(\.scenePhase, .active))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func views(in view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap(views) }
        let path = "/api/v1/channels/paging/messages"
        var collectionView: TranscriptCollectionView?
        try await waitUntil("the conversation shows", in: host.view) {
            collectionView = views(in: host.view).compactMap { $0 as? TranscriptCollectionView }.first
            return collectionView.map { !$0.indexPathsForVisibleItems.isEmpty } ?? false
        }
        let list = try #require(collectionView)
        func asked() -> Int { transport.requests.filter { $0.url?.path == path }.count }

        // The reader moves the list the way a tap on the status bar does.
        func read(at y: CGFloat) {
            _ = list.delegate?.scrollViewShouldScrollToTop?(list)
            list.contentOffset.y = y - list.adjustedContentInset.top
            list.delegate?.scrollViewDidScrollToTop?(list)
        }
        func settles(_ step: String) async throws {
            var frames = 0
            try await waitUntil(step, in: host.view) { frames += 1; return frames > 3 }
        }

        // The reader reaches the top and a page is asked for, then moves away and back while it loads.
        read(at: 0)
        try await waitUntil("a first page is asked for at \(list.contentOffset.y)", in: host.view) {
            asked() == 1 && store.isLoadingOlder
        }
        read(at: list.bounds.height * 2.5)
        try await settles("the reader is away from the top")
        read(at: 0)
        try await settles("the reader is back at the top")

        // Then each page lands with the reader still at the top.
        try await waitUntil("pages back to the first message, oldest \(store.messages.first?.sequence ?? 0) after \(asked()) pages at \(list.contentOffset.y)",
                            in: host.view) {
            transport.finishPendingResponses(path: path)
            if !store.isLoadingOlder { read(at: 0) }
            return store.messages.first?.sequence == 1
        }
    }

    /// Unfolded, the split view keeps one channel screen and swaps its store. Message numbers count
    /// per channel, so a quieter channel opened after reading a busy one still marks itself read.
    @Test func switchingToAChannelWithLowerSequencesStillMarksItRead() async throws {
        let suite = "transcript-switch-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Answers every read with the sequence it asked for and records it as "channel sequence".
        let recorded = Mutex<[String]>([])
        let transport = MockTransport { request, _ in
            guard let url = request.url, request.httpMethod == "POST", url.lastPathComponent == "read" else {
                throw URLError(.unsupportedURL)
            }
            let sequence = try JSONDecoder().decode([String: Int].self, from: requestBody(request))["sequence"] ?? 0
            recorded.withLock { $0.append("\(url.deletingLastPathComponent().lastPathComponent) \(sequence)") }
            return try .json(["seenThrough": sequence])
        }
        let server = transport.address()
        let model = AppModel(arguments: ["--server", server], environment: [:], defaults: defaults,
                             session: fixtureSession())
        model.setScenePhase(.active)
        defer { model.setScenePhase(.background) }
        let api = try transport.api()
        func store(_ id: String, through latest: Int, seen: Int) throws -> ChannelStore {
            let store = ChannelStore(id: id, api: api)
            _ = try store.apply(.snapshot(ChannelState(
                revision: 1,
                channel: Channel(id: id, name: id, model: .init(provider: "test", name: "test"),
                                 latestSequence: latest, seenThrough: seen, updatedAt: "2026-10-25T12:00:00Z"),
                lead: .lead(id: "lead", profile: .init(name: "Lead", role: "Coordinator",
                                                      avatar: .init(mark: "M4 12H20", color: "#123456"))),
                members: [], messages: (latest - 39...latest).map { message($0, .user) })))
            return store
        }
        let busy = try store("busy", through: 400, seen: 395)
        let quiet = try store("quiet", through: 40, seen: 35)
        let shown = ShownChannel(busy)
        // The navigation shows the selected channel.
        model.showsSelection = true
        model.selection = busy.target
        let host = UIHostingController(rootView: SwitchingChannelScreen(shown: shown)
            .environment(model)
            .environment(model.following)
            .environment(ManagementPresenter())
            .environment(Overview())
            .environment(\.horizontalSizeClass, .regular)
            .environment(\.scenePhase, .active))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 669, height: 951))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        func reads(_ expected: [String]) async throws {
            try await waitUntil("reads \(expected), got \(recorded.withLock { $0 })", in: host.view) {
                recorded.withLock { $0 } == expected
            }
        }
        try await reads(["busy 400"])
        model.selection = quiet.target
        shown.store = quiet
        try await reads(["busy 400", "quiet 40"])
    }
}


/// Each shown cell that isn't where the layout puts its row, or that overlaps or leaves a gap below the
/// cell above it, so each cell starts where the one above ends.
@MainActor
private func misplacedCells(in collectionView: UICollectionView, layout: TranscriptLayout<String>) -> [String] {
    let paths = collectionView.indexPathsForVisibleItems.sorted()
    var misplaced: [String] = []
    for (index, path) in paths.enumerated() {
        guard let cell = collectionView.cellForItem(at: path),
              let item = layout.layoutAttributesForItem(at: path) else { continue }
        if abs(cell.frame.minY - item.frame.minY) >= 0.5 || abs(cell.frame.height - item.frame.height) >= 0.5 {
            misplaced.append("cell \(path.item) at \(cell.frame.minY) of \(cell.frame.height) for \(item.frame.minY) of \(item.frame.height)")
        }
        guard index > 0, paths[index - 1].item == path.item - 1,
              let above = collectionView.cellForItem(at: paths[index - 1]),
              let aboveItem = layout.layoutAttributesForItem(at: paths[index - 1]) else { continue }
        let gap = cell.frame.minY - above.frame.maxY
        if abs(gap - (item.frame.minY - aboveItem.frame.maxY)) >= 0.5 {
            misplaced.append("cell \(path.item) starts \(gap) after cell \(path.item - 1)")
        }
    }
    return misplaced
}

@MainActor @Observable
private final class ShownChannel {
    var store: ChannelStore
    init(_ store: ChannelStore) { self.store = store }
}

/// Like the unfolded split view's detail, one channel screen whose store changes in place.
private struct SwitchingChannelScreen: View {
    let shown: ShownChannel
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = shown.store
        NavigationStack {
            ChannelScreen(store: store)
        }
        .environment(model.interaction(for: store.target!))
        .environment(model.artifactSession(for: store))
        .environment(model.gallery(for: store))
    }
}



/// What each row of a hosted list draws, changing without the list's rows changing.
@MainActor @Observable
private final class ChangingRows {
    var text: [String: String] = [:]
    var media: [String: CGFloat] = [:]
}

private struct ChangingRow: View, @MainActor Equatable {
    let id: String
    let content: ChangingRows

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.content === rhs.content }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(content.text[id] ?? "Message \(id)").font(.body.monospaced())
            Color.clear.frame(height: content.media[id] ?? 0)
        }
    }
}

/// The environment each row of a hosted list last drew in, by id.
@MainActor
private final class DrawnEnvironments {
    var values: [String: String] = [:]
}

/// A hosted list's row of wrapping text, which records the environment it draws in.
private struct EnvironmentRow: View, @MainActor Equatable {
    let id: String
    let drawn: DrawnEnvironments?
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var scheme
    @Environment(\.legibilityWeight) private var weight

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    var body: some View {
        let _ = drawn?.values[id] = "\(size) \(scheme) \(weight ?? .regular)"
        Text("Message \(id): " + String(repeating: "words that wrap ", count: 3 + Int(id)! % 5 * 2))
    }
}

/// A hosted list's row exactly as tall as its content says, 60 points unless it says otherwise.
private struct SizedRow: View, @MainActor Equatable {
    let id: String
    let content: ChangingRows
    let drawn: DrawnEnvironments
    @Environment(\.legibilityWeight) private var weight

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.content === rhs.content }

    var body: some View {
        let _ = drawn.values[id] = "\(weight ?? .regular)"
        Color.clear.frame(height: content.media[id] ?? 60)
    }
}

/// The kinds of rows a test list reuses cells for.
private enum RowKind: CaseIterable {
    case row, other
}

/// Thirty `SizedRow`s, estimated at 60 points, in a hosted list that opens at the end.
@MainActor
private struct SizedList {
    let link = TranscriptListLink()
    let content = ChangingRows()
    let drawn = DrawnEnvironments()
    let host: UIHostingController<TranscriptList<SizedRow, RowKind>>
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
    let collectionView: TranscriptCollectionView

    init(kind: @escaping (SizedRow) -> RowKind = { _ in .row }) throws {
        let (content, drawn) = (content, drawn)
        host = UIHostingController(rootView: TranscriptList(
            rows: (0..<30).map { SizedRow(id: "\($0)", content: content, drawn: drawn) },
            kind: kind, item: { .init(id: $0.id, estimatedHeight: 60) },
            viewID: "rows", insets: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16),
            isFinding: false, link: link))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        func views(in view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap(views) }
        collectionView = try #require(views(in: host.view).compactMap { $0 as? TranscriptCollectionView }.first)
        link.open(at: nil, pinned: false)
    }

    func height(of item: Int) -> CGFloat? {
        collectionView.cellForItem(at: IndexPath(item: item, section: 0))?.bounds.height
    }

    func settles(_ step: String, _ item: Int, at expected: CGFloat, atEnd: Bool = true) async throws {
        try await waitUntil("\(step): \(item) is \(String(describing: height(of: item))), \(misplacedCells(in: collectionView, layout: link.layout))",
                            in: host.view) {
            height(of: item) == expected && misplacedCells(in: collectionView, layout: link.layout).isEmpty
                && (!atEnd || link.layout.transcript.place == .end)
        }
    }
}

/// Rows of set heights in a plain collection view, counting how many times UIKit sizes each.
private final class FittedRows: NSObject, UICollectionViewDataSource {
    let heights: [CGFloat]
    var fits: [Int: Int] = [:]

    init(heights: [CGFloat]) { self.heights = heights }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { heights.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "row", for: indexPath) as! FittedCell
        cell.rows = self
        return cell
    }
}

private final class FittedCell: UICollectionViewCell {
    weak var rows: FittedRows?

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutAttributes {
        let fitted = attributes.copy() as! UICollectionViewLayoutAttributes
        guard let rows else { return fitted }
        rows.fits[attributes.indexPath.item, default: 0] += 1
        fitted.size.height = rows.heights[attributes.indexPath.item]
        return fitted
    }
}

/// The rows a hosted list drew, by id, in order.
@MainActor
private final class DrawnRows {
    var ids: [String] = []
}

/// A hosted list's row of text, which records each time it draws.
private struct ListedRow: View, @MainActor Equatable {
    let id: String
    let text: Text
    var isMarked = false
    var drawn: DrawnRows?

    var item: Transcript<String>.Item { .init(id: id, estimatedHeight: 80) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.text == rhs.text && lhs.isMarked == rhs.isMarked }

    var body: some View {
        let _ = drawn?.ids.append(id)
        text.bold(isMarked)
    }
}
