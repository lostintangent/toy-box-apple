import ToyBoxClient
import Observation
import OSLog
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ComposerCompletionKey {
    case previous, next, accept, dismiss
}

struct ComposerReaderFocus {
    private(set) var isCovered = false
    private var restoresFocus = false

    mutating func cover(ownsFocus: Bool) {
        guard !isCovered else { return }
        isCovered = true
        restoresFocus = ownsFocus
    }

    mutating func uncover(canRestoreFocus: Bool) -> Bool {
        let restore = isCovered && restoresFocus && canRestoreFocus
        self = Self()
        return restore
    }

    mutating func cancelRestoration() { restoresFocus = false }
}

@MainActor @Observable
final class ComposerEditor {
    var selection = NSRange(location: 0, length: 0)
    private(set) var hasMarkedText = false
    private(set) var isFocused = false
    private var readerFocus = ComposerReaderFocus()
    var isReaderCovered: Bool { readerFocus.isCovered }
    @ObservationIgnored private var pendingFocus = false
    @ObservationIgnored weak var textView: ComposerTextView?

    func focus() {
        guard !isReaderCovered else { return }
        pendingFocus = true
        applyPendingFocus()
    }

    func resign() {
        pendingFocus = false
        textView?.resignFirstResponder()
    }

    fileprivate func applyPendingFocus() {
        guard pendingFocus, !isReaderCovered, let textView, textView.window != nil else { return }
        if textView.becomeFirstResponder() { pendingFocus = false }
    }

    func setReaderCovered(_ covered: Bool, canRestoreFocus: Bool) {
        if covered {
            pendingFocus = false
            readerFocus.cover(ownsFocus: textView?.isFirstResponder == true)
            textView?.resignFirstResponder()
            if let textView { update(from: textView) }
            textView?.isEditable = false
        } else {
            let restore = readerFocus.uncover(canRestoreFocus: canRestoreFocus)
            textView?.isEditable = true
            if restore { focus() }
        }
    }

    func cancelReaderFocusRestoration() {
        readerFocus.cancelRestoration()
        pendingFocus = false
    }

    @discardableResult
    func replace(_ range: NSRange, with text: String) -> Bool {
        guard let textView, textView.markedTextRange == nil,
              range.location >= 0, range.length >= 0,
              range.location <= textView.text.utf16.count,
              range.length <= textView.text.utf16.count - range.location else { return false }
        textView.selectedRange = range
        textView.insertText(text)
        return true
    }

    fileprivate func update(from textView: UITextView) {
        selection = textView.selectedRange
        hasMarkedText = textView.markedTextRange != nil
        isFocused = textView.isFirstResponder
    }
}

struct NativeComposerInput: UIViewRepresentable {
    static let textInsets = UIEdgeInsets(top: 14, left: 16, bottom: 0, right: 16)

    @Binding var text: String
    let editor: ComposerEditor
    var completionIsVisible = false
    var onSend: () -> Void
    var onCompletionKey: (ComposerCompletionKey) -> Bool
    var onPasteImages: ([NSItemProvider]) -> Void
    var onEscape: (() -> Void)? = nil
    var dictation: Dictation? = nil
    var insets = Self.textInsets

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> ComposerField {
        let field = ComposerField(insets: insets)
        let view = field.textView
        view.returnKeyType = .default
        view.accessibilityLabel = "Message"
        view.delegate = context.coordinator
        view.text = text
        configure(view, coordinator: context.coordinator)
        context.coordinator.lastModelText = text
        view.selectedRange = editor.selection.clamped(to: view.text.utf16.count)
        return field
    }

    func updateUIView(_ field: ComposerField, context: Context) {
        let view = field.textView
        if context.coordinator.parent.editor !== editor {
            context.coordinator.parent.dictation?.commitNow()
            view.unmarkText()
            context.coordinator.textViewDidChange(view)
            context.coordinator.parent.editor.cancelReaderFocusRestoration()
            context.coordinator.parent.editor.textView = nil
            view.undoManager?.removeAllActions()
            view.text = text
            view.selectedRange = editor.selection.clamped(to: view.text.utf16.count)
        }
        context.coordinator.parent = self
        configure(view, coordinator: context.coordinator)
        guard view.markedTextRange == nil else { return }
        if context.coordinator.dictationSession != nil {
            if text == context.coordinator.lastModelText { return }
            context.coordinator.abandonDictation()
        }
        if view.text != text {
            view.text = text
            view.invalidateIntrinsicContentSize()
        }
        let selection = editor.selection.clamped(to: view.text.utf16.count)
        if view.selectedRange != selection { view.selectedRange = selection }
        context.coordinator.lastModelText = text
    }

    static func dismantleUIView(_ field: ComposerField, coordinator: Coordinator) {
        coordinator.parent.dictation?.commitNow()
        if coordinator.parent.editor.textView === field.textView {
            coordinator.parent.editor.cancelReaderFocusRestoration()
            coordinator.parent.editor.textView = nil
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerField,
                      context: Context) -> CGSize? {
        uiView.composerSizeThatFits(proposal)
    }

    private func configure(_ view: ComposerTextView, coordinator: Coordinator) {
        coordinator.input = view
        view.coordinator = coordinator
        editor.textView = view
        dictation?.target = coordinator
        view.isEditable = !editor.isReaderCovered
        view.completionIsVisible = completionIsVisible
        view.onSend = onSend
        view.onCompletionKey = onCompletionKey
        view.onPasteImages = onPasteImages
        view.onEscape = onEscape
        editor.applyPendingFocus()
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        private static let logger = Logger(subsystem: "dev.toybox.mobile", category: "Dictation")
        var parent: NativeComposerInput
        weak var input: ComposerTextView?
        var lastModelText = ""
        var dictationSession: DictationSession?
        var isApplyingDictation = false

        struct DictationSession {
            let base: String
            let replaced: NSRange
            let attributes: [NSAttributedString.Key: Any]
            var span: NSRange
            var undoEdit: DictationUndoEdit?

            var anchor: DictationAnchor { DictationAnchor(base: base, replaced: replaced) }
        }

        final class DictationUndoEdit {
            var range: NSRange
            let replacement: NSAttributedString
            let selection: NSRange

            init(range: NSRange, replacement: NSAttributedString, selection: NSRange) {
                self.range = range
                self.replacement = replacement
                self.selection = selection
            }
        }

        init(parent: NativeComposerInput) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingDictation else { return }
            parent.editor.update(from: textView)
            lastModelText = textView.text
            parent.text = textView.text
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            parent.editor.update(from: textView)
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.editor.update(from: textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            parent.editor.update(from: textView)
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange,
                      replacementText text: String) -> Bool {
            commitDictationBeforeEdit()
            return true
        }
    }
}

/// A composer's words without its editor, laid out and scrolled by the same text view, so focusing
/// the composer in its place moves none of them.
struct ComposerRestingText: UIViewRepresentable {
    let text: String
    let selection: NSRange
    var insets = NativeComposerInput.textInsets

    func makeUIView(context: Context) -> ComposerField {
        let field = ComposerField(insets: insets)
        field.isUserInteractionEnabled = false
        let view = field.textView
        view.isEditable = false
        view.restsOnSelection = true
        // Whatever shows it, like the inbox card's Reply button, speaks for it.
        view.isAccessibilityElement = false
        return field
    }

    func updateUIView(_ field: ComposerField, context: Context) {
        let view = field.textView
        let selection = selection.clamped(to: text.utf16.count)
        guard view.text != text || view.selectedRange != selection else { return }
        if view.text != text {
            view.text = text
            view.invalidateIntrinsicContentSize()
        }
        view.selectedRange = selection
        view.setNeedsLayout()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerField,
                      context: Context) -> CGSize? {
        uiView.composerSizeThatFits(proposal)
    }
}

extension NativeComposerInput.Coordinator: DictationTextTarget {
    var isInKeyWindow: Bool { input?.window?.isKeyWindow == true }

    func beginDictation() -> Bool {
        guard let input, input.window != nil, input.isEditable,
              !parent.editor.isReaderCovered,
              input.isFirstResponder || input.becomeFirstResponder() else { return false }
        input.unmarkText()
        anchorDictation()
        return dictationSession != nil
    }

    func anchorDictation() {
        guard let input, dictationSession == nil else { return }
        let range = input.selectedRange
        guard nativeRange(in: input, for: range) != nil else {
            Self.logger.error("Dictation could not anchor because the native selection is outside the draft.")
            return
        }
        var attributes = input.typingAttributes
        attributes[.foregroundColor] = UIColor.label
        dictationSession = .init(base: input.text, replaced: range, attributes: attributes, span: range)
    }

    func showDictation(_ transcript: DictationTranscript) {
        guard let input, var session = dictationSession else { return }
        var tentative = session.attributes
        tentative[.foregroundColor] = UIColor.secondaryLabel
        let (display, caret) = session.anchor.display(transcript, attributes: session.attributes, tentative: tentative)
        let selection = input.selectedRange
        let old = session.span
        isApplyingDictation = true
        guard replaceDictationDisplay(in: input, range: old, with: display) else {
            recoverDictation(session, finalized: transcript.visible)
            return
        }
        session.span = NSRange(location: old.location, length: display.length)
        updateDictationUndo(&session, hasWords: !transcript.isEmpty)
        dictationSession = session
        input.selectedRange = DictationAnchor.selection(
            selection, replacing: old, with: session.span,
            caret: NSRange(location: old.location + caret.location, length: caret.length)
        )
        input.typingAttributes = session.attributes
        isApplyingDictation = false
        let model = session.anchor.draft(with: transcript.finalized)
        lastModelText = model
        if parent.text != model { parent.text = model }
        parent.editor.update(from: input)
        input.invalidateIntrinsicContentSize()
        input.scrollRangeToVisible(input.selectedRange)
    }

    func endDictation(_ finalized: String) {
        guard var session = dictationSession else { return }
        dictationSession = nil
        guard let input else {
            parent.text = session.anchor.draft(with: finalized)
            return
        }
        let selection = input.selectedRange
        let oldSpan = session.span
        let (leading, trailing) = session.anchor.padding(for: finalized)
        let words = finalized.isEmpty ? session.anchor.replacedText : leading + finalized + trailing
        isApplyingDictation = true
        guard replaceDictationDisplay(
            in: input, range: session.span,
            with: NSAttributedString(string: words, attributes: session.attributes)
        ) else {
            recoverDictation(session, finalized: finalized)
            return
        }
        input.typingAttributes = session.attributes
        session.span = NSRange(location: session.replaced.location, length: words.utf16.count)
        if finalized.isEmpty, let edit = session.undoEdit {
            input.undoManager?.removeAllActions(withTarget: edit)
        } else {
            updateDictationUndo(&session, hasWords: !finalized.isEmpty)
        }
        input.selectedRange = DictationAnchor.selection(
            selection, replacing: oldSpan, with: session.span,
            caret: finalized.isEmpty ? session.replaced
                : NSRange(location: session.replaced.location + words.utf16.count - trailing.utf16.count, length: 0)
        )
        isApplyingDictation = false
        lastModelText = input.text
        parent.text = input.text
        parent.editor.update(from: input)
        input.invalidateIntrinsicContentSize()
    }

    private func updateDictationUndo(_ session: inout DictationSession, hasWords: Bool) {
        if let edit = session.undoEdit {
            edit.range = session.span
        } else if hasWords {
            let edit = DictationUndoEdit(
                range: session.span,
                replacement: NSAttributedString(string: session.anchor.replacedText, attributes: session.attributes),
                selection: session.replaced
            )
            session.undoEdit = edit
            registerDictationUndo(edit)
        }
    }

    private func registerDictationUndo(_ edit: DictationUndoEdit) {
        guard let undo = input?.undoManager else {
            Self.logger.error("Dictation could not register its native undo operation.")
            return
        }
        let ownsGroup = undo.groupingLevel == 0 && !undo.groupsByEvent
        if ownsGroup { undo.beginUndoGrouping() }
        defer { if ownsGroup { undo.endUndoGrouping() } }
        // Keep the action's range alive without retaining the coordinator or text view.
        undo.registerUndo(withTarget: edit) { [weak self, edit] _ in
            self?.applyDictationUndo(edit)
        }
        undo.setActionName("Dictation")
    }

    private func applyDictationUndo(_ edit: DictationUndoEdit) {
        guard let input else {
            Self.logger.error("Dictation undo no longer has a native text view.")
            return
        }
        dictationSession = nil
        isApplyingDictation = true
        defer { isApplyingDictation = false }
        parent.dictation?.commitNow()
        guard nativeRange(in: input, for: edit.range) != nil else {
            Self.logger.error("Dictation undo lost its native text range. Keeping the current draft.")
            lastModelText = input.text
            parent.text = input.text
            parent.editor.update(from: input)
            return
        }
        let inverseText = NSMutableAttributedString(
            attributedString: input.attributedText.attributedSubstring(from: edit.range)
        )
        inverseText.addAttribute(.foregroundColor, value: UIColor.label,
                                 range: NSRange(location: 0, length: inverseText.length))
        let inverse = DictationUndoEdit(
            range: NSRange(location: edit.range.location, length: edit.replacement.length),
            replacement: inverseText,
            selection: input.selectedRange
        )
        guard replaceDictationDisplay(in: input, range: edit.range, with: edit.replacement) else {
            Self.logger.error("Dictation undo could not replace its validated native text range.")
            return
        }
        input.selectedRange = edit.selection.clamped(to: input.text.utf16.count)
        registerDictationUndo(inverse)
        lastModelText = input.text
        parent.text = input.text
        parent.editor.update(from: input)
        input.invalidateIntrinsicContentSize()
    }

    func commitDictationBeforeEdit() {
        guard dictationSession != nil, !isApplyingDictation else { return }
        parent.dictation?.commitNow()
    }

    func abandonDictation() {
        guard let input, let session = dictationSession else { return }
        dictationSession = nil
        isApplyingDictation = true
        if !replaceDictationDisplay(
            in: input, range: session.span,
            with: NSAttributedString(string: session.anchor.replacedText, attributes: session.attributes)
        ) {
            Self.logger.error("Dictation lost its native range while applying a replacement draft. Keeping the replacement draft.")
        }
        input.typingAttributes = session.attributes
        isApplyingDictation = false
        parent.dictation?.commitNow()
    }

    private func replaceDictationDisplay(
        in input: ComposerTextView, range: NSRange, with replacement: NSAttributedString
    ) -> Bool {
        guard let nativeRange = nativeRange(in: input, for: range) else { return false }
        let undo = input.undoManager
        undo?.disableUndoRegistration()
        defer { undo?.enableUndoRegistration() }
        input.replace(nativeRange, withAttributedText: replacement)
        return true
    }

    private func nativeRange(in input: UITextView, for range: NSRange) -> UITextRange? {
        let length = input.text.utf16.count
        guard range.location >= 0, range.length >= 0,
              range.location <= length, range.length <= length - range.location,
              let start = input.position(from: input.beginningOfDocument, offset: range.location),
              let end = input.position(from: start, offset: range.length) else { return nil }
        return input.textRange(from: start, to: end)
    }

    private func recoverDictation(_ session: DictationSession, finalized: String) {
        Self.logger.error("Dictation lost its native text range. Preserving recognized words through the draft.")
        dictationSession = nil
        isApplyingDictation = true
        defer { isApplyingDictation = false }
        parent.dictation?.commitNow()
        let recovered = session.anchor.draft(with: finalized)
        lastModelText = recovered
        parent.text = recovered
        if let input {
            let selection = input.selectedRange
            input.typingAttributes = session.attributes
            input.text = recovered
            input.selectedRange = selection.clamped(to: recovered.utf16.count)
            parent.editor.update(from: input)
            input.invalidateIntrinsicContentSize()
        }
    }
}

/// A composer's text view below a margin that stays put while its lines scroll, so a composer
/// scrolled past its height shows whole lines, never part of the one above in its margin.
final class ComposerField: UIView {
    let textView: ComposerTextView

    init(insets: UIEdgeInsets) {
        textView = ComposerTextView(insets: UIEdgeInsets(top: 0, left: insets.left,
                                                         bottom: insets.bottom, right: insets.right))
        textView.margin = insets.top
        super.init(frame: .zero)
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        textView.frame = bounds.inset(by: UIEdgeInsets(top: min(textView.margin, bounds.height),
                                                       left: 0, bottom: 0, right: 0))
    }

    /// One to three of TextKit's whole lines below the margin, as many as the words and the proposal
    /// allow, so it never stops partway through a line.
    func composerSizeThatFits(_ proposal: ProposedViewSize) -> CGSize? {
        guard let width = proposal.width, width > 0, let lines = textView.lines else { return nil }
        let natural = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let margin = textView.margin
        // Half a point of slack keeps a proposal rounded just under its lines from losing one.
        let available = proposal.height.map { 1 + ($0 - margin - lines.first + 0.5) / lines.pitch } ?? 3
        let fit = lines.height(max(1, min(3, available.rounded(.down))))
        // A measured height rounds up to the pixel, a fraction past the lines it holds.
        return CGSize(width: width, height: margin + (natural < fit + 0.5 ? max(lines.first, natural) : fit))
    }
}

final class ComposerTextView: UITextView {
    weak var coordinator: NativeComposerInput.Coordinator?
    /// The field's space above its lines, which is still the text view's to tap, as its own inset
    /// would be.
    fileprivate(set) var margin: CGFloat = 0
    var completionIsVisible = false
    var onSend: (() -> Void)?
    var onCompletionKey: ((ComposerCompletionKey) -> Bool)?
    var onPasteImages: (([NSItemProvider]) -> Void)?
    var onEscape: (() -> Void)?
    /// Keeps the caret in view at every layout, for a copy no one scrolls, as focusing it would.
    var restsOnSelection = false

    convenience init(insets: UIEdgeInsets) {
        self.init()
        backgroundColor = .clear
        textColor = .label
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        textContainerInset = insets
        textContainer.lineFragmentPadding = 0
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        coordinator?.parent.editor.applyPendingFocus()
    }

    /// Where TextKit sets a font's lines: each `lineHeight + leading` below the one before, though
    /// the first is never shorter than `lineHeight`, as the largest sizes' negative leading would make it.
    struct Lines {
        let first: CGFloat
        let pitch: CGFloat

        init(_ font: UIFont) {
            pitch = font.lineHeight + font.leading
            first = max(font.lineHeight, pitch)
        }

        func height(_ count: CGFloat) -> CGFloat { first + (count - 1) * pitch }

        func line(at y: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
            let bottom = height(max(1, ((y - first) / pitch).rounded(.down) + 2))
            return (bottom <= first ? 0 : bottom - pitch, bottom)
        }
    }

    var lines: Lines? { font.map(Lines.init) }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: UIEdgeInsets(top: -margin, left: 0, bottom: 0, right: 0)).contains(point)
    }

    /// Its field sizes it, so new words resize the field.
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        superview?.invalidateIntrinsicContentSize()
    }

    /// Scrolls once its words run past the height it was laid out at, keeping the caret in view as it
    /// starts. SwiftUI also measures it at widths it never lays it out at, like an HStack's unbounded
    /// probe, where wrapped words fit on one line, so a measurement can't decide this. Only a scrolling
    /// field clips, so the first line's selection handle and tall marks still reach into the margin.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let scrolls = sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
            > bounds.height + 0.5
        let starts = scrolls && !isScrollEnabled
        if scrolls != isScrollEnabled { isScrollEnabled = scrolls }
        if scrolls != clipsToBounds { clipsToBounds = scrolls }
        if starts || restsOnSelection && scrolls { revealSelection() }
    }

    /// Scrolls the least that shows the caret's whole line, writing nothing when it already shows.
    private func revealSelection() {
        guard let start = selectedTextRange?.start, let lines else { return }
        let caret = caretRect(for: start)
        guard caret.midY.isFinite else { return }
        let top = textContainerInset.top
        let line = lines.line(at: caret.midY - top)
        let least = -adjustedContentInset.top
        let most = max(least, contentSize.height + adjustedContentInset.bottom - bounds.height)
        var offset = contentOffset.y
        if top + line.top < offset {
            // Whole pitches, where the end is too, since the largest sizes set the first line taller.
            offset = line.top == 0 ? least : top + (line.top / lines.pitch).rounded(.down) * lines.pitch
        } else if top + line.bottom > offset + bounds.height + 0.5 {
            offset = min(top + line.bottom - bounds.height, most)
        }
        if offset != contentOffset.y { contentOffset.y = offset }
    }

    override func insertText(_ text: String) {
        coordinator?.commitDictationBeforeEdit()
        // Drive scripts and the software Return key insert a newline. Hardware Return is a key command.
        if text == "\n", completionIsVisible, markedTextRange == nil {
            _ = onCompletionKey?(.accept)
            return
        }
        super.insertText(text)
    }

    override func deleteBackward() {
        coordinator?.commitDictationBeforeEdit()
        super.deleteBackward()
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        coordinator?.commitDictationBeforeEdit()
        super.setMarkedText(markedText, selectedRange: selectedRange)
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands = [
            command("\r", action: #selector(hardwareReturn)),
            command("\r", modifiers: .command, action: #selector(sendMessage)),
        ]
        if completionIsVisible {
            commands += [
                command(UIKeyCommand.inputUpArrow, action: #selector(previousCompletion)),
                command(UIKeyCommand.inputDownArrow, action: #selector(nextCompletion)),
                command("\t", action: #selector(acceptCompletion)),
            ]
        }
        if completionIsVisible || onEscape != nil {
            commands.append(command(UIKeyCommand.inputEscape, action: #selector(dismissCompletion)))
        }
        return commands + (super.keyCommands ?? [])
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if [#selector(hardwareReturn), #selector(sendMessage),
            #selector(previousCompletion), #selector(nextCompletion),
            #selector(acceptCompletion), #selector(dismissCompletion)].contains(action) {
            return isEditable && markedTextRange == nil
        }
        if action == #selector(paste(_:)), !attachmentProviders.isEmpty { return isEditable }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let providers = attachmentProviders
        guard isEditable, !providers.isEmpty, let onPasteImages else {
            super.paste(sender)
            return
        }
        onPasteImages(providers)
    }

    private var attachmentProviders: [NSItemProvider] {
        UIPasteboard.general.itemProviders.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
        }
    }

    private func command(_ input: String, modifiers: UIKeyModifierFlags = [],
                         action: Selector) -> UIKeyCommand {
        let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    @objc func hardwareReturn() {
        guard markedTextRange == nil else { return }
        if onCompletionKey?(.accept) == true { return }
        onSend?()
    }

    @objc func sendMessage() {
        guard markedTextRange == nil else { return }
        onSend?()
    }

    @objc private func previousCompletion() { _ = onCompletionKey?(.previous) }
    @objc private func nextCompletion() { _ = onCompletionKey?(.next) }
    @objc private func acceptCompletion() { _ = onCompletionKey?(.accept) }
    @objc private func dismissCompletion() {
        if onCompletionKey?(.dismiss) != true { onEscape?() }
    }
}

private extension NSRange {
    func clamped(to length: Int) -> NSRange {
        let location = min(max(self.location, 0), length)
        return NSRange(location: location, length: min(max(self.length, 0), length - location))
    }
}
