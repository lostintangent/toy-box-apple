import AppKit
@testable import ToyBoxClient
import ToyBoxKit
import Foundation
import Observation
import Speech
import SwiftUI
import ToyBoxUI
import Synchronization
import Testing
@testable import ToyBoxDesktop
import ToyBoxTesting

@MainActor @Suite(.timeLimit(.minutes(1)))
struct ComposerTests {
    @Test func sharedDraftNormalizesTheMacsNativeSVGInsteadOfLosingIt() async throws {
        let data = Data("""
            <svg xmlns="http://www.w3.org/2000/svg" width="64" height="64">
            <rect width="64" height="64" fill="red"/>
            </svg>
            """.utf8)
        let draft = ComposerDraft()
        let native = try #require(await draft.loadThumbnail(for: .init(name: "Mark.svg", mimeType: "image/svg+xml", data: data)))
        let nativeColor = try #require(NSBitmapImageRep(cgImage: native).colorAt(x: 32, y: 32)?.usingColorSpace(.sRGB))
        draft.append(.init(name: "Mark.svg", mimeType: "image/svg+xml", data: data))
        try await finishLoading(draft)
        #expect(draft.attachments.count == 1)
        #expect(draft.attachments.first?.name == "Mark.jpg")
        #expect(draft.attachments.first?.mimeType == "image/jpeg")
        #expect(!draft.hasUnreadableAttachment)
        #expect(draft.error == nil)
        let prepared = try #require(draft.attachments.first)
        let thumbnail = try #require(await draft.loadThumbnail(for: prepared))
        let color = try #require(NSBitmapImageRep(cgImage: thumbnail).colorAt(x: 32, y: 32)?.usingColorSpace(.sRGB))
        #expect(color.redComponent > 0.9)
        #expect(nativeColor.redComponent > nativeColor.greenComponent + 0.5)
        #expect(abs(color.redComponent - nativeColor.redComponent) < 0.02)
        #expect(abs(color.greenComponent - nativeColor.greenComponent) < 0.02)
        #expect(abs(color.blueComponent - nativeColor.blueComponent) < 0.02)
    }

    @Test func mentionManagementHidesOrDisablesCreationUntilAnActionIsAvailable() async throws {
        let draft = ComposerDraft()
        draft.text = "@new-person"
        let (window, input) = try await hostComposer(
            draft: draft, dictation: Dictation(system: .scripted())
        )
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderBack(nil)
        defer { window.makeFirstResponder(nil); window.close() }
        let coordinator = try #require(input.coordinator)
        input.setSelectedRange(NSRange(location: input.string.utf16.count, length: 0))
        let enter = try key("\r", code: 36, in: window)
        for management: NativeComposerInput.AgentManagement in [.hidden, .disabled] {
            coordinator.parent.agentManagement = management
            coordinator.updateCompletion()
            #expect(coordinator.isCompletionVisible == management.isVisible)
            #expect(!management.isEnabled)
            #expect(coordinator.handle(enter))
            #expect(draft.text == "@new-person")
        }
        var created: [String] = []
        coordinator.parent.agentManagement = .enabled(create: { name in
            created.append(name)
            return .init(id: "created", name: name)
        }, edit: { _ in Issue.record("Creating a mention must not edit an existing agent") })
        coordinator.updateCompletion()
        #expect(coordinator.isCompletionVisible)
        #expect(coordinator.handle(enter))
        try await waitUntil("the created agent replaces the mention query") { draft.text == "@new-person " }
        #expect(created == ["New Person"])
    }

    @Test func nativeEditingKeepsNewlinesUndoAndAccessibilityEditsButOnlyReturnSends() throws {
        var text = ""
        var sends = 0
        let parent = NativeComposerInput(
            text: .init(get: { text }, set: { text = $0 }), height: .constant(44),
            dragging: .constant(false), fontSize: 14,
            focusRequest: UUID(), agents: [.lead(id: "lead")],
            onSend: { sends += 1 }, onFiles: { _ in }, onImage: { _ in },
            onError: { _ in }, agentManagement: .disabled
        )
        let coordinator = parent.makeCoordinator()
        let input = ComposerTextView(frame: .init(x: 0, y: 0, width: 400, height: 80))
        input.isRichText = false
        input.allowsUndo = true
        input.delegate = coordinator
        input.coordinator = coordinator
        coordinator.input = input
        let window = NSWindow(contentRect: input.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = input
        defer { window.close() }
        #expect(window.makeFirstResponder(input))
        let undo = try #require(input.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        input.insertText("First line", replacementRange: .init(location: 0, length: 0))
        undo.endUndoGrouping()
        input.breakUndoCoalescing()
        #expect(text == "First line")
        let newline = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
        undo.beginUndoGrouping()
        input.keyDown(with: newline)
        input.insertText("Second line", replacementRange: input.selectedRange())
        undo.endUndoGrouping()
        #expect(text == "First line\nSecond line")
        #expect(sends == 0)
        undo.undo()
        #expect(input.string == "First line")
        #expect(text == input.string)
        undo.redo()
        #expect(text == "First line\nSecond line")
        #expect(text == input.string)
        #expect(input.selectedRange() == NSRange(location: text.utf16.count, length: 0))

        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        input.setAccessibilityValue("Accessible edit")
        #expect(input.string == "Accessible edit")
        #expect(text == input.string)

        #expect(try coordinator.handle(key("\r", code: 36, in: window)))
        #expect(try coordinator.handle(key("\r", code: 36, in: window, modifiers: .command)))
        #expect(sends == 2)
        #expect(try !coordinator.handle(key("\r", code: 36, in: window, modifiers: .shift)))
        input.setMarkedText("\u{5019}\u{88dc}", selectedRange: .init(location: 2, length: 0),
                            replacementRange: .init(location: NSNotFound, length: 0))
        #expect(input.hasMarkedText())
        #expect(try !coordinator.handle(key("\r", code: 36, in: window)))
        #expect(sends == 2)
        input.unmarkText()
        var sendsAndOpen = 0
        var dismissals = 0
        coordinator.parent.onSendAndOpen = { sendsAndOpen += 1 }
        coordinator.parent.onEscape = { dismissals += 1 }
        #expect(try coordinator.handle(key("\r", code: 36, in: window, modifiers: .command)))
        #expect(try coordinator.handle(key("\u{1b}", code: 53, in: window)))
        #expect(sendsAndOpen == 1)
        #expect(dismissals == 1)
        #expect(sends == 2)
        coordinator.parent.isEditable = false
        #expect(try coordinator.handle(key("\r", code: 36, in: window, modifiers: .command)))
        #expect(sendsAndOpen == 1)
        coordinator.parent.isEditable = true
        input.setMarkedText("\u{5019}\u{88dc}", selectedRange: .init(location: 2, length: 0),
                            replacementRange: .init(location: NSNotFound, length: 0))
        #expect(input.hasMarkedText())
        let scroll = NSScrollView()
        scroll.documentView = input
        NativeComposerInput.dismantleNSView(scroll, coordinator: coordinator)
        #expect(!input.hasMarkedText())
        #expect(text == input.string)
        #expect(text.contains("\u{5019}\u{88dc}"))
    }

    @Test func pasteboardImagesAndFilesUseTheSameImportCallbacks() throws {
        var images: [ComposerAttachment] = []
        var files: [URL] = []
        var errors: [String] = []
        let parent = NativeComposerInput(
            text: .constant(""), height: .constant(44),
            dragging: .constant(false), fontSize: 14, focusRequest: UUID(),
            agents: [], onSend: {}, onFiles: { files += $0 },
            onImage: { images.append($0) }, onError: { errors.append($0) },
            agentManagement: .disabled
        )
        let coordinator = parent.makeCoordinator()
        let input = ComposerTextView()
        input.isRichText = false
        input.importsGraphics = false
        input.coordinator = coordinator
        let pasteboard = NSPasteboard.withUniqueName()
        input.attachmentPasteboard = pasteboard
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        defer { pasteboard.releaseGlobally() }
        let image = try sampleImage()
        #expect(pasteboard.setData(image.data, forType: .png))
        #expect(input.validateMenuItem(paste))
        input.paste(nil)
        #expect(images.first?.data == image.data)
        #expect(images.first?.mimeType == "image/png")
        pasteboard.clearContents()
        let file = URL(fileURLWithPath: "/tmp/composer-pasteboard-fixture.png")
        #expect(pasteboard.writeObjects([file as NSURL]))
        #expect(input.validateMenuItem(paste))
        #expect(coordinator.acceptPasteboard(pasteboard))
        #expect(files == [file])
        #expect(images.count == 1)
        // Finder's copy names the file as text in the same item, which isn't pasted beside it.
        let finderItem = NSPasteboardItem()
        finderItem.setString(file.absoluteString, forType: .fileURL)
        finderItem.setString(file.lastPathComponent, forType: .string)
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([finderItem]))
        input.paste(nil)
        #expect(files == [file, file])
        #expect(input.string.isEmpty)
        pasteboard.clearContents()
        #expect(pasteboard.setString("Ordinary text", forType: .string))
        #expect(!coordinator.canAcceptPasteboard(pasteboard))
        #expect(!coordinator.acceptPasteboard(pasteboard))
        let tiff = try #require(NSImage(data: image.data)?.tiffRepresentation)
        pasteboard.declareTypes([.tiff, .png], owner: nil)
        #expect(pasteboard.setData(tiff, forType: .tiff))
        #expect(pasteboard.setData(image.data, forType: .png))
        #expect(coordinator.acceptPasteboard(pasteboard))
        #expect(images.last?.data == image.data)
        #expect(images.last?.mimeType == "image/png")
        pasteboard.declareTypes([.tiff], owner: nil)
        #expect(pasteboard.setData(tiff, forType: .tiff))
        #expect(input.validateMenuItem(paste))
        input.paste(nil)
        #expect(images.last?.mimeType == "image/png")
        #expect(images.last.flatMap { NSImage(data: $0.data) } != nil)
        pasteboard.declareTypes([.string, .tiff, .png], owner: nil)
        #expect(pasteboard.setString("Copied spreadsheet cells", forType: .string))
        #expect(pasteboard.setData(tiff, forType: .tiff))
        #expect(pasteboard.setData(image.data, forType: .png))
        #expect(!coordinator.canAcceptPasteboard(pasteboard))
        #expect(!coordinator.acceptPasteboard(pasteboard))
        #expect(images.count == 3)
        pasteboard.declareTypes([.tiff, .string], owner: nil)
        #expect(pasteboard.setData(tiff, forType: .tiff))
        #expect(pasteboard.setString("Image description", forType: .string))
        #expect(coordinator.canAcceptPasteboard(pasteboard))
        #expect(coordinator.acceptPasteboard(pasteboard))
        #expect(images.count == 4)
        // Copy Draft writes a video as its own bytes, which paste back as they are.
        let clip = ComposerAttachment(name: "clip.mov", mimeType: "video/quicktime",
                                 data: Data((0..<4096).map { UInt8($0 % 251) }))
        let copied = ComposerDraft()
        copied.append(clip)
        copied.copy(to: pasteboard)
        #expect(input.validateMenuItem(paste))
        input.paste(nil)
        #expect(images.count == 5)
        #expect(images.last?.data == clip.data)
        #expect(images.last?.mimeType == "video/quicktime")
        // Copy Draft writes its caption as an item of its own, so the caption and the clip both paste.
        copied.text = "A caption before the clip"
        copied.copy(to: pasteboard)
        #expect(coordinator.canAcceptPasteboard(pasteboard))
        #expect(input.validateMenuItem(paste))
        input.paste(nil)
        #expect(images.count == 6)
        #expect(images.last?.data == clip.data)
        #expect(input.string == "A caption before the clip")
        input.isEditable = false
        #expect(!input.validateMenuItem(paste))
        input.paste(nil)
        pasteboard.declareTypes([.png], owner: nil)
        #expect(pasteboard.setData(Data([1, 2, 3]), forType: .png))
        #expect(coordinator.acceptPasteboard(pasteboard))
        #expect(errors.count == 1)
        #expect(errors.first?.contains("could not be read") == true)
        #expect(images.count == 6)
    }

    @Test func copyDraftKeepsTheTextAndEachImageInItsOriginalBytes() async throws {
        let draft = ComposerDraft()
        draft.text = "A draft to keep\nwith its spacing."
        let image = try sampleImage()
        draft.append(image)
        try await finishLoading(draft)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        draft.copy(to: pasteboard)
        var items = try #require(pasteboard.pasteboardItems)
        #expect(items.map { $0.string(forType: .string) } == [draft.text, nil])
        #expect(items.last?.data(forType: .png) == image.data)
        draft.text = ""
        draft.copy(to: pasteboard)
        items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 1)
        #expect(items.first?.data(forType: .png) == image.data)
    }

    @Test func tabLeavesTheComposerLikeATextareaUnlessItAcceptsAMention() async throws {
        let draft = ComposerDraft()
        draft.text = "@lead "
        // AppKit neighbors keep these focus moves out of SwiftUI's focus state, which tests running
        // alongside this one rely on to focus their own fields.
        let before = NSTextField(frame: NSRect(x: 0, y: 190, width: 400, height: 22))
        before.placeholderString = "Before"
        let after = NSTextField(frame: NSRect(x: 0, y: 8, width: 400, height: 22))
        after.placeholderString = "After"
        // Fixed frames, with no sizing constraints from the host. In an autolayout container, each
        // move of the host invalidated its safe area, and CI's display cycle looped on that until
        // AppKit threw.
        let host = NSHostingView(rootView: ComposerInputTestHost(draft: draft, startsAtEnd: true))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 40, width: 400, height: 140)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 220))
        [before, host, after].forEach(container.addSubview)
        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        // The mention popover only shows from an ordered-in window, so keep it out of sight.
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        defer {
            // Resigning closes any open mention popover before the window goes.
            window.makeFirstResponder(nil)
            window.orderOut(nil)
            window.close()
        }
        try await waitUntil("the composer mounts", in: container) { composerInput(in: container) != nil }
        let input = try #require(composerInput(in: container))
        #expect(input.selectedRange() == NSRange(location: draft.text.utf16.count, length: 0))
        func press(_ keyCode: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws {
            input.keyDown(with: try key(characters, code: keyCode, in: window, modifiers: modifiers))
        }
        func type(_ text: String) async throws {
            #expect(window.makeFirstResponder(input))
            input.string = ""
            input.insertText(text, replacementRange: input.selectedRange())
            try await waitUntil("the text and mention menu update", in: host) {
                draft.text == text && input.coordinator?.isCompletionVisible == (text == "@")
            }
        }
        var focusedField: String? {
            let responder: AnyObject? = (window.firstResponder as? NSText)?.delegate ?? window.firstResponder
            return (responder as? NSTextField)?.placeholderString
        }

        try await type("Hello")
        try press(48, "\t")
        #expect(focusedField == "After")
        try await type("Hello")
        try press(48, "\u{19}", .shift)
        #expect(focusedField == "Before")
        #expect(draft.text == "Hello")
        try await type("Hello")
        try press(48, "\t", .option)
        #expect(window.firstResponder === input)
        #expect(draft.text == "Hello\t")

        // With the mention list open, Tab accepts like Return. Shift still moves back, as in the pane,
        // and Option-Tab is still a literal tab.
        try await type("@")
        try press(48, "\t")
        #expect(window.firstResponder === input)
        #expect(draft.text == "@lead ")
        try await type("@")
        try press(48, "\u{19}", .shift)
        #expect(focusedField == "Before")
        #expect(draft.text == "@")
        try await type("@")
        try press(48, "\t", .option)
        #expect(window.firstResponder === input)
        #expect(draft.text == "@\t")
        try await type("@")
        try press(36, "\r", .shift)
        #expect(draft.text == "@\n")
        // The new line ends the mention, so Return sends rather than accepting one.
        try press(36, "\r")
        #expect(draft.text == "@\n")

        // Accepting is one undo step back to the query. Escape then closes the menu for good and
        // keeps the query.
        try await type("@")
        let undo = try #require(input.undoManager)
        undo.removeAllActions()
        try press(48, "\t")
        #expect(draft.text == "@lead ")
        undo.undo()
        #expect(draft.text == "@")
        input.setSelectedRange(NSRange(location: 1, length: 0))
        input.coordinator?.updateCompletion()
        try await waitUntil("the mention menu reopens", in: host) { input.coordinator?.isCompletionVisible == true }
        try press(53, "\u{1b}")
        input.coordinator?.updateCompletion()
        #expect(input.coordinator?.isCompletionVisible == false)
        #expect(draft.text == "@")
    }

    @Test func modelSynchronizationDoesNotOverwriteAnInProgressNativeEdit() throws {
        let draft = ComposerDraft()
        draft.text = "Seed"
        let parent = NativeComposerInput(
            text: .init(get: { draft.text }, set: { draft.text = $0 }), height: .constant(44),
            dragging: .constant(false), fontSize: 14, focusRequest: UUID(),
            agents: [], onSend: {}, onFiles: { _ in }, onImage: { _ in },
            onError: { _ in }, agentManagement: .disabled
        )
        let coordinator = parent.makeCoordinator()
        let input = ComposerTextView()
        coordinator.input = input
        for (index, character) in ["a", "b", "c"].enumerated() {
            let pendingText = draft.text + character
            input.string = pendingText
            input.setSelectedRange(NSRange(location: pendingText.utf16.count, length: 0))
            coordinator.synchronizeModelText(draft.text)
            #expect(input.string == "Seed" + String("abc".prefix(index + 1)))
            #expect(input.selectedRange() == NSRange(location: pendingText.utf16.count, length: 0))
            coordinator.textDidChange(Notification(name: NSText.didChangeNotification))
            #expect(draft.text == pendingText)
        }
        draft.text = "Reply: Seedabc"
        coordinator.synchronizeModelText(draft.text)
        #expect(input.string == draft.text)
        #expect(input.selectedRange() == NSRange(location: draft.text.utf16.count, length: 0))
        input.setSelectedRange(NSRange(location: 2, length: 4))
        draft.text += "!"
        coordinator.synchronizeModelText(draft.text)
        #expect(input.selectedRange() == NSRange(location: 2, length: 4))
        input.delegate = coordinator
        input.coordinator = coordinator
        input.allowsUndo = true
        coordinator.history.groupsByEvent = false
        coordinator.history.beginUndoGrouping()
        input.setMarkedText("\u{5019}\u{88dc}", selectedRange: .init(location: 2, length: 0),
                            replacementRange: .init(location: NSNotFound, length: 0))
        coordinator.history.endUndoGrouping()
        #expect(input.hasMarkedText())
        let server = try #require(URL(string: "http://localhost:3210"))
        let inbox = QuickSendPrefillInbox(serverURL: server, draft: ComposerDraft())
        inbox.receive(.init(text: "Shared selection"))
        let store = ChannelStore(id: "test", api: try ChannelAPI(serverURL: server.absoluteString))
        let session = AuxiliaryComposerSession(store: store, scope: .quickSend, draft: draft)
        session.prepareForExternalEdit = { coordinator.leaveDocument() }
        #expect(inbox.apply(to: session))
        #expect(!input.hasMarkedText())
        let beforePrefill = input.string
        #expect(beforePrefill.contains("\u{5019}\u{88dc}"))
        #expect(draft.text == beforePrefill + "\n\nShared selection")
        coordinator.history.removeAllActions()
        coordinator.history.beginUndoGrouping()
        coordinator.synchronizeModelText(draft.text)
        coordinator.history.endUndoGrouping()
        #expect(input.string == draft.text)
        coordinator.history.undo()
        #expect(input.string == beforePrefill)
        #expect(draft.text == beforePrefill)
        coordinator.history.redo()
        #expect(draft.text == beforePrefill + "\n\nShared selection")
    }

    @Test func replyPlacesTheCaretAfterTheHandleWhereverTheCaretWas() throws {
        let store = ChannelStore(id: "test", api: try ChannelAPI(serverURL: "http://localhost:3210"))
        let agent = ChannelAgent(id: "ada", name: "Ada Lovelace")
        for caret in [2, "Hi there".utf16.count] {
            let draft = ComposerDraft()
            draft.text = "Hi there"
            let parent = NativeComposerInput(
                text: .init(get: { draft.text }, set: { draft.text = $0 }), height: .constant(44),
                dragging: .constant(false), fontSize: 14, focusRequest: UUID(),
                agents: [], onSend: {}, onFiles: { _ in }, onImage: { _ in },
                onError: { _ in }, agentManagement: .disabled
            )
            let coordinator = parent.makeCoordinator()
            let input = ComposerTextView()
            coordinator.input = input
            input.string = draft.text
            coordinator.synchronizeModelText(draft.text)
            input.setSelectedRange(NSRange(location: caret, length: 0))
            let before = draft.text.utf16.count
            #expect(ChannelComposerSession(store: store, draft: draft).reply(to: agent))
            coordinator.synchronizeModelText(draft.text)
            coordinator.placeCaret(for: .init(id: UUID(), location: draft.text.utf16.count - before))
            #expect(input.string == "@ada-lovelace Hi there")
            #expect(input.selectedRange() == NSRange(location: "@ada-lovelace ".utf16.count, length: 0))
        }
    }

    @Test func bookmarksHighlightStartsAtEitherEndStopsThereAndMovesOnWhenItsRowGoes() {
        let rows = [30, 20, 10]
        var highlight = ComposerBookmarksPopover.Highlight()
        highlight.move(by: 1, in: rows)
        #expect(highlight.sequence == 30)
        highlight.move(by: -1, in: rows)
        #expect(highlight.sequence == 30)
        highlight = .init()
        highlight.move(by: -1, in: rows)
        #expect(highlight.sequence == 10)
        highlight.move(by: 1, in: rows)
        #expect(highlight.sequence == 10)
        highlight.move(by: 1, in: [])
        #expect(highlight.sequence == 10)

        highlight = .init(sequence: 20)
        highlight.remove(30, from: rows)
        #expect(highlight.sequence == 20)
        highlight.remove(20, from: rows)
        #expect(highlight.sequence == 10)
        highlight.remove(10, from: [30, 10])
        #expect(highlight.sequence == 30)
        highlight.remove(30, from: [30])
        #expect(highlight.sequence == nil)
    }

    @Test func bookmarksListTakesFocusAndOpensOrRemovesTheHighlightedRowFromTheKeyboard() async throws {
        let transport = MockTransport { _, _ in MockResponse(status: 204) }
        let store = ChannelStore(id: "test", api: try transport.api())
        let channel = Channel(id: "test", name: "Test", model: .init(provider: "test", name: "test"),
                              updatedAt: "2026-10-24T00:00:00Z")
        let messages = (1...3).map { sequence in
            ChannelMessage(id: "message-\(sequence)", sequence: sequence, timestamp: "2026-10-24T00:0\(sequence):00Z",
                           sender: .user, content: .text("Message \(sequence)"))
        }
        _ = try store.apply(.snapshot(.init(revision: 1, channel: channel, lead: .lead(id: "lead"),
                                                                 messages: messages, bookmarks: [1, 2, 3])))
        let revealed = Mutex<[Int]>([])
        let host = NSHostingView(rootView: ComposerBookmarksPopover(store: store) { sequence in
            revealed.withLock { $0.append(sequence) }
        })
        let window = BookmarksKeyWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 360, height: 420),
                                        styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        func press(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
            window.sendEvent(try key(characters, code: code, in: window, modifiers: modifiers))
        }
        func down() throws { try press("\u{F701}", code: 125, modifiers: [.numericPad, .function]) }
        func up() throws { try press("\u{F700}", code: 126, modifiers: [.numericPad, .function]) }

        // Laying out mounts the list, which takes focus as it appears, so no click comes first.
        host.layoutSubtreeIfNeeded()
        try press("\r", code: 36)
        try press("\u{F728}", code: 117)
        #expect(revealed.withLock { $0 }.isEmpty)
        #expect(store.bookmarks == [1, 2, 3])

        try down()
        try press("\r", code: 36)
        try up()
        try press(" ", code: 49)
        #expect(revealed.withLock { $0 } == [3, 3])

        try down()
        try press("\u{7F}", code: 51)
        try await waitUntil("Delete removes the highlighted bookmark", in: host) { store.bookmarks == [1, 3] }
        try press("\r", code: 36)
        try up()
        try up()
        try press("\u{F728}", code: 117)
        try await waitUntil("Forward Delete removes the highlighted bookmark", in: host) { store.bookmarks == [1] }
        try press("\r", code: 36)
        #expect(revealed.withLock { $0 } == [3, 3, 1, 1])
    }

    @Test(arguments: [NSScroller.Style.legacy, .overlay])
    func imageStripKeepsOneHeightWhenItsImagesOverflowAndStillScrolls(scrollerStyle: NSScroller.Style) throws {
        let draft = ComposerDraft()
        for _ in 0..<6 { draft.append(try sampleImage()) }
        var heights: [CGFloat] = []
        for width: CGFloat in [160, 640] {
            let fixture = hostImageStrip(draft: draft, width: width)
            defer { fixture.window.close() }
            try #require(fixture.scrollViews.count == 1)
            let scrollView = try #require(fixture.scrollViews.first)
            scrollView.scrollerStyle = scrollerStyle
            fixture.view.layoutSubtreeIfNeeded()
            #expect(scrollView.scrollerStyle == scrollerStyle)
            heights.append(fixture.view.fittingSize.height)
            #expect(fixture.view.fittingSize.height > 0)
            #expect(!scrollView.hasHorizontalScroller)
            let document = try #require(scrollView.documentView)
            let clip = scrollView.contentView
            let overflow = max(0, document.frame.width - clip.bounds.width)
            #expect(width == 160 ? overflow > 0 : overflow == 0)

            var target = clip.bounds
            target.origin.x = document.frame.maxX
            let constrained = clip.constrainBoundsRect(target)
            #expect(constrained.minX == overflow)
            clip.scroll(to: constrained.origin)
            scrollView.reflectScrolledClipView(clip)
            fixture.view.layoutSubtreeIfNeeded()
            #expect(clip.bounds.minX == overflow)
            #expect(scrollView.documentVisibleRect.maxX >= document.bounds.maxX)
            target.origin.x = 0
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scrollView.reflectScrolledClipView(clip)
            #expect(clip.bounds.minX == 0)
        }
        #expect(heights[0] == heights[1], "\(scrollerStyle) scrollers: \(heights)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOY_BOX_TEST_IMAGE_STRIP_SCROLLING"] == "1",
                   "Native wheel input requires an awake, unlocked Mac. Opt in with TOY_BOX_TEST_IMAGE_STRIP_SCROLLING=1."))
    func imageStripOverflowRespondsToWheelInput() async throws {
        let draft = ComposerDraft()
        for _ in 0..<6 { draft.append(try sampleImage()) }
        var heights: [CGFloat] = []
        var geometry: [String] = []
        // Six 68pt tiles need 482pt, so they overflow at 160 and fit at 640.
        for width: CGFloat in [160, 640] {
            let (view, window, scrollViews) = hostImageStrip(draft: draft, width: width)
            defer { window.close() }
            heights.append(view.fittingSize.height)
            geometry.append("\(view.fittingSize) at \(width): " + scrollViews.map {
                "\($0.frame.size) horizontal scroller \($0.hasHorizontalScroller ? "\($0.horizontalScroller?.frame.size ?? .zero)" : "none")"
            }.joined(separator: ", "))

            // Hiding the scroller must not strand the overflow: a trackpad or Shift-wheel still reaches it.
            guard width == 160 else { continue }
            let scrollView = try #require(scrollViews.first)
            do {
                try await waitUntil("the overflowing strip scrolls sideways", in: view) {
                    if scrollView.contentView.bounds.minX > 0 { return true }
                    let notch = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                                     wheel1: 0, wheel2: -3, wheel3: 0))
                    scrollView.scrollWheel(with: try #require(NSEvent(cgEvent: notch)))
                    return scrollView.contentView.bounds.minX > 0
                }
            } catch {
                let session = CGSessionCopyCurrentDictionary() as? [String: Any]
                print("""
                    Image-strip scroll readiness failed: \(error)
                    Initial geometry: \(geometry.joined(separator: "; "))
                    Window visible: \(window.isVisible), host frame: \(view.frame), fitting size: \(view.fittingSize)
                    Scroll frame: \(scrollView.frame), clip frame: \(scrollView.contentView.frame), clip bounds: \(scrollView.contentView.bounds)
                    Document frame: \(String(describing: scrollView.documentView?.frame)), document bounds: \(String(describing: scrollView.documentView?.bounds))
                    Visible document: \(scrollView.documentVisibleRect), scroller style: \(scrollView.scrollerStyle.rawValue)
                    Display asleep: \(CGDisplayIsAsleep(CGMainDisplayID())), screen locked: \(String(describing: session?["CGSSessionScreenIsLocked"] as? Bool))
                    """)
                throw error
            }
        }
        let style = NSScroller.preferredScrollerStyle == .legacy ? "legacy" : "overlay"
        #expect(heights[0] == heights[1], "\(style) scrollers. \(geometry.joined(separator: "; "))")
    }

    @Test func dictationShowsTentativeWordsInPlaceAndCommitsFinalWordsAsOneUndoStep() async throws {
        let draft = ComposerDraft()
        draft.text = "Ship it today"
        let recognizer = ManualDictationRecognizer()
        let dictation = Dictation(system: .manual(recognizer))
        let (window, input) = try await hostComposer(draft: draft, dictation: dictation)
        defer { window.close() }
        input.setSelectedRange(NSRange(location: 8, length: 5))
        dictation.toggle()
        try await waitUntil("dictation listens") { dictation.phase == .listening }
        #expect(input.isDictating)

        recognizer.send("tomorrow", isFinal: false)
        #expect(input.string == "Ship it tomorrow")
        #expect(draft.text == "Ship it today", "Tentative words never reach the draft")
        #expect(color(of: input, at: 9) == .secondaryLabelColor)
        #expect(input.selectedRange() == NSRange(location: 16, length: 0))
        #expect(dictation.hasWords)

        recognizer.send("tomorrow", isFinal: true)
        recognizer.send(" morning", isFinal: false)
        #expect(input.string == "Ship it tomorrow morning")
        #expect(draft.text == "Ship it tomorrow")
        #expect(color(of: input, at: 9) == .textColor)
        #expect(color(of: input, at: 18) == .secondaryLabelColor)

        recognizer.finalWords = [(" morning.", true)]
        #expect(await dictation.stop())
        #expect(!dictation.isSessionActive && !input.isDictating)
        #expect(input.string == "Ship it tomorrow morning.")
        #expect(draft.text == input.string)
        #expect(color(of: input, at: 18) == .textColor)
        #expect(input.selectedRange() == NSRange(location: 25, length: 0))

        let undo = try #require(input.undoManager)
        #expect(undo.undoActionName == "Dictation")
        undo.undo()
        #expect(input.string == "Ship it today")
        #expect(draft.text == input.string)
        undo.redo()
        #expect(input.string == "Ship it tomorrow morning.")
    }

    @Test func typingAndEscapeStopDictationWithoutMergingUndoSteps() async throws {
        let draft = ComposerDraft()
        let recognizer = ManualDictationRecognizer()
        let dictation = Dictation(system: .manual(recognizer))
        let (window, input) = try await hostComposer(draft: draft, dictation: dictation)
        defer { window.close() }
        dictation.toggle()
        try await waitUntil("dictation listens") { dictation.phase == .listening }
        recognizer.send("Hello there", isFinal: false)
        #expect(draft.text.isEmpty)

        input.keyDown(with: try key("!", code: 18, in: window))
        #expect(!dictation.isSessionActive)
        #expect(recognizer.isCancelled)
        #expect(input.string == "Hello there!")
        #expect(draft.text == input.string)
        let undo = try #require(input.undoManager)
        undo.undo()
        #expect(input.string == "Hello there", "The typed key is its own undo step")
        undo.undo()
        #expect(input.string.isEmpty)

        dictation.toggle()
        try await waitUntil("dictation listens again") { dictation.phase == .listening }
        recognizer.send("Keep these words", isFinal: false)
        input.keyDown(with: try key("\u{1b}", code: 53, in: window))
        try await waitUntil("Escape stops dictation") { !dictation.isSessionActive }
        #expect(input.string == "Keep these words")
        #expect(draft.text == input.string)

        dictation.toggle()
        try await waitUntil("dictation listens a third time") { dictation.phase == .listening }
        recognizer.send("Gone", isFinal: false)
        draft.text = "Replaced elsewhere"
        try await waitUntil("an outside draft change ends the session") { !dictation.isSessionActive }
        #expect(input.string == "Replaced elsewhere")
        #expect(draft.text == "Replaced elsewhere")
    }

    @Test func switchingDraftsKeepsTheTextViewAndLeavesEachDraftItsOwnWordsAndUndo() async throws {
        let first = ComposerDraft()
        let second = ComposerDraft()
        let secondText = "One\nTwo\nThree\nFour\nSecond channel draft"
        second.text = secondText
        let recognizer = ManualDictationRecognizer()
        let dictation = Dictation(system: .manual(recognizer))
        let shown = ShownDraft(first)
        let host = NSHostingView(rootView: ComposerSwitchTestHost(shown: shown, dictation: dictation))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 140)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await waitUntil("the composer mounts", in: host) { composerInput(in: host) != nil }
        let input = try #require(composerInput(in: host))
        let clip = try #require(input.enclosingScrollView?.contentView)
        #expect(window.makeFirstResponder(input))
        await dictation.refresh()

        input.insertText("Typed here", replacementRange: input.selectedRange())
        #expect(first.text == "Typed here")
        dictation.toggle()
        try await waitUntil("dictation listens") { dictation.phase == .listening }
        recognizer.send("and spoken", isFinal: false)
        #expect(input.string == "Typed here and spoken")

        shown.draft = second
        try await waitUntil("the switch commits dictation") { !dictation.isSessionActive }
        #expect(composerInput(in: host) === input, "The switch keeps the text view")
        #expect(first.text == "Typed here and spoken", "Spoken words stay with the draft they were spoken into")
        #expect(second.text == secondText)
        #expect(input.string == secondText)
        #expect(color(of: input, at: 0) == .textColor)
        #expect(input.selectedRange() == NSRange(location: secondText.utf16.count, length: 0), "The caret starts at the end")
        #expect(input.undoManager?.canUndo == false, "Undo never reaches into another draft")
        try await waitUntil("the composer grows to three lines", in: host) { clip.frame.height > 80 }
        #expect(abs(clip.bounds.maxY - input.frame.maxY) < 1, "The caret's last line is in view")

        input.insertText("!", replacementRange: input.selectedRange())
        #expect(second.text == secondText + "!")
        #expect(first.text == "Typed here and spoken")

        shown.draft = first
        try await waitUntil("the first draft returns", in: host) { input.string == first.text }
        #expect(composerInput(in: host) === input)
        #expect(input.selectedRange() == NSRange(location: 21, length: 0))
        #expect(input.undoManager?.canUndo == false)
        try await waitUntil("the composer shrinks to one line", in: host) { clip.frame.height < 50 }
        #expect(clip.bounds.minY == 0, "A one-line draft isn't left scrolled")
        #expect(second.text == secondText + "!")
    }

    @Test func dictateAndAttachTakeClicksAcrossTheirWholeCircleNotJustTheGlyph() async throws {
        let dictation = Dictation(system: .scripted())
        await dictation.refresh()
        var dictates = 0, attaches = 0
        let size: CGFloat = 68
        let view = NSHostingView(rootView: HStack(spacing: 0) {
            DictateButton(dictation: dictation) { dictates += 1 }.frame(width: size, height: size)
            AttachImagesButton { attaches += 1 }.frame(width: size, height: size)
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size * 2, height: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        defer { window.close() }
        func click(_ point: NSPoint) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
        }
        try await waitUntil("both buttons take a click at their center", in: view) {
            if dictates == 0 { try click(NSPoint(x: size / 2, y: size / 2)) }
            if attaches == 0 { try click(NSPoint(x: size * 1.5, y: size / 2)) }
            return dictates == 1 && attaches == 1
        }
        dictates = 0
        attaches = 0
        let edges = [CGPoint(x: -12, y: 0), CGPoint(x: 0, y: 11), CGPoint(x: -8, y: -9), CGPoint(x: 9, y: 9)]
        for offset in edges + [CGPoint(x: -20, y: -20)] {
            for centerX in [size / 2, size * 1.5] {
                try click(NSPoint(x: centerX + offset.x, y: size / 2 + offset.y))
            }
        }
        #expect(dictates == edges.count)
        #expect(attaches == edges.count)
    }

    /// Whether SpeechAnalyzer's on-device English dictation model is installed. A failed inventory query
    /// throws rather than reading as a missing model.
    static func hasEnglishDictationModel() async throws -> Bool {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US"))
        else { return false }
        return try await AssetInventory.assetInstallationRequest(
            supporting: [DictationRecognizer.transcriber(for: locale)]) == nil
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOY_BOX_REAL_DICTATION_TESTS"] == "1",
                   "Opt in with TOY_BOX_REAL_DICTATION_TESTS=1 and an installed English dictation model"))
    func theRealTranscriberHearsARecordingThroughTheAudioSourceProtocol() async throws {
        guard try await Self.hasEnglishDictationModel() else {
            Issue.record("The on-device English dictation model is required for this test")
            return
        }
        let audio = try await speechFixture("Can you tighten the sidebar spacing? [[slnc 1500]] And check the header on the settings page.")
        defer { remove(audio) }
        let log = RecognizerLog()
        var stopsAfter: TimeInterval?
        var viewShowsUndraftedWords: () -> Bool = { false }
        var system = DictationSystem.live
        system.announce = { _ in }
        system.hasMicrophone = { true }
        system.microphoneAccess = { .granted }
        // Stops are explicit and finalizing always completes, so a busy machine can't end a session
        // between phrases or cut off its final words. The suite's time limit bounds both.
        system.silenceTimeout = .seconds(3_600)
        system.finalizeTimeout = .seconds(3_600)
        system.makeSource = { FileDictationSource(url: audio, stopsAfter: stopsAfter) }
        system.makeRecognizer = { locale, context, source in
            let recorder = RecordingRecognizer(
                DictationRecognizer(locale: locale, contextualStrings: context, source: source),
                viewShowsUndraftedWords: { viewShowsUndraftedWords() }
            )
            log.recognizers.append(recorder)
            return recorder
        }
        let draft = ComposerDraft()
        let dictation = Dictation(system: system)
        let (window, input) = try await hostComposer(draft: draft, dictation: dictation)
        defer { window.close() }
        viewShowsUndraftedWords = { input.string != draft.text }

        // A full recording: tentative words show first, and phrases finalize at the pause.
        dictation.contextualStrings = ["Lead", "Everyone"]
        dictation.toggle()
        try await waitUntil("the transcriber hears the second phrase") {
            log.heard("settings", in: 0)
        }
        #expect(await dictation.stop())
        let full = log.recognizers[0]
        #expect(full.results.contains { !$0.isFinal }, "The transcriber reports tentative words")
        #expect(full.results.filter(\.isFinal).count >= 2, "Phrases finalize at the pause")
        #expect(full.results.contains { !$0.isFinal && $0.viewShowsUndraftedWords },
                "Tentative words show in the composer before the draft")
        let heard = draft.text.lowercased()
        for word in ["tighten", "sidebar", "header", "settings"] {
            #expect(heard.contains(word), "Heard \(draft.text)")
        }
        #expect(input.string == draft.text)

        // Stopped mid-phrase for Send: the final pass confirms the words before they're committed.
        // Clearing through the view keeps the view and draft in step without waiting for SwiftUI.
        input.selectAll(nil)
        input.delete(nil)
        #expect(draft.text.isEmpty)
        stopsAfter = 1.6
        dictation.toggle()
        try await waitUntil("the transcriber hears the clipped phrase") { log.heard("tighten", in: 1) }
        #expect(await dictation.stop(.send))
        #expect(log.recognizers.count == 2)
        let finals = log.recognizers[1].results.filter(\.isFinal).map(\.text)
        #expect(!finals.isEmpty)
        let committed = finals.reduce("") { DictationTranscript.join($0, $1) }
        #expect(draft.text == committed, "Only finalized words reach the draft: \(draft.text) vs \(committed)")
        #expect(draft.text.lowercased().contains("tighten"))
    }

    /// An emptied inbox's Next sits above the channel's reply, so Return goes on to the next channel
    /// only while the reply isn't focused, and sends what you're writing while it is.
    @Test func inboxNextTakesReturnOnlyWhileTheReplyUnderItIsntFocused() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "tbm-inbox-next-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        // No catalog lists the server, so the outbox keeps the reply without posting it. The store
        // holds its outbox weakly.
        let outbox = ChannelOutbox(folder: folder)
        let store = ChannelStore(id: "test", api: try ChannelAPI(serverURL: "http://127.0.0.1:3210"))
        store.outbox = outbox
        let draft = ComposerDraft()
        let presses = InboxPresses()
        let host = NSHostingView(rootView: InboxCaughtUpTestHost(
            session: ChannelComposerSession(store: store, draft: draft) { true }, presses: presses))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        let window = KeyWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // SwiftUI handles keys only for an ordered-in window, so keep it out of sight.
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        defer {
            window.makeFirstResponder(nil)
            window.orderOut(nil)
            window.close()
        }
        try await waitUntil("the reply mounts", in: host) { replyField(in: host) != nil }
        let field = try #require(replyField(in: host))
        // As AppKit delivers a key, offering it as a shortcut before the focused view types it.
        func pressReturn() throws {
            let event = try key("\r", code: 36, in: window)
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }

        #expect(window.makeFirstResponder(host))
        try pressReturn()
        try await waitUntil("Return takes Next", in: host) { presses.next == 1 }

        draft.text = "On it"
        try await waitUntil("the reply shows the draft", in: host) { field.stringValue == "On it" }
        #expect(window.makeFirstResponder(field))
        try await waitUntil("the reply has the focus", in: host) { presses.engaged > 0 }
        try pressReturn()
        try await waitUntil("Return sends the reply or takes Next", in: host) { draft.text.isEmpty || presses.next > 1 }
        #expect(presses.next == 1, "Return with the reply focused only sends it")
        #expect(store.sending.map(\.text) == ["On it"])
    }

    /// A row's inbox popover closes as the outbox takes its reply, before the save, so it lands in
    /// the same update that shows the reply sending.
    @Test func anInboxPopoverTakesItsReplyAsTheOutboxTakesItBeforeTheSave() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "tbm-inbox-takes-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let outbox = ChannelOutbox(folder: folder)
        let store = ChannelStore(id: "test", api: try ChannelAPI(serverURL: "http://127.0.0.1:3210"))
        store.outbox = outbox
        let draft = ComposerDraft()
        let presses = InboxPresses()
        let window = try await returnInInboxReply("On it", draft: draft, store: store, presses: presses) {
            presses.taken.append("\(draft.text), \(store.sending.count) queued")
            return true
        }
        defer { close(window) }
        try await waitUntil("the reply is saved", in: window.contentView) { draft.text.isEmpty }
        #expect(presses.taken == ["On it, 0 queued"])
        #expect(store.sending.map(\.text) == ["On it"])
    }

    /// Once a row's popover has closed, as a choice closes it, a Return already on its way sends
    /// nothing and leaves the draft as it was.
    @Test func aClosedInboxPopoversReplySendsNothingAndKeepsTheDraft() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "tbm-inbox-closed-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let outbox = ChannelOutbox(folder: folder)
        let store = ChannelStore(id: "test", api: try ChannelAPI(serverURL: "http://127.0.0.1:3210"))
        store.outbox = outbox
        let draft = ComposerDraft()
        let presses = InboxPresses()
        let window = try await returnInInboxReply("And this", draft: draft, store: store, presses: presses) {
            presses.taken.append(draft.text)
            return false
        }
        defer { close(window) }
        try await waitUntil("the closed popover is asked", in: window.contentView) { !presses.taken.isEmpty }
        #expect(store.sending.isEmpty)
        #expect(draft.text == "And this" && !draft.isSubmitting)
    }

    /// Mounts the inbox's reply in a key window with `words` in its draft, and presses Return as
    /// soon as the reply has the focus, since a parallel test's text field can take it back.
    private func returnInInboxReply(_ words: String, draft: ComposerDraft, store: ChannelStore,
                                    presses: InboxPresses, sent: @escaping () -> Bool) async throws -> KeyWindow {
        let host = NSHostingView(rootView: InboxCaughtUpTestHost(
            session: ChannelComposerSession(store: store, draft: draft) { true }, presses: presses, sent: sent))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        let window = KeyWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        draft.text = words
        try await waitUntil("the reply shows the draft", in: host) { replyField(in: host)?.stringValue == words }
        let field = try #require(replyField(in: host))
        #expect(window.makeFirstResponder(field))
        try await waitUntil("the reply has the focus", in: host) { presses.engaged > 0 }
        let event = try key("\r", code: 36, in: window)
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        return window
    }

    private func close(_ window: NSWindow) {
        window.makeFirstResponder(nil)
        window.orderOut(nil)
        window.close()
    }

    private func replyField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for child in view.subviews {
            if let field = replyField(in: child) { return field }
        }
        return nil
    }

    private func composerInput(in view: NSView) -> ComposerTextView? {
        if let input = view as? ComposerTextView { return input }
        for child in view.subviews {
            if let input = composerInput(in: child) { return input }
        }
        return nil
    }

    private struct ComposerInputTestHost: View {
        @Bindable var draft: ComposerDraft
        var dictation: Dictation? = nil
        var startsAtEnd = false
        @ViewState private var height: CGFloat = 44
        @ViewState private var dragging = false
        private let focusRequest = UUID()

        var body: some View {
            NativeComposerInput(
                text: $draft.text, document: ObjectIdentifier(draft), height: $height,
                dragging: $dragging, fontSize: 14, focusRequest: focusRequest, agents: [.lead(id: "lead")],
                onSend: {}, onFiles: { _ in }, onImage: { _ in }, onError: { _ in },
                agentManagement: .disabled, dictation: dictation,
                startsAtEnd: startsAtEnd
            )
            .frame(height: height)
        }
    }

    /// An emptied channel on the Inbox page: Next above the channel's reply, sharing its focus as
    /// `ChannelInbox` does.
    private struct InboxCaughtUpTestHost: View {
        let session: ChannelComposerSession
        let presses: InboxPresses
        var sent: () -> Bool = { true }
        @FocusState private var replying: Bool

        var body: some View {
            VStack(spacing: 12) {
                ChannelInboxCaughtUp(next: .init(channel: "Launch notes") { presses.next += 1 }, replying: $replying)
                ChannelInboxReply(session: session, prompt: "Message the team", isFocused: $replying,
                                  engaged: { presses.engaged += 1 }, sent: sent)
            }
            .padding()
        }
    }

    /// Counts as key without taking the focus from the person's own windows.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    /// Like a window switching channels, one composer that the shown draft passes through.
    private struct ComposerSwitchTestHost: View {
        let shown: ShownDraft
        let dictation: Dictation

        var body: some View { ComposerInputTestHost(draft: shown.draft, dictation: dictation) }
    }


    private func hostImageStrip(draft: ComposerDraft, width: CGFloat)
        -> (view: NSView, window: NSWindow, scrollViews: [NSScrollView]) {
        let view = NSHostingView(rootView: ComposerImageStrip(draft: draft)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        return (view, window, descendants(view).compactMap { $0 as? NSScrollView })
    }

    private func hostComposer(draft: ComposerDraft, dictation: Dictation) async throws
        -> (window: NSWindow, input: ComposerTextView) {
        let host = NSHostingView(rootView: ComposerInputTestHost(draft: draft, dictation: dictation))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 140)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        try await waitUntil("the composer mounts", in: host) { composerInput(in: host) != nil }
        let input = try #require(composerInput(in: host))
        #expect(window.makeFirstResponder(input))
        await dictation.refresh()
        return (window, input)
    }

    private func color(of input: NSTextView, at location: Int) -> NSColor? {
        input.textStorage?.attribute(.foregroundColor, at: location, effectiveRange: nil) as? NSColor
    }

    private func key(_ characters: String, code: UInt16, in window: NSWindow,
                     modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    private func speechFixture(_ text: String) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tbm-dictation-\(UUID()).aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", url.path, text]
        // Waiting without blocking keeps the main actor free for other suites while `say` renders.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            say.terminationHandler = { _ in continuation.resume() }
            do { try say.run() } catch { continuation.resume(throwing: error) }
        }
        try #require(say.terminationStatus == 0)
        return url
    }

    private func sampleImage() throws -> ComposerAttachment {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32
        ))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        return .init(name: "Sample.png", mimeType: "image/png", data: png)
    }

    private func finishLoading(_ draft: ComposerDraft) async throws {
        try await waitUntil("the images finish loading") { !draft.isLoadingAttachments }
    }

    private func remove(_ url: URL) {
        do { try FileManager.default.removeItem(at: url) }
        catch { Issue.record("Composer test cleanup failed: \(error.localizedDescription)") }
    }
}

/// A window that counts as key, so typed keys reach the focused view while it stays out of sight.
private final class BookmarksKeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

/// The draft a test window shows, which changes like the selected channel.
@MainActor @Observable private final class ShownDraft {
    var draft: ComposerDraft
    init(_ draft: ComposerDraft) { self.draft = draft }
}

private extension DictationSystem {
    static func manual(_ recognizer: ManualDictationRecognizer) -> DictationSystem {
        var system = DictationSystem.scripted()
        system.makeRecognizer = { _, _, _ in recognizer }
        return system
    }
}

/// Delivers results when the test says so, and its final words when dictation stops.
@MainActor private final class ManualDictationRecognizer: DictationRecognizing {
    var finalWords: [(String, Bool)] = []
    private(set) var isCancelled = false
    private var onResult: (@MainActor (String, Bool) -> Void)?

    func start(onListening: @escaping @MainActor () -> Void,
               onResult: @escaping @MainActor (String, Bool) -> Void,
               onLevel: @escaping @MainActor @Sendable (Double) -> Void,
               onInterruption: @escaping @MainActor @Sendable () -> Void,
               onFailure: @escaping @MainActor (any Error) -> Void) async throws {
        isCancelled = false
        finalWords = []
        self.onResult = onResult
        onListening()
    }

    func send(_ text: String, isFinal: Bool) { onResult?(text, isFinal) }

    func finish() async throws {
        if isCancelled { throw CancellationError() }
        for (text, isFinal) in finalWords { onResult?(text, isFinal) }
    }

    func cancel() { isCancelled = true }
}

/// Wraps the real recognizer and records every result it reports, with whether the composer was
/// showing words the draft didn't have yet once the model had handled it.
@MainActor @Observable private final class RecordingRecognizer: DictationRecognizing {
    @ObservationIgnored private let inner: any DictationRecognizing
    @ObservationIgnored private let viewShowsUndraftedWords: () -> Bool
    private(set) var results: [(text: String, isFinal: Bool, viewShowsUndraftedWords: Bool)] = []

    init(_ inner: any DictationRecognizing, viewShowsUndraftedWords: @escaping () -> Bool) {
        self.inner = inner
        self.viewShowsUndraftedWords = viewShowsUndraftedWords
    }

    func start(onListening: @escaping @MainActor () -> Void,
               onResult: @escaping @MainActor (String, Bool) -> Void,
               onLevel: @escaping @MainActor @Sendable (Double) -> Void,
               onInterruption: @escaping @MainActor @Sendable () -> Void,
               onFailure: @escaping @MainActor (any Error) -> Void) async throws {
        try await inner.start(onListening: onListening, onResult: { [weak self] text, isFinal in
            onResult(text, isFinal)
            guard let self else { return }
            results.append((text, isFinal, viewShowsUndraftedWords()))
        }, onLevel: onLevel, onInterruption: onInterruption, onFailure: onFailure)
    }

    func finish() async throws { try await inner.finish() }
    func cancel() { inner.cancel() }
}

/// Every recognizer a session made, observable so tests can wait for what each one heard.
@MainActor @Observable private final class RecognizerLog {
    var recognizers: [RecordingRecognizer] = []

    func heard(_ word: String, in session: Int) -> Bool {
        recognizers.indices.contains(session)
            && recognizers[session].results.contains { $0.text.localizedCaseInsensitiveContains(word) }
    }
}

/// What the inbox test's Next and reply were asked to do, observable so it can wait for each.
@MainActor @Observable private final class InboxPresses {
    var next = 0
    var engaged = 0
    /// What the reply's host saw each time the reply asked it to take the words.
    var taken: [String] = []
}
