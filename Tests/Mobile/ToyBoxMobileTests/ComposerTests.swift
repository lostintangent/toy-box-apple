import AVFoundation
@testable import ToyBoxClient
import ToyBoxKit
import CoreFoundation
import SwiftUI
import Synchronization
import Testing
import ToyBoxUI
import UIKit
import UniformTypeIdentifiers
@testable import ToyBoxMobile
import ToyBoxTesting

@MainActor @Suite(.timeLimit(.minutes(1)))
struct ComposerTests {
    @Test func aPendingComposerFocusSurvivesPresentationAndOnlyItsCurrentTokenCanBeConsumed() throws {
        let interaction = ChannelInteraction()
        #expect(interaction.pendingComposerFocusRequest == nil)
        interaction.focusComposer()
        let first = try #require(interaction.pendingComposerFocusRequest)
        interaction.focusComposer()
        let replacement = try #require(interaction.pendingComposerFocusRequest)
        #expect(replacement != first)
        interaction.consumeComposerFocusRequest(first)
        #expect(interaction.pendingComposerFocusRequest == replacement)
        interaction.consumeComposerFocusRequest(replacement)
        #expect(interaction.pendingComposerFocusRequest == nil)
    }

    @Test func aNativeFocusRequestWaitsUntilItsEditorIsAttached() throws {
        let (session, target) = try dictatingSession(MobileTestRecognizer())
        let view = target.input
        session.editor.focus()
        #expect(view.window == nil)
        #expect(!view.isFirstResponder)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            view.resignFirstResponder()
            window.isHidden = true
        }
        root.view.addSubview(view)
        #expect(view.isFirstResponder)
        withExtendedLifetime(target) {}
    }

    @Test(arguments: [false, true])
    func aColdComposerConsumesOnlyAnExplicitFocusRequest(requested: Bool) throws {
        let suite = "composer-cold-focus-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(arguments: [], environment: [:], defaults: defaults)
        let interaction = ChannelInteraction(isInspectorPresented: false)
        if requested { interaction.focusComposer() }
        let (session, target) = try dictatingSession(MobileTestRecognizer())
        defer { session.dictation.deactivate() }
        let host = UIHostingController(rootView: ComposerSurface(session: session)
            .environment(app)
            .environment(interaction)
            .environment(ManagementPresenter())
            .environment(Overview())
            .environment(\.horizontalSizeClass, .compact))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            session.editor.textView?.resignFirstResponder()
            window.isHidden = true
        }
        host.view.layoutIfNeeded()
        let input = try #require(session.editor.textView)
        #expect(interaction.pendingComposerFocusRequest == nil)
        #expect(input.isFirstResponder == requested)
        withExtendedLifetime(target) {}
    }

    @Test func softwareReturnInsertsANewlineWhileHardwareReturnSendsUnlessCompletionConsumesIt() {
        let view = ComposerTextView()
        var sends = 0
        var accepted = 0
        view.onSend = { sends += 1 }
        view.onCompletionKey = { [weak view] key in
            if view?.completionIsVisible == true, case .accept = key { accepted += 1; return true }
            return false
        }
        view.insertText("A draft")
        view.insertText("\n")
        #expect(view.text == "A draft\n")
        #expect(sends == 0)
        view.completionIsVisible = true
        view.insertText("\n")
        #expect(view.text == "A draft\n")
        #expect(accepted == 1)
        view.completionIsVisible = false
        view.hardwareReturn()
        #expect(sends == 1)
        view.completionIsVisible = true
        view.hardwareReturn()
        #expect(accepted == 2)
        #expect(sends == 1)
        view.sendMessage()
        #expect(sends == 2)
        view.completionIsVisible = false
        view.onCompletionKey = { _ in accepted += 1; return true }
        view.hardwareReturn()
        #expect(accepted == 3)
        #expect(sends == 2)
        let returns = view.keyCommands?.filter {
            $0.action == #selector(ComposerTextView.hardwareReturn)
                || $0.action == #selector(ComposerTextView.sendMessage)
        } ?? []
        #expect(returns.contains { $0.modifierFlags.isEmpty })
        #expect(returns.contains { $0.modifierFlags == .command })
        #expect(!returns.contains { $0.modifierFlags == .shift || $0.modifierFlags == .alternate })
    }

    @Test func markedTextCannotDispatchOrAcceptAMention() {
        let view = ComposerTextView()
        var sends = 0
        var completions = 0
        view.onSend = { sends += 1 }
        view.onCompletionKey = { _ in completions += 1; return true }
        view.completionIsVisible = true
        view.setMarkedText("\u{306B}", selectedRange: NSRange(location: 1, length: 0))
        #expect(view.markedTextRange != nil)
        view.hardwareReturn()
        view.sendMessage()
        #expect(sends == 0)
        #expect(completions == 0)
        #expect(!view.canPerformAction(#selector(ComposerTextView.hardwareReturn), withSender: nil))
        #expect(!view.canPerformAction(#selector(ComposerTextView.sendMessage), withSender: nil))
        view.unmarkText()
        view.hardwareReturn()
        #expect(completions == 1)
        #expect(sends == 0)
    }

    @Test func mentionInsertionUsesNativeEditingAndKeepsTheCaretAfterTheInsertedSpace() {
        let editor = ComposerEditor()
        let view = ComposerTextView()
        editor.textView = view
        view.text = "Hello @ad"
        #expect(editor.replace(NSRange(location: 6, length: 3), with: "@ada "))
        #expect(view.text == "Hello @ada ")
        #expect(view.selectedRange == NSRange(location: 11, length: 0))
        #expect(!editor.replace(NSRange(location: 20, length: 1), with: "Out of range"))
        #expect(view.text == "Hello @ada ")
        view.setMarkedText("\u{306B}", selectedRange: NSRange(location: 1, length: 0))
        #expect(!editor.replace(NSRange(location: 0, length: 1), with: "Blocked"))
    }

    @Test func nativeUndoAndRedoKeepTheBoundTextInSync() throws {
        var text = ""
        let editor = ComposerEditor()
        let input = NativeComposerInput(
            text: Binding(get: { text }, set: { text = $0 }), editor: editor,
            onSend: {}, onCompletionKey: { _ in false }, onPasteImages: { _ in }
        )
        let coordinator = NativeComposerInput.Coordinator(parent: input)
        let view = ComposerTextView()
        view.delegate = coordinator
        view.insertText("An ordinary native edit")
        #expect(text == view.text)
        #expect(!text.isEmpty)
        let undo = try #require(view.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        #expect(view.text.isEmpty)
        #expect(text == view.text)
        undo.redo()
        #expect(view.text == "An ordinary native edit")
        #expect(text == view.text)
    }

    @Test func imagePasteUsesTheSharedImportCallbackWithoutReplacingText() throws {
        let pasteboard = UIPasteboard.general
        let original = pasteboard.items
        defer { pasteboard.items = original }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        pasteboard.setData(try #require(image.pngData()), forPasteboardType: UTType.png.identifier)
        let view = ComposerTextView()
        view.text = "Keep this draft"
        var imported = 0
        view.onPasteImages = { imported += $0.count }
        #expect(view.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        view.paste(nil)
        #expect(imported == 1)
        #expect(view.text == "Keep this draft")
    }

    @Test func readerFocusReturnsOnlyOnceToItsPreviouslyOwnedUncoveredConversation() {
        var focus = ComposerReaderFocus()
        focus.cover(ownsFocus: true)
        focus.cover(ownsFocus: false)
        #expect(focus.isCovered)
        var restored = focus.uncover(canRestoreFocus: true)
        #expect(restored)
        #expect(!focus.isCovered)
        restored = focus.uncover(canRestoreFocus: true)
        #expect(!restored)

        focus.cover(ownsFocus: false)
        restored = focus.uncover(canRestoreFocus: true)
        #expect(!restored)
        focus.cover(ownsFocus: true)
        restored = focus.uncover(canRestoreFocus: false)
        #expect(!restored)
        restored = focus.uncover(canRestoreFocus: true)
        #expect(!restored)
    }

    @Test func dismantlingTheCoveredEditorCancelsItsFocusReturn() {
        var focus = ComposerReaderFocus()
        focus.cover(ownsFocus: true)
        focus.cancelRestoration()
        #expect(focus.isCovered)
        let restored = focus.uncover(canRestoreFocus: true)
        #expect(!restored)
    }

    @Test func readerCoverageRetainsTheNativeEditorTextSelectionAndUndo() throws {
        var text = ""
        let editor = ComposerEditor()
        let input = NativeComposerInput(
            text: Binding(get: { text }, set: { text = $0 }), editor: editor,
            onSend: {}, onCompletionKey: { _ in false }, onPasteImages: { _ in }
        )
        let coordinator = NativeComposerInput.Coordinator(parent: input)
        let view = ComposerTextView()
        editor.textView = view
        view.delegate = coordinator
        view.insertText("Keep this draft")
        view.selectedRange = NSRange(location: 2, length: 3)
        coordinator.textViewDidChangeSelection(view)
        let undo = try #require(view.undoManager)
        #expect(undo.canUndo)

        editor.setReaderCovered(true, canRestoreFocus: false)
        #expect(editor.isReaderCovered)
        #expect(!view.isEditable)
        #expect(editor.textView === view)
        #expect(text == "Keep this draft")
        #expect(view.text == text)
        #expect(editor.selection == NSRange(location: 2, length: 3))
        #expect(view.selectedRange == editor.selection)
        #expect(!view.canPerformAction(#selector(ComposerTextView.hardwareReturn), withSender: nil))

        editor.setReaderCovered(false, canRestoreFocus: true)
        #expect(!editor.isReaderCovered)
        #expect(view.isEditable)
        #expect(editor.textView === view)
        #expect(editor.selection == NSRange(location: 2, length: 3))
        #expect(undo.canUndo)
        undo.undo()
        #expect(text.isEmpty)
        #expect(view.text == text)
    }

    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func placeholderUsesReadableSecondaryInkEvenUnderAnInheritedPrimaryStyle(
        scheme: ColorScheme, listening: Bool
    ) throws {
        let image = try render(ComposerPlaceholder(isListening: listening)
            .foregroundStyle(Color.primary)
            .environment(\.colorScheme, scheme)
            .dynamicTypeSize(.large))
        let pixels = try rgba(image)
        let strongest = try #require(stride(from: 0, to: pixels.count, by: 4).max {
            pixels[$0 + 3] < pixels[$1 + 3]
        })
        #expect(pixels[strongest + 3] >= 250)
        let expected = scheme == .dark ? [174, 174, 178] : [99, 99, 102]
        for component in 0..<3 {
            #expect(abs(Int(pixels[strongest + component]) - expected[component]) <= 3)
        }
    }

    @Test(arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility5])
    func audienceCapsuleIsSeparateFromIts44PointRowAndGrowsWithText(
        scheme: ColorScheme, size: DynamicTypeSize
    ) throws {
        let lead = ChannelAgent.lead(id: "test", profile: .init(
            name: "Lead", role: "Coordinator", avatar: .init(mark: "M4 12H20", color: "#123456")
        ))
        let image = try render(AudiencePill(text: "", agents: [lead], acknowledgesRequest: false)
            .environment(\.colorScheme, scheme)
            .dynamicTypeSize(size), width: 260)
        #expect(image.height >= 44)
        let pixels = try rgba(image)
        let center = image.width / 2
        let filledRows = (0..<image.height).filter { pixels[($0 * image.width + center) * 4 + 3] > 0 }
        let nontransparentPixels = stride(from: 3, to: pixels.count, by: 4).filter { pixels[$0] > 0 }.count
        let first = try #require(filledRows.first,
            "Audience render: \(scheme), \(size), \(image.width)x\(image.height), center \(center), nontransparent pixels \(nontransparentPixels)")
        let last = try #require(filledRows.last)
        #expect(last - first + 1 >= 24, "Audience has a visible badge, not only bare text")
        if size == .large {
            #expect(image.height == 44)
            #expect(last - first + 1 == 24)
            #expect(first >= 9 && image.height - 1 - last >= 9)
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func hintFitsAtItsNativeFontWithoutEllipsis(size: DynamicTypeSize) throws {
        let actual = try render(ComposerPlaceholder(isListening: false)
            .frame(width: 340, alignment: .leading).dynamicTypeSize(size), width: 340)
        let expected = try render(Text(size == .accessibility5 ? "Message" : "Message your team")
            .font(.body).foregroundStyle(ChannelInk.secondary)
            .frame(width: 340, alignment: .leading).dynamicTypeSize(size), width: 340)
        #expect(actual.width == expected.width)
        #expect(actual.height == expected.height)
        #expect(try rgba(actual) == rgba(expected))
    }

    @Test func iconOnlyContextStaysOneRowHighAtLargestText() throws {
        let lead = ChannelAgent.lead(id: "test", profile: .init(
            name: "Lead", role: "Coordinator", avatar: .init(mark: "M4 12H20", color: "#123456")
        ))
        let context = try render(
            HStack(spacing: 4) {
                AudiencePill(text: "", agents: [lead], acknowledgesRequest: true, showsLabel: false)
                ComposerRequestLabel(showsLabel: false)
            }.dynamicTypeSize(.accessibility5),
            width: 220
        )
        #expect(context.height == 44)
    }

    @Test func upperContextCompressesBeforeTheNativeEditorAndActionRow() throws {
        let editor = ComposerEditor()
        var text = "A draft"
        func content(height: CGFloat) -> some View {
            VStack(spacing: 0) {
                ComposerUpperRegion {
                    ComposerRequestLabel().font(.footnote)
                    Text("Images are still loading. You can keep editing your message.")
                        .font(.body)
                }
                NativeComposerInput(
                    text: Binding(get: { text }, set: { text = $0 }), editor: editor,
                    onSend: {}, onCompletionKey: { _ in false }, onPasteImages: { _ in }
                ).layoutPriority(1)
                HStack {
                    ComposerAttachmentLabel()
                    Spacer()
                    Image(systemName: "arrow.up").frame(width: 44, height: 44)
                }.fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 340, height: height)
            .dynamicTypeSize(.accessibility5)
        }
        let host = UIHostingController(rootView: content(height: 210))
        host.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        host.view.frame = CGRect(x: 0, y: 0, width: 340, height: 210)
        host.view.layoutIfNeeded()
        let window = UIWindow(frame: host.view.frame)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()
        let input = try #require(editor.textView)
        editor.selection = NSRange(location: 3, length: 0)
        input.selectedRange = NSRange(location: 3, length: 0)
        let scroll = try #require(descendants(of: host.view).compactMap { $0 as? UIScrollView }
            .first { !($0 is UITextView) })
        let field = try #require(input.superview as? ComposerField)
        let oneLine = NativeComposerInput.textInsets.top + (try #require(input.lines).first)
        let inputFrame = field.convert(field.bounds, to: host.view)
        #expect(inputFrame.height >= oneLine - 0.5)
        #expect(inputFrame.maxY <= host.view.bounds.height - 44)
        #expect(scroll.bounds.height > 0 && scroll.bounds.height < scroll.contentSize.height)
        host.rootView = content(height: 600)
        window.frame.size.height = 600
        window.setNeedsLayout()
        window.layoutIfNeeded()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #expect(editor.textView === input)
        #expect(input.text == "A draft")
        #expect(input.selectedRange == NSRange(location: 3, length: 0))
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    @Test(arguments: [UserInterfaceSizeClass.compact, .regular], [CGFloat(390), 466, 951, 1194])
    func composerUsesTheWholeProposedLaneWithoutChangingItsEdgeInsets(
        sizeClass: UserInterfaceSizeClass, width: CGFloat
    ) throws {
        let suite = "composer-lane-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(arguments: ["--server", "https://composer-lane.invalid"],
                           environment: [:], defaults: defaults)
        let (session, target) = try dictatingSession(MobileTestRecognizer())
        defer { session.dictation.deactivate() }
        let host = UIHostingController(rootView: ComposerSurface(session: session)
            .environment(app)
            .environment(ChannelInteraction(isInspectorPresented: false))
            .environment(ManagementPresenter())
            .environment(Overview())
            .environment(\.horizontalSizeClass, sizeClass)
            .dynamicTypeSize(.large))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 400))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        let input = try #require(session.editor.textView)
        let frame = input.convert(input.bounds, to: host.view)
        let inset: CGFloat = sizeClass == .compact ? 12 : 16
        #expect(abs(frame.minX - inset) <= 0.5)
        #expect(abs(frame.width - (width - 2 * inset)) <= 0.5)
        #expect(abs(host.view.bounds.maxX - frame.maxX - inset) <= 0.5)
        withExtendedLifetime(target) {}
    }

    @Test func aReconnectingChannelAddsNoEmptyNoticeAboveTheText() async throws {
        let suite = "composer-reconnecting-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(arguments: ["--server", "https://composer-reconnecting.invalid"],
                           environment: [:], defaults: defaults)
        // No transport answers this server, so every request fails.
        let store = ChannelStore(
            id: "test", api: try ChannelAPI(serverURL: "https://composer-reconnecting.invalid",
                                            session: MockTransport.session()),
            reconnectPolicy: .init(initialDelay: 60, maximumDelay: 60, grace: 3), sleep: { _ in })
        defer { store.disconnect() }
        let (session, target) = try dictatingSession(MobileTestRecognizer(), store: store)
        defer { session.dictation.deactivate() }
        let host = UIHostingController(rootView: ComposerSurface(session: session)
            .frame(maxHeight: .infinity, alignment: .top)
            .environment(app)
            .environment(ChannelInteraction(isInspectorPresented: false))
            .environment(ManagementPresenter())
            .environment(Overview())
            .environment(\.horizontalSizeClass, .compact)
            .dynamicTypeSize(.large))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 400))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        func textTop() throws -> CGFloat {
            let input = try #require(session.editor.textView)
            return input.convert(input.bounds, to: host.view).minY
        }
        let connecting = try textTop()

        store.connect()
        try await waitUntil("the unreachable channel reports its failure") { store.phase.isUnavailable }
        await Task.yield()
        host.view.layoutIfNeeded()
        #expect(abs(try textTop() - connecting) <= 0.5, "An unavailable channel draws no notice above the text")
        withExtendedLifetime(target) {}
    }

    @Test func keyboardOcclusionDoesNotMistakeTheHomeIndicatorSafeAreaForAVisibleKeyboard() {
        let bounds = CGRect(x: 0, y: 0, width: 466, height: 900)
        #expect(!SoftwareKeyboard.isVisible(
            frame: CGRect(x: 0, y: 866, width: 466, height: 34), in: bounds, safeAreaBottom: 34))
        #expect(!SoftwareKeyboard.isVisible(
            frame: CGRect(x: 0, y: 900, width: 466, height: 300), in: bounds, safeAreaBottom: 34))
        #expect(SoftwareKeyboard.isVisible(
            frame: CGRect(x: 0, y: 600, width: 466, height: 300), in: bounds, safeAreaBottom: 34))
        #expect(!SoftwareKeyboard.isVisible(
            frame: CGRect(x: 500, y: 600, width: 466, height: 300), in: bounds, safeAreaBottom: 34))
    }

    /// Find replaces the composer while the keyboard stays up, and the keyboard can then go down
    /// while Find is open. Both bars read the screen's one value, so neither change is missed.
    @Test func composerAndFindReadTheScreensOneKeyboardValueAcrossTheFindSwap() async throws {
        let suite = "composer-keyboard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(arguments: ["--server", "https://composer-keyboard.invalid"],
                           environment: [:], defaults: defaults)
        let (session, target) = try dictatingSession(MobileTestRecognizer())
        defer { session.dictation.deactivate() }
        let find = TranscriptFind()
        find.present()
        let screen = KeyboardScreen()
        let host = UIHostingController(rootView: KeyboardValueHarness(
            screen: screen, composer: ComposerSurface(session: session),
            find: TranscriptFindAccessory(find: find, channelName: "Test", focusRequest: UUID(),
                                          navigate: { _ in }, close: {}))
            .environment(app)
            .environment(ChannelInteraction(isInspectorPresented: false))
            .environment(ManagementPresenter())
            .environment(Overview())
            .environment(\.horizontalSizeClass, .compact)
            .dynamicTypeSize(.large))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 900))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        func composerBottom() -> CGFloat? {
            guard let input = session.editor.textView, input.window === window else { return nil }
            return input.convert(input.bounds, to: window).maxY
        }
        func findBottom() -> CGFloat? {
            MobileAutomationTree(windows: [window]).elements.first { $0.label == "Close Find" }?.frame.maxY
        }

        try await waitUntil("the composer mounts", in: host.view) { composerBottom() != nil }
        let composerResting = try #require(composerBottom())

        screen.keyboardIsVisible = true
        try await waitUntil("the composer rises above the keyboard", in: host.view) {
            composerBottom() == composerResting - 8
        }

        // Find arrives over a keyboard that doesn't move.
        screen.showsFind = true
        try await waitUntil("Find replaces the composer", in: host.view) { findBottom() != nil }
        let findAboveKeyboard = try #require(findBottom())

        // The keyboard goes down while the composer is gone.
        screen.keyboardIsVisible = false
        try await waitUntil("Find follows the keyboard down", in: host.view) {
            findBottom() == findAboveKeyboard + 8
        }

        screen.showsFind = false
        try await waitUntil("the composer returns to rest", in: host.view) { composerBottom() == composerResting }
        withExtendedLifetime(target) {}
    }

    @Test func editorFitsOneThroughThreeWholeLinesWithoutChangingItsTextOrCaret() throws {
        let largest = UIFont.preferredFont(forTextStyle: .body, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge))
        // The body style adds leading between lines, a plain system font adds none, and the largest
        // body size's negative leading sets lines closer than its first.
        for font in [UIFont.preferredFont(forTextStyle: .body), .systemFont(ofSize: 40), largest] {
            let field = ComposerField(insets: NativeComposerInput.textInsets)
            let view = field.textView
            view.font = font
            view.text = "One\nTwo\nThree\nFour"
            view.selectedRange = NSRange(location: 2, length: 0)
            let margin = NativeComposerInput.textInsets.top
            let first = max(font.lineHeight, font.lineHeight + font.leading)
            let pitch = font.lineHeight + font.leading
            func height(_ proposal: CGFloat?) throws -> CGFloat {
                try #require(field.composerSizeThatFits(.init(width: 320, height: proposal))).height
            }
            let three = try height(nil), two = try height(margin + first + 1.6 * pitch)
            let one = try height(margin + first), squeezed = try height(0)
            #expect(abs(three - (margin + first + 2 * pitch)) < 0.01, "\(font)")
            #expect(abs(two - (margin + first + pitch)) < 0.01, "\(font)")
            #expect(abs(one - (margin + first)) < 0.01 && squeezed == one, "\(font)")
            #expect(view.text == "One\nTwo\nThree\nFour")
            #expect(view.selectedRange == NSRange(location: 2, length: 0))
            view.text = "One\nTwo\nThree"
            #expect(abs(try height(nil) - three) < 0.5, "\(font)")
            field.frame.size = CGSize(width: 320, height: try height(nil))
            field.layoutIfNeeded()
            #expect(!view.isScrollEnabled, "\(font)")
            view.text = "One"
            #expect(abs(try height(nil) - one) < 0.5, "\(font)")
        }
    }

    @Test func editorScrollsOnlyWhenItsWordsOverflowTheHeightItWasLaidOutAt() {
        let field = ComposerField(insets: NativeComposerInput.textInsets)
        let view = field.textView
        view.text = Array(repeating: "Words that wrap", count: 12).joined(separator: " ")
        let height = NativeComposerInput.textInsets.top + (view.lines?.height(3) ?? 0)
        field.frame = CGRect(x: 0, y: 0, width: 200, height: height)
        field.layoutIfNeeded()
        #expect(view.isScrollEnabled)
        // An HStack probes at an unbounded width, where the same words fit on one line.
        _ = field.composerSizeThatFits(.init(width: 10_000, height: nil))
        field.layoutIfNeeded()
        #expect(view.isScrollEnabled)
        view.text = "Words"
        view.setNeedsLayout()
        field.layoutIfNeeded()
        #expect(!view.isScrollEnabled)
    }

    @Test func aScrolledComposerShowsWholeLinesBelowAMarginThatStaysPut() async throws {
        let six = "One\nTwo\nThree\nFour\nFive\nSix"
        func resting(at caret: Int) -> some View {
            ComposerRestingText(text: six, selection: NSRange(location: caret, length: 0))
                .frame(width: 300)
                .fixedSize(horizontal: false, vertical: true)
        }
        let host = UIHostingController(rootView: resting(at: six.utf16.count))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func layOut() {
            window.layoutIfNeeded()
            host.view.layoutIfNeeded()
        }
        layOut()
        let field = try #require(descendants(of: host.view).lazy.compactMap { $0 as? ComposerField }.first)
        let copy = field.textView
        let lines = try #require(copy.lines)
        let pitch = lines.pitch
        func shown() -> Comment {
            "offset \(copy.contentOffset.y), height \(copy.bounds.height), pitch \(pitch), lines at \(copy.frame.minY)"
        }
        // At the default size the first line is as tall as the rest.
        func showsWholeLines() -> Bool {
            let scrolled = copy.contentOffset.y / pitch
            return abs(copy.bounds.height - lines.height(3)) < 0.5 && abs(scrolled - scrolled.rounded()) < 0.02
        }
        #expect(copy.isScrollEnabled && copy.clipsToBounds)
        #expect(copy.frame.minY == NativeComposerInput.textInsets.top, shown())
        #expect(copy.contentOffset.y > 0 && showsWholeLines(), shown())

        // Line two, above the three in view.
        host.rootView = resting(at: 4)
        layOut()
        #expect(abs(copy.contentOffset.y - pitch) < 0.02 && showsWholeLines(), shown())

        // Larger text sets the first line taller than the rest, so the field stops on whole pitches either
        // way, as its end does, with the caret's line already in view or not.
        let size = try #require(copy.font).pointSize
        host.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        try await waitUntil("the copy rescaled its words", in: host.view) { (copy.font?.pointSize ?? 0) > size }
        layOut()
        let larger = try #require(copy.lines)
        func onPitch() -> Bool {
            let pitches = copy.contentOffset.y / larger.pitch
            return abs(pitches - pitches.rounded()) * larger.pitch < 0.5
        }
        #expect(abs(copy.bounds.height - larger.height(3)) < 0.5 && onPitch(), shown())
        for caret in [six.utf16.count, 4, ("One\nTwo\nThree\nFour\n" as NSString).length] {
            host.rootView = resting(at: caret)
            layOut()
            #expect(copy.contentOffset.y > 0 && onPitch(), "caret \(caret), \(shown())")
        }

        // A tap in the margin reaches the text, as one in its own inset would.
        #expect(field.hitTest(CGPoint(x: 40, y: 2), with: nil) == nil)
        field.isUserInteractionEnabled = true
        #expect(field.hitTest(CGPoint(x: 40, y: 2), with: nil)?.isDescendant(of: copy) == true)
    }

    @Test func aRestingCopyScrollsTheLeastThatShowsItsCaretAsItsCaretWordsAndTextSizeChange() async throws {
        let five = "One\nTwo\nThree\nFour\nFive"
        func resting(_ text: String = five, at caret: Int) -> some View {
            ComposerRestingText(text: text, selection: NSRange(location: caret, length: 0))
                .frame(width: 300)
                .fixedSize(horizontal: false, vertical: true)
        }
        let host = UIHostingController(rootView: resting(at: five.utf16.count))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func layOut() {
            window.layoutIfNeeded()
            host.view.layoutIfNeeded()
        }
        layOut()
        let copy = try #require(descendants(of: host.view).lazy.compactMap { $0 as? ComposerTextView }.first)
        func end() -> CGFloat { copy.contentSize.height - copy.bounds.height }
        func shown() -> Comment {
            let caret = copy.selectedTextRange.map { copy.caretRect(for: $0.start) } ?? .null
            return "offset \(copy.contentOffset.y) of \(end()), caret \(caret)"
        }
        #expect(copy.isScrollEnabled)
        #expect(end() > 0 && abs(copy.contentOffset.y - end()) <= 0.5, shown())

        // The words stay the same as the lifted editor moves its caret, first to a line already in view.
        let atEnd = copy.contentOffset.y
        host.rootView = resting(at: ("One\nTwo\nThree\n" as NSString).length)
        layOut()
        #expect(copy.contentOffset.y == atEnd, shown())
        host.rootView = resting(at: 0)
        layOut()
        #expect(abs(copy.contentOffset.y) <= 0.5, shown())

        // Typing a line at the end of the lifted editor's words.
        let six = five + "\nSix"
        host.rootView = resting(six, at: six.utf16.count)
        layOut()
        #expect(copy.text == six && abs(copy.contentOffset.y - end()) <= 0.5, shown())

        let font = try #require(copy.font).pointSize
        let before = copy.contentOffset.y
        host.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        try await waitUntil("the copy rescaled its words", in: host.view) {
            (copy.font?.pointSize ?? 0) > font
        }
        layOut()
        #expect(end() > before + 0.5 && abs(copy.contentOffset.y - end()) <= 0.5, shown())

        host.rootView = resting("One", at: 3)
        layOut()
        #expect(!copy.isScrollEnabled)
        #expect(abs(copy.contentOffset.y) <= 0.5, shown())
    }

    /// A card's reply is the channel's own draft, which the channel can change while the card is shut.
    @Test func aCardOpenedAgainRestsAtTheEndOfWhatItsChannelWroteMeanwhile() async throws {
        let card = try InboxReplyHarness.Hosted()
        defer { card.window.isHidden = true }

        card.cards.open(card.inbox.target)
        try await waitUntil("the card opens at rest", in: card.host.view) { card.resting != nil }
        #expect(card.resting?.selectedRange == NSRange(location: 0, length: 0))
        card.cards.fold()
        try await waitUntil("the card folds", in: card.host.view) { card.resting == nil }

        // Five lines typed in the channel, then its card opened again.
        card.draft.text = "One\nTwo\nThree\nFour\nFive"
        card.cards.open(card.inbox.target)
        try await waitUntil("the card opens again", in: card.host.view) { card.resting != nil }
        card.host.view.layoutIfNeeded()
        let copy = try #require(card.resting)
        #expect(copy.selectedRange == NSRange(location: card.draft.text.utf16.count, length: 0))
        #expect(copy.contentOffset.y > 0, "The card rests on the caret's line, the last, not the first")
    }

    /// At rest the card is a list row, where a button with the default style answers a tap anywhere in
    /// the row, like one on the card's padding or its time.
    @Test func aTapOnTheRestingCardsRowOutsideItsButtonsLiftsNothing() async throws {
        let card = try InboxReplyHarness.Hosted()
        defer { card.window.isHidden = true }
        card.cards.open(card.inbox.target)
        try await waitUntil("the card opens at rest", in: card.host.view) { card.resting != nil }

        let list = try #require(descendants(of: card.host.view).lazy.compactMap { $0 as? UICollectionView }.first)
        let delegate = try #require(list.delegate)
        let row = IndexPath(item: 0, section: 0)
        // What UIKit asks of a list cell as a finger lands on it and lifts.
        let highlights = delegate.collectionView?(list, shouldHighlightItemAt: row) ?? true
        if highlights, delegate.collectionView?(list, shouldSelectItemAt: row) ?? true {
            delegate.collectionView?(list, didSelectItemAt: row)
        }
        delegate.collectionView?(list, performPrimaryActionForItemAt: row)
        card.host.view.layoutIfNeeded()
        #expect(!card.cards.isLifted, "Attach lifts the card for Photos only from its own tap (highlights: \(highlights))")
    }

    /// Larger text over the keyboard can leave a lifted card less room than its reply and two lines of
    /// messages need. The card at rest lays out by the same rule, so it stands in for the lifted one.
    @Test func aCardShortOfRoomDropsReplyLinesThenItsMessagesBeforeItsPhotosAndNoticeScroll() async throws {
        let suite = "inbox-card-room-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(arguments: ["--server", "https://inbox-card.invalid"], environment: [:], defaults: defaults)
        let question = ChannelMessage(
            id: "m1", sequence: 1, timestamp: "2026-10-26T12:00:00Z", sender: .agent("workshop"),
            content: .text(String(repeating: "Should the shared library sit by the entrance or the team desks? ", count: 4)))
        let card = try InboxReplyHarness.Hosted(inbox: [question])
        defer { card.window.isHidden = true }
        card.host.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        card.draft.text = "One\nTwo\nThree\nFour\nFive"
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        card.draft.append(.init(name: "Photo 1.png", mimeType: "image/png", data: photo))
        let measured = InboxReplyHarness.Measured()
        card.show(.init(model: model, maxHeight: 2000, measured: measured))
        card.cards.open(card.inbox.target)
        try await waitUntil("the card opens at rest", in: card.host.view) { card.resting != nil && measured.frame.height > 0 }

        let copy = try #require(card.resting)
        let lines = try #require(copy.lines)
        let scrolls = descendants(of: card.host.view).compactMap { $0 as? UIScrollView }
            .filter { !($0 is UITextView) && !($0 is UICollectionView) }
            .sorted { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
        try #require(scrolls.count == 2)
        let (messages, photos) = (scrolls[0], scrolls[1])
        func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: nil) }
        func shown() -> Comment {
            "card \(measured.frame), messages \(frame(messages)), reply \(frame(copy)), photos \(frame(photos))"
        }
        let photoHeight = photos.bounds.height
        func showsPhotos() -> Bool {
            abs(photos.bounds.height - photoHeight) < 0.5 && frame(photos).minY >= frame(messages).maxY - 0.5
        }
        #expect(showsPhotos(), shown())
        #expect(abs(copy.bounds.height - lines.height(3)) < 0.5, shown())
        let fade = UIFont.preferredFont(forTextStyle: .body).lineHeight
        let messageLines = 2 * fade
        try #require(messages.bounds.height > messageLines + lines.pitch, shown())
        // The card with its messages at two lines and its reply at three.
        let least = measured.frame.height - messages.bounds.height + messageLines
        func fits(_ room: CGFloat, lines count: CGFloat) -> Bool {
            measured.frame.height <= room + 0.5 && frame(copy).maxY <= measured.frame.maxY + 0.5
                && abs(copy.bounds.height - lines.height(count)) < 0.5
        }

        // Half a line short, the reply drops one, and the messages keep what it leaves.
        var room = least - lines.pitch / 2
        var height = measured.frame.height
        card.show(.init(model: model, maxHeight: room, measured: measured))
        try await waitUntil("the card fits its room", in: card.host.view) { measured.frame.height != height }
        #expect(fits(room, lines: 2) && showsPhotos() && messages.bounds.height >= messageLines - 0.5, shown())

        // Out of lines to drop, the messages go under two, and the photos stay whole.
        room = least - lines.pitch * 2 - fade
        height = measured.frame.height
        card.show(.init(model: model, maxHeight: room, measured: measured))
        try await waitUntil("the card fits less room", in: card.host.view) { measured.frame.height != height }
        #expect(fits(room, lines: 1) && showsPhotos() && messages.bounds.height < messageLines, shown())

        // Out of messages too, a notice above the photos scrolls with them.
        card.draft.error = "Photo 2: No readable image data was provided."
        room -= messages.bounds.height + fade
        height = measured.frame.height
        card.show(.init(model: model, maxHeight: room, measured: measured))
        try await waitUntil("the card fits its notice", in: card.host.view) { measured.frame.height != height }
        let scrolling = descendants(of: card.host.view).compactMap { $0 as? UIScrollView }.filter {
            !($0 is UITextView) && $0.bounds.height > fade && $0.contentSize.height > $0.bounds.height + 0.5
        }
        #expect(fits(room, lines: 1) && messages.bounds.height < 0.5 && scrolling.count == 1, shown())

        // With no room at all, as before the list's first layout, the card still holds one line of reply.
        height = measured.frame.height
        card.show(.init(model: model, maxHeight: -16, measured: measured))
        try await waitUntil("the card has no room", in: card.host.view) { measured.frame.height != height }
        #expect(measured.frame.height > 0 && frame(copy).maxY <= measured.frame.maxY + 0.5
                    && abs(copy.bounds.height - lines.height(1)) < 0.5, shown())
    }

    @Test func tentativeDictationStaysOutOfTheBindingAndFinalWordsFormOneUndoStep() throws {
        var text = "Hello old world"
        let editor = ComposerEditor()
        let input = NativeComposerInput(
            text: Binding(get: { text }, set: { text = $0 }), editor: editor,
            onSend: {}, onCompletionKey: { _ in false }, onPasteImages: { _ in }
        )
        let coordinator = NativeComposerInput.Coordinator(parent: input)
        let view = ComposerTextView()
        view.font = .preferredFont(forTextStyle: .body)
        view.delegate = coordinator
        view.coordinator = coordinator
        coordinator.input = view
        editor.textView = view
        view.text = text
        view.selectedRange = NSRange(location: 6, length: 3)
        coordinator.anchorDictation()
        var transcript = DictationTranscript()
        transcript.receive("new", isFinal: true)
        transcript.receive("words", isFinal: false)
        coordinator.showDictation(transcript)
        #expect(view.text == "Hello new words world")
        #expect(text == "Hello new world")
        #expect(view.textStorage.attribute(.foregroundColor, at: 10, effectiveRange: nil) as? UIColor == .secondaryLabel)
        coordinator.endDictation(transcript.visible)
        #expect(text == "Hello new words world")
        #expect(view.selectedRange == NSRange(location: 15, length: 0))
        let undo = try #require(view.undoManager)
        #expect(undo.undoActionName == "Dictation")
        undo.undo()
        #expect(view.text == "Hello old world")
        #expect(text == view.text)
        undo.redo()
        #expect(view.text == "Hello new words world")
        #expect(text == view.text)
    }

    @Test(arguments: [false, true])
    func dictationKeepsSeparateUndoAcrossNativeRunLoopEvents(typedBefore: Bool) throws {
        let (session, target) = try dictatingSession(MobileTestRecognizer())
        let view = target.input
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        let root = UIViewController()
        window.rootViewController = root
        root.view.addSubview(view)
        view.frame = CGRect(x: 20, y: 100, width: 400, height: 120)
        window.makeKeyAndVisible()
        defer {
            view.resignFirstResponder()
            window.isHidden = true
        }
        try #require(view.becomeFirstResponder())
        let undo = try #require(view.undoManager)
        if typedBefore {
            view.insertText("Typed")
            #expect(session.draft.text == "Typed")
            #expect(view.text == session.draft.text)
            try finishNativeUndoEvent(undo)
        }
        try #require(target.coordinator.beginDictation())
        var transcript = DictationTranscript()
        transcript.receive("Spoken", isFinal: false)
        target.coordinator.showDictation(transcript)
        target.coordinator.endDictation(transcript.visible)
        try finishNativeUndoEvent(undo)
        let dictated = typedBefore ? "Typed Spoken" : "Spoken"
        #expect(session.draft.text == dictated)
        #expect(view.text == session.draft.text)
        view.insertText("!")
        view.insertText("?")
        try finishNativeUndoEvent(undo)
        #expect(session.draft.text == dictated + "!?")
        #expect(view.text == session.draft.text)

        undo.undo()
        #expect(view.text == dictated, "Adjacent ordinary typing keeps its own native undo step")
        #expect(session.draft.text == view.text)
        undo.undo()
        #expect(view.text == (typedBefore ? "Typed" : ""))
        #expect(session.draft.text == view.text)
        if typedBefore {
            try #require(undo.canUndo)
            undo.undo()
            #expect(view.text.isEmpty)
            #expect(session.draft.text.isEmpty)
        }
        undo.redo()
        if typedBefore {
            #expect(view.text == "Typed")
            #expect(session.draft.text == view.text)
            undo.redo()
        }
        #expect(view.text == dictated)
        #expect(session.draft.text == view.text)
        undo.redo()
        #expect(view.text == dictated + "!?")
        #expect(session.draft.text == view.text)
    }

    private func finishNativeUndoEvent(_ undo: UndoManager) throws {
        let loop = CFRunLoopGetMain()
        // App input arrives on separate events. Let UIKit close its group instead of closing it ourselves.
        let stop = try #require(CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max
        ) { _, _ in
            CFRunLoopStop(CFRunLoopGetMain())
        })
        CFRunLoopAddObserver(loop, stop, .defaultMode)
        defer { CFRunLoopRemoveObserver(loop, stop, .defaultMode) }
        let result = CFRunLoopRunInMode(.defaultMode, 1, false)
        try #require(result == .stopped, "The fixture must finish one native run-loop event")
        try #require(undo.groupingLevel == 0, "UIKit must close its own automatic group")
    }

    @Test(arguments: [false, true])
    func losingTheNativeDictationRangePreservesRecognizedWordsThroughTheDraft(finalizes: Bool) {
        var text = "Typed"
        let editor = ComposerEditor()
        let input = NativeComposerInput(
            text: Binding(get: { text }, set: { text = $0 }), editor: editor,
            onSend: {}, onCompletionKey: { _ in false }, onPasteImages: { _ in }
        )
        let coordinator = NativeComposerInput.Coordinator(parent: input)
        let view = ComposerTextView()
        view.delegate = coordinator
        view.coordinator = coordinator
        coordinator.input = view
        editor.textView = view
        view.text = text
        view.selectedRange = NSRange(location: text.utf16.count, length: 0)
        coordinator.anchorDictation()
        var transcript = DictationTranscript()
        transcript.receive("Spoken", isFinal: false)
        coordinator.showDictation(transcript)
        #expect(view.text == "Typed Spoken")

        view.text = ""
        if finalizes { coordinator.endDictation(transcript.visible) }
        else { coordinator.showDictation(transcript) }
        #expect(text == "Typed Spoken")
        #expect(view.text == text)
        #expect(coordinator.lastModelText == text)
        #expect(coordinator.dictationSession == nil)
        #expect(!coordinator.isApplyingDictation)
        #expect(view.undoManager?.isUndoRegistrationEnabled == true)
    }

    @Test func nativeUndoDuringLiveDictationEndsThatSessionWithoutRemovingEarlierTyping() async throws {
        let recognizer = MobileTestRecognizer()
        let (session, target) = try dictatingSession(recognizer)
        defer { session.dictation.deactivate() }
        target.input.insertText("Typed")
        await session.dictation.refreshLanguageSupport()
        session.dictation.toggleRecheckingInput()
        await recognizer.waitUntilListening()
        recognizer.send("Spoken", isFinal: false)
        #expect(target.input.text == "Typed Spoken")

        let undo = try #require(target.input.undoManager)
        undo.undo()
        #expect(!session.dictation.isSessionActive, "Native Undo must end the live dictation session")
        #expect(recognizer.isCancelled)
        #expect(target.input.text == "Typed", "The whole live session is one undo step, not the earlier typing")
        #expect(session.draft.text == target.input.text)
        recognizer.send("Late result", isFinal: true)
        #expect(session.draft.text == "Typed", "A result arriving after Undo cannot restore the session")
        #expect(target.input.text == session.draft.text)
    }

    @Test func redoingAnUndoneLiveDictationSessionRestoresWordsWithoutRestartingRecognition() async throws {
        let recognizer = MobileTestRecognizer()
        let (session, target) = try dictatingSession(recognizer)
        defer { session.dictation.deactivate() }
        target.input.insertText("Typed")
        await session.dictation.refreshLanguageSupport()
        session.dictation.toggleRecheckingInput()
        await recognizer.waitUntilListening()
        recognizer.send("Spoken", isFinal: false)
        let undo = try #require(target.input.undoManager)
        undo.undo()
        #expect(target.input.text == "Typed")
        undo.redo()
        #expect(target.input.text == "Typed Spoken")
        #expect(session.draft.text == target.input.text)
        try #require(target.input.text.utf16.count > 6)
        #expect(target.input.textStorage.attribute(.foregroundColor, at: 6, effectiveRange: nil) as? UIColor == .label)
        #expect(!session.dictation.isSessionActive)
        #expect(recognizer.isCancelled)
        #expect(target.input.undoManager === undo)
        undo.undo()
        #expect(target.input.text == "Typed")
        #expect(session.draft.text == target.input.text)
    }

    @Test func discardedTentativeWordsDoNotLeaveAnEmptyUndoStepOrRemoveEarlierHistory() throws {
        var text = ""
        let input = NativeComposerInput(
            text: Binding(get: { text }, set: { text = $0 }), editor: ComposerEditor(),
            onSend: {}, onCompletionKey: { _ in false }, onPasteImages: { _ in }
        )
        let coordinator = NativeComposerInput.Coordinator(parent: input)
        let view = ComposerTextView()
        view.delegate = coordinator
        view.coordinator = coordinator
        coordinator.input = view
        view.insertText("Typed")
        let undo = try #require(view.undoManager)
        coordinator.anchorDictation()
        var transcript = DictationTranscript()
        transcript.receive("Spoken", isFinal: false)
        coordinator.showDictation(transcript)
        coordinator.endDictation("")
        #expect(view.text == "Typed")
        undo.undo()
        #expect(view.text.isEmpty)
        #expect(text.isEmpty)
        undo.redo()
        #expect(view.text == "Typed")
        #expect(text == view.text)
    }

    @Test func sendWaitsForFinalWordsBeforeSendingThem() async throws {
        let recognizer = MobileTestRecognizer()
        recognizer.finalWords = [("Final words.", true)]
        let outbox = ChannelOutbox(folder: scratchFolder())
        defer { try? FileManager.default.removeItem(at: outbox.folder) }
        let (session, target) = try dictatingSession(recognizer, outbox: outbox)
        defer { session.dictation.deactivate() }
        await session.dictation.refreshLanguageSupport()
        session.dictation.toggleRecheckingInput()
        await recognizer.waitUntilListening()
        recognizer.send("Uncertain words", isFinal: false)
        #expect(session.draft.text.isEmpty)
        #expect(session.canSend)
        #expect(await session.send())
        #expect(session.draft.text.isEmpty)
        #expect(outbox.queue.map(\.text) == ["Final words."], "It sends the finalized words, never the tentative display")
        #expect(!session.dictation.isSessionActive)
        #expect(!session.dictation.holdsSend)
        withExtendedLifetime(target) {}
    }

    @Test func unconfirmedDictationKeepsWordsWithoutPostingAndBlocksDuplicateSubmission() async throws {
        let recognizer = MobileTestRecognizer()
        recognizer.stalls = true
        let outbox = ChannelOutbox(folder: scratchFolder())
        defer { try? FileManager.default.removeItem(at: outbox.folder) }
        let (session, target) = try dictatingSession(recognizer, outbox: outbox)
        defer { session.dictation.deactivate() }
        await session.dictation.refreshLanguageSupport()
        session.dictation.toggleRecheckingInput()
        await recognizer.waitUntilListening()
        recognizer.send("Keep these words", isFinal: false)
        let send = Task { await session.send() }
        await recognizer.waitUntilFinishing()
        #expect(session.dictation.holdsSend)
        #expect(!session.canSend)
        #expect(await !session.send())
        recognizer.rejectFinish()
        #expect(await !send.value)
        #expect(session.draft.text == "Keep these words")
        #expect(target.input.text == session.draft.text)
        #expect(outbox.queue.isEmpty)
        #expect(session.dictation.notice == .unsent(revision: session.draft.revision))
        #expect(!session.dictation.holdsSend)
    }

    @Test(arguments: [false, true])
    func leavingTheComposerCommitsItsWordsAndRejectsLateResults(dismantles: Bool) async throws {
        let recognizer = MobileTestRecognizer()
        let (session, target) = try dictatingSession(recognizer)
        defer { session.dictation.deactivate() }
        await session.dictation.refreshLanguageSupport()
        session.dictation.toggleRecheckingInput()
        await recognizer.waitUntilListening()
        recognizer.send("Stay in this draft", isFinal: false)
        if dismantles {
            NativeComposerInput.dismantleUIView(target.field, coordinator: target.coordinator)
            #expect(session.editor.textView == nil)
        } else {
            session.dictation.deactivate()
        }
        #expect(recognizer.isCancelled)
        #expect(!session.dictation.isSessionActive)
        #expect(session.draft.text == "Stay in this draft")
        recognizer.send("Late result", isFinal: true)
        #expect(session.draft.text == "Stay in this draft")
        #expect(target.input.text == session.draft.text)
    }

    private func dictatingSession(
        _ recognizer: MobileTestRecognizer, outbox: ChannelOutbox? = nil, store: ChannelStore? = nil
    ) throws -> (ComposerSession, MobileDictationTarget) {
        // Without a catalog the outbox only saves, so nothing here posts.
        let store = try store ?? ChannelStore(id: "test", api: ChannelAPI(serverURL: "https://dictation.test"))
        store.outbox = outbox
        _ = try store.apply(.snapshot(.init(
            revision: 1,
            channel: .init(id: "test", name: "Test", model: .init(provider: "test", name: "test"),
                           updatedAt: "2026-10-26T00:00:00Z"),
            lead: .lead(id: "test", profile: .init(name: "Lead", role: "Coordinator",
                                                  avatar: .init(mark: "M4 12H20", color: "#123456")))
        )))
        let draft = ComposerDraft(imageIsReadable: { _ in false })
        let session = ComposerSession(store: store, draft: draft,
                                      dictationSystem: dictationSystem(recognizer))
        let input = NativeComposerInput(
            text: Binding(get: { draft.text }, set: { draft.text = $0 }), editor: session.editor,
            onSend: {}, onCompletionKey: { _ in false }, onPasteImages: { _ in },
            dictation: session.dictation
        )
        let coordinator = NativeComposerInput.Coordinator(parent: input)
        let field = ComposerField(insets: NativeComposerInput.textInsets)
        let view = field.textView
        view.font = .preferredFont(forTextStyle: .body)
        view.delegate = coordinator
        view.coordinator = coordinator
        coordinator.input = view
        session.editor.textView = view
        let target = MobileDictationTarget(field: field, coordinator: coordinator)
        session.dictation.target = target
        return (session, target)
    }

    private func dictationSystem(_ recognizer: MobileTestRecognizer) -> DictationSystem {
        var system = DictationSystem(
            supportedLocale: { Locale(identifier: "en-US") },
            hasMicrophone: { true },
            microphoneAccess: { .granted },
            requestMicrophoneAccess: { Issue.record("Tests must not request microphone access"); return false },
            speechRecognitionDenied: { false },
            installAssets: { _, _ in },
            makeSource: { MobileInertAudioSource() },
            makeRecognizer: { _, _, _ in recognizer },
            announce: { _ in },
            openSettings: { _ in Issue.record("Tests must not open Settings") }
        )
        system.refreshNotifications = []
        return system
    }

    private func scratchFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "tbm-dictation-\(UUID())", directoryHint: .isDirectory)
    }

    @Test func aFailedRequestRevealRetainsItsQuestionThroughRetryUntilSettledSuccess() {
        var preview = ComposerRequestPreviewState()
        let question = ComposerRequestPreviewState.Question(sequence: 40, text: "The original question")
        let first = UUID()
        preview.begin(question, token: first)
        preview.update(.init(token: first, sequence: 40, outcome: .failed("Page returned 503")),
                       requestSequence: 40, currentToken: first)
        #expect(preview.isPresented)
        #expect(preview.question == question)
        #expect(preview.outcome == .failed("Page returned 503"))
        let retry = UUID()
        preview.begin(question, token: retry)
        #expect(preview.isPresented)
        #expect(preview.outcome == .loading)
        preview.update(.init(token: first, sequence: 40, outcome: .failed("An obsolete failure")),
                       requestSequence: 40, currentToken: retry)
        #expect(preview.outcome == .loading)
        preview.update(.init(token: retry, sequence: 41, outcome: .failed("A different request")),
                       requestSequence: 40, currentToken: retry)
        #expect(preview.outcome == .loading)
        preview.update(.init(token: retry, sequence: 40, outcome: .revealed),
                       requestSequence: 40, currentToken: retry)
        #expect(!preview.isPresented)
        #expect(preview.outcome == .revealed)
    }

    @Test(arguments: [false, true])
    func dismissedAndSupersededRequestFailuresNeverReopenTheirPreview(supersedesRequest: Bool) {
        var preview = ComposerRequestPreviewState()
        let token = UUID()
        preview.begin(.init(sequence: 40, text: "Retained"), token: token)
        preview.update(.init(token: token, sequence: 40, outcome: .failed("Failure")),
                       requestSequence: 40, currentToken: token)
        preview.dismiss()
        preview.update(.init(token: token, sequence: 40, outcome: .failed("Later failure")),
                       requestSequence: 40, currentToken: token)
        #expect(!preview.isPresented)
        preview.update(.init(token: token, sequence: 40, outcome: .failed("Obsolete")),
                       requestSequence: supersedesRequest ? 41 : 40,
                       currentToken: supersedesRequest ? token : UUID())
        #expect(preview.question == nil)
        #expect(preview.token == nil)
        #expect(!preview.isPresented)
    }

    @MainActor private final class MobileDictationTarget: DictationTextTarget {
        let field: ComposerField
        let coordinator: NativeComposerInput.Coordinator
        var input: ComposerTextView { field.textView }
        var isInKeyWindow: Bool { false }

        init(field: ComposerField, coordinator: NativeComposerInput.Coordinator) {
            self.field = field
            self.coordinator = coordinator
        }

        func beginDictation() -> Bool {
            coordinator.anchorDictation()
            return coordinator.dictationSession != nil
        }

        func showDictation(_ transcript: DictationTranscript) { coordinator.showDictation(transcript) }
        func endDictation(_ finalized: String) { coordinator.endDictation(finalized) }
    }

    private final class MobileInertAudioSource: DictationAudioSource {
        func start(format: AVAudioFormat, handler: @escaping @Sendable (DictationAudioEvent) -> Void) throws {
            Issue.record("Unit tests must not start audio capture")
            throw ChannelAPIError.invalidResponse
        }
        func stop() {}
    }

    @MainActor private final class MobileTestRecognizer: DictationRecognizing {
        var finalWords: [(String, Bool)] = []
        var stalls = false
        private(set) var isCancelled = false
        private let listening = AsyncStream.makeStream(of: Void.self)
        private let finishing = AsyncStream.makeStream(of: Void.self)
        private var result: (@MainActor (String, Bool) -> Void)?
        private var finishContinuation: CheckedContinuation<Void, any Error>?

        func start(onListening: @escaping @MainActor () -> Void,
                   onResult: @escaping @MainActor (String, Bool) -> Void,
                   onLevel: @escaping @MainActor @Sendable (Double) -> Void,
                   onInterruption: @escaping @MainActor @Sendable () -> Void,
                   onFailure: @escaping @MainActor (any Error) -> Void) async throws {
            result = onResult
            onListening()
            listening.continuation.yield()
        }

        func waitUntilListening() async {
            var events = listening.stream.makeAsyncIterator()
            _ = await events.next()
        }

        func waitUntilFinishing() async {
            var events = finishing.stream.makeAsyncIterator()
            _ = await events.next()
        }

        func send(_ text: String, isFinal: Bool) { result?(text, isFinal) }

        func finish() async throws {
            finishing.continuation.yield()
            if stalls { try await withCheckedThrowingContinuation { finishContinuation = $0 } }
            for (text, isFinal) in finalWords { result?(text, isFinal) }
        }

        func rejectFinish() {
            finishContinuation?.resume(throwing: ChannelAPIError.invalidResponse)
            finishContinuation = nil
        }

        func cancel() {
            isCancelled = true
            finishContinuation?.resume(throwing: CancellationError())
            finishContinuation = nil
        }
    }

    @Test func contextAndPopoverFailuresUseOneSurfaceAndNavigationInvalidatesIt() {
        var preview = ComposerRequestPreviewState()
        let token = UUID()
        preview.contextAppeared()
        preview.begin(.init(sequence: 40, text: "Question"), token: token)
        preview.update(.init(token: token, sequence: 40, outcome: .failed("Failure")),
                       requestSequence: 40, currentToken: token)
        #expect(!preview.isPresented, "The native context preview already shows the failure")
        #expect(preview.outcome == .failed("Failure"))
        preview.contextDisappeared()
        preview.update(.init(token: token, sequence: 40, outcome: .failed("Late failure")),
                       requestSequence: 40, currentToken: token)
        #expect(!preview.isPresented)
        preview.invalidate()
        preview.update(.init(token: token, sequence: 40, outcome: .failed("After navigation")),
                       requestSequence: 40, currentToken: token)
        #expect(preview.question == nil)
        #expect(!preview.isPresented)
    }

    @Test func anObsoleteRequestPreviewDismissalCannotUncoverItsReplacement() {
        let interaction = ChannelInteraction()
        let first = UUID()
        let replacement = UUID()
        interaction.requestPreviewDidAppear(first)
        #expect(interaction.isRequestPreviewPresented)
        interaction.requestPreviewDidAppear(replacement)
        interaction.requestPreviewDidDisappear(first)
        #expect(interaction.isRequestPreviewPresented)
        interaction.requestPreviewDidDisappear(replacement)
        #expect(!interaction.isRequestPreviewPresented)
        interaction.requestPreviewDidDisappear(first)
        #expect(!interaction.isRequestPreviewPresented)
    }

    @Test func supersessionKeepsClosingPreviewContentButRejectsLateResults() {
        var preview = ComposerRequestPreviewState()
        let question = ComposerRequestPreviewState.Question(sequence: 40, text: "Closing question")
        let token = UUID()
        preview.begin(question, token: token)
        preview.update(.init(token: token, sequence: 40, outcome: .failed("Failure")),
                       requestSequence: 40, currentToken: token)
        #expect(preview.isPresented)
        preview.update(nil, requestSequence: 41, currentToken: UUID())
        #expect(!preview.isPresented)
        #expect(preview.question == question)
        #expect(preview.token == nil)
        #expect(preview.outcome == nil)
        preview.update(.init(token: token, sequence: 40, outcome: .failed("Late failure")),
                       requestSequence: 40, currentToken: token)
        #expect(!preview.isPresented)
    }

    @Test func leavingTheRequestContextBeforeFailureKeepsItsErrorWithoutOpeningAPreview() {
        var preview = ComposerRequestPreviewState()
        let question = ComposerRequestPreviewState.Question(sequence: 40, text: "Retained question")
        let token = UUID()
        preview.begin(question, token: token)
        preview.dismiss()
        preview.update(.init(token: token, sequence: 40, outcome: .failed("Actual operation error")),
                       requestSequence: 40, currentToken: token)
        #expect(!preview.isPresented)
        #expect(preview.question == question)
        #expect(preview.outcome == .failed("Actual operation error"))
    }
}

@MainActor @Observable private final class KeyboardScreen {
    var showsFind = false
    var keyboardIsVisible = false
}

/// The channel list's shape around one card: its row shows the card at rest while it's open, and the
/// list holds the reply both copies share.
private struct InboxReplyHarness: View {
    let cards: InboxCards
    let inbox: InboxCards.Inbox
    let catalog: ChannelCatalogStore
    /// The whole card, in place of only its reply.
    var card: Card?

    struct Card {
        let model: AppModel
        let maxHeight: CGFloat
        let measured: Measured
    }

    @MainActor final class Measured {
        var frame = CGRect.zero
    }

    var body: some View {
        List {
            if cards.opened == inbox.target {
                if let card {
                    InboxCard(inbox: inbox, catalog: catalog, cards: cards, now: .now, maxHeight: card.maxHeight)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { card.measured.frame = $0 }
                        .environment(card.model)
                } else {
                    InboxReplyField(inbox: inbox, composer: cards.composer(for: inbox, on: catalog), cards: cards,
                                    isEditing: false)
                }
            }
        }
        .listStyle(.plain)
        .inboxCardList(cards, targets: [inbox.target], bounds: .constant(.zero), endsWhenChanging: []) { _, _ in
            EmptyView()
        } row: { _ in
            EmptyView()
        }
    }

    /// One channel's card in a window, with the channel's draft and no motion.
    @MainActor struct Hosted {
        let draft = ComposerDraft(imageIsReadable: { _ in true })
        let cards: InboxCards
        let inbox: InboxCards.Inbox
        let catalog: ChannelCatalogStore
        let host: UIHostingController<InboxReplyHarness>
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 360, height: 600))

        init(inbox messages: [ChannelMessage] = []) throws {
            let server = "https://inbox-card.invalid"
            let draft = draft
            cards = InboxCards(checks: CardChecks { _, change, completion in change(); completion() },
                               draft: { _ in draft }, announce: { _ in })
            let channel = Channel(id: "workshop", name: "Workshop", model: .init(provider: "test", name: "test"),
                                  inbox: messages, updatedAt: "2026-10-26T12:00:00Z")
            inbox = .init(target: try #require(ChannelTarget(serverURL: server, channelID: channel.id)),
                          channel: channel, agents: [])
            catalog = ChannelCatalogStore(api: try ChannelAPI(serverURL: server))
            host = UIHostingController(rootView: InboxReplyHarness(cards: cards, inbox: inbox, catalog: catalog))
            window.rootViewController = host
            window.isHidden = false
        }

        func show(_ card: Card) {
            host.rootView = InboxReplyHarness(cards: cards, inbox: inbox, catalog: catalog, card: card)
        }

        /// The card's words at rest, passing over a folded row's cell that the list hides for reuse.
        var resting: ComposerTextView? {
            func shown(in view: UIView) -> [UIView] {
                view.subviews.filter { !$0.isHidden }.flatMap { [$0] + shown(in: $0) }
            }
            return shown(in: host.view).lazy.compactMap { $0 as? ComposerTextView }.first
        }
    }
}

/// The channel screen's shape: one keyboard value at the root, and Find taking the composer's place.
private struct KeyboardValueHarness<Composer: View, Find: View>: View {
    let screen: KeyboardScreen
    let composer: Composer
    let find: Find

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if screen.showsFind { find } else { composer }
        }
        .environment(\.softwareKeyboardIsVisible, screen.keyboardIsVisible)
    }
}
