import SwiftUI

/// Draws a message's Markdown. Whoever shows it passes in what Markdown can't know: which `@handle`
/// names someone and in what ink, what Find marks, and where a `file:` link leads. It never runs HTML
/// or scripts and never loads remote content, because a message is text any agent can write.
public struct TranscriptMarkdown: View {
    public let content: String
    /// The message this draws. A view reused for another message starts its code and tables scrolled
    /// to their start.
    public var messageID: AnyHashable?
    public var baseURL: URL?
    /// Each selectable `Text` mounts its own platform text view, which is most of what a long
    /// message costs to scroll into view, so transcript rows turn this on when the pointer first
    /// reaches them.
    public var selectable: Bool
    public var highlight: Highlight?
    public var lineSpacing: CGFloat
    public var textScale: CGFloat
    public var preservesLineBreaks: Bool
    /// Ink for list markers, quotes and a code block's label and Copy Code button.
    public var secondaryInk: Color
    private let copyCode: (String) -> Void
    private let mention: (String) -> Color?
    @Environment(\.openURL) private var openURL
    @Environment(\.transcriptMarkdownFileLinks) private var fileLinks
    /// `mention` takes a lowercased handle and returns its ink, or nil when it names no one.
    public init(content: String, messageID: AnyHashable? = nil, baseURL: URL? = nil,
                selectable: Bool = true, highlight: Highlight? = nil, lineSpacing: CGFloat = 3,
                textScale: CGFloat = 1, preservesLineBreaks: Bool = true, secondaryInk: Color = .secondary,
                copyCode: @escaping (String) -> Void, mention: @escaping (String) -> Color? = { _ in nil }) {
        self.content = content
        self.messageID = messageID
        self.baseURL = baseURL
        self.selectable = selectable
        self.highlight = highlight
        self.lineSpacing = lineSpacing
        self.textScale = textScale
        self.preservesLineBreaks = preservesLineBreaks
        self.secondaryInk = secondaryInk
        self.copyCode = copyCode
        self.mention = mention
    }

    /// Body and code sizes before `textScale`.
    nonisolated public static let bodySize: CGFloat = 14
    nonisolated static let codeSize: CGFloat = 12

    public var body: some View {
        let blocks = MarkdownBlock.parse(content)
        let highlights = highlight.map { TranscriptMarkdownHighlights(blocks: blocks, highlight: $0) }
        Group {
            // Most messages are one paragraph, so they skip the block stack.
            if blocks.count == 1, case .paragraph = blocks[0].kind {
                blockView(blocks[0], highlights: highlights)
            } else {
                // Each paragraph stays its own Text: merging them shifts rows at other text sizes and
                // changes how VoiceOver and selection read them.
                VStack(alignment: .leading, spacing: 10 * textScale) {
                    ForEach(blocks) { block in
                        blockView(block, highlights: highlights)
                            .padding(.top, interBlockPadding(for: block, in: blocks))
                    }
                }
            }
        }
        .font(.system(size: Self.bodySize * textScale))
        .lineSpacing(lineSpacing * textScale)
        .modifier(TranscriptTextSelection(enabled: selectable))
        .environment(\.openURL, OpenURLAction { url in
            if let open = fileLinks?.target(url) {
                open()
                return .handled
            }
            let resolved = url.scheme == nil
                ? baseURL.flatMap { URL(string: url.relativeString, relativeTo: $0)?.absoluteURL } : url
            guard let resolved, ["http", "https", "mailto"].contains(resolved.scheme?.lowercased() ?? "") else {
                return .discarded
            }
            openURL(resolved)
            return .handled
        })
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, highlights: TranscriptMarkdownHighlights?) -> some View {
        switch block.kind {
        case .paragraph(let text):
            inline(inlineText(text), fragment: .init(block: block.id), highlights: highlights)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            let size: CGFloat = level == 1 ? 23 : level == 2 ? 19 : 16
            let heading = inline(inlineText(text), size: size, fragment: .init(block: block.id),
                                 highlights: highlights)
                .font(.system(size: size * textScale, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if level <= 2 {
                VStack(alignment: .leading, spacing: 8 * textScale) {
                    heading
                    Divider().accessibilityHidden(true)
                }
            } else {
                heading
            }
        case .listItem(let marker, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(highlights?.applying(to: AttributedString(marker), fragment: .init(block: block.id))
                     ?? AttributedString(marker)).foregroundStyle(secondaryInk).textSelection(.disabled)
                    .frame(minWidth: 14, alignment: .trailing)
                inline(inlineText(text), fragment: .init(block: block.id, column: 1), highlights: highlights)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(.tertiary).frame(width: 3)
                inline(inlineText(text), fragment: .init(block: block.id), highlights: highlights)
                    .foregroundStyle(secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let language, let code):
            let codeContent = codeText(code, block: block.id, highlights: highlights)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(language.isEmpty ? "Code" : language).foregroundStyle(secondaryInk)
                        .textSelection(.disabled)
                    Spacer(minLength: 12)
                    Button("Copy Code", systemImage: "doc.on.doc") {
                        copyCode(code)
                    }
                    .buttonStyle(TranscriptCopyCodeButtonStyle(ink: secondaryInk))
                    .help("Copy code")
                }
                .font(.system(size: 11 * textScale))
                // A nested scroll view is costly to build, so only a block too wide to fit gets one.
                ViewThatFits(in: .horizontal) {
                    codeContent
                    ScrollView(.horizontal) {
                        codeContent
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(messageID)
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        case .table(let rows):
            ScrollView(.horizontal) {
                table(rows, block: block.id, highlights: highlights)
            }
            .id(messageID)
            // Preserve the viewport's flexibility without stretching the measured rows.
            .frame(maxHeight: .infinity, alignment: .topLeading)
        case .rule:
            Divider()
        }
    }

    private func interBlockPadding(for block: MarkdownBlock, in blocks: [MarkdownBlock]) -> CGFloat {
        guard block.id > 0 else { return 0 }
        var padding: CGFloat = 0
        if case .heading(let level, _) = block.kind, level <= 2 { padding += 8 * textScale }
        if case .rule = block.kind { padding += 4 }
        if case .rule = blocks[block.id - 1].kind { padding += 4 }
        return padding
    }

    func table(_ rows: [[String]], block: Int, highlights: TranscriptMarkdownHighlights? = nil) -> some View {
        let columns = rows.map(\.count).max() ?? 0
        return TranscriptMarkdownTableLayout(columns: columns) {
            ForEach(rows.indices, id: \.self) { row in
                ForEach(0..<columns, id: \.self) { column in
                    inline(column < rows[row].count ? rows[row][column] : "", size: 13,
                           fragment: .init(block: block, row: row, column: column), highlights: highlights)
                        .font(.system(size: 13 * textScale, weight: row == 0 ? .semibold : .regular))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(row == 0 ? Color.primary.opacity(0.05) : .clear)
                        .overlay(alignment: .bottom) {
                            if row + 1 < rows.count { Divider() }
                        }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator, lineWidth: 0.5))
    }

    private func codeText(_ code: String, block: Int, highlights: TranscriptMarkdownHighlights?) -> some View {
        let text = highlights.map { Text($0.applying(to: AttributedString(code), fragment: .init(block: block))) }
            ?? Text(verbatim: code)
        return text
            .font(.system(size: Self.codeSize * textScale, design: .monospaced))
            .fixedSize(horizontal: true, vertical: true)
    }

    func inlineText(_ text: String) -> String {
        guard !preservesLineBreaks, text.contains("\n") else { return text }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var joined = String(lines[0])
        for (previous, next) in zip(lines, lines.dropFirst()) {
            let hardBreak = previous.hasSuffix("  ")
                || !previous.reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2)
            joined.append(hardBreak ? "\n" : " ")
            joined.append(contentsOf: next)
        }
        return joined
    }

    @ViewBuilder
    private func inline(_ text: String, size: CGFloat? = nil, fragment: TranscriptMarkdownText.Fragment,
                        highlights: TranscriptMarkdownHighlights?) -> some View {
        let result = linkingFiles(transcriptInlineMarkdown(text, textScale: textScale,
                                                           fontSize: size ?? Self.bodySize, mention: mention),
                               source: text)
        let value = highlights?.applying(to: result, fragment: fragment) ?? result
        #if os(macOS)
        if selectable, value.runs[\.link].contains(where: { $0.0 != nil }) {
            TranscriptLinkedText(value: value)
        } else {
            Text(value)
        }
        #else
        Text(value)
        #endif
    }
}

extension TranscriptMarkdown {
    /// Keeps a `file:` link only while it leads somewhere, so any other shows its label as plain text.
    private func linkingFiles(_ value: AttributedString, source: String) -> AttributedString {
        guard source.range(of: "file:", options: .caseInsensitive) != nil else { return value }
        var value = value
        for run in value.runs where run.link?.scheme?.lowercased() == "file" {
            if run.link.flatMap({ fileLinks?.target($0) }) == nil {
                value[run.range].link = nil
            }
        }
        return value
    }
}

private struct TranscriptMarkdownTableLayout: Layout {
    let columns: Int

    struct Cache {
        var widths: [CGFloat]
        var heights: [CGFloat]
    }

    func makeCache(subviews: Subviews) -> Cache {
        guard columns > 0 else { return Cache(widths: [], heights: []) }
        var widths = Array(repeating: CGFloat(84), count: columns)
        for index in subviews.indices {
            let column = index % columns
            widths[column] = max(widths[column], min(300, subviews[index].sizeThatFits(.unspecified).width))
        }
        var heights = Array(repeating: CGFloat.zero, count: (subviews.count + columns - 1) / columns)
        for index in subviews.indices {
            // A flexible Grid frame reports its unwrapped height for an unspecified width.
            // Measure again at the final column width before choosing the row's height.
            let size = subviews[index].sizeThatFits(.init(width: widths[index % columns], height: nil))
            heights[index / columns] = max(heights[index / columns], size.height)
        }
        return Cache(widths: widths, heights: heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var origin = bounds.origin
        for index in subviews.indices {
            let column = index % columns
            let row = index / columns
            subviews[index].place(at: origin, anchor: .topLeading,
                                 proposal: .init(width: cache.widths[column], height: cache.heights[row]))
            if column + 1 == columns {
                origin.x = bounds.minX
                origin.y += cache.heights[row]
            } else {
                origin.x += cache.widths[column]
            }
        }
    }
}

public struct TranscriptMarkdownHighlights {
    public let highlight: TranscriptMarkdown.Highlight
    public let document: TranscriptMarkdownText
    public let ranges: [Range<Int>]

    public init(blocks: [MarkdownBlock], highlight: TranscriptMarkdown.Highlight) {
        self.highlight = highlight
        document = TranscriptMarkdownText(blocks)
        ranges = highlight.ranges(document.text)
    }

    public func applying(to value: AttributedString, fragment: TranscriptMarkdownText.Fragment) -> AttributedString {
        guard let offset = document.offsets[fragment] else { return value }
        return highlight.applying(to: value, ranges: ranges, offset: offset)
    }
}

private struct TranscriptTextSelection: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled { content.textSelection(.enabled) } else { content }
    }
}

#if os(macOS)
/// Selectable text on the Mac lays an AppKit text view over itself that selects and copies but never
/// follows a link. So selectable text carries each link's URL into its layout, and a native `Link` sits
/// over each one, leaving every other click and drag to selection. The links stay with their text, so
/// whatever clips the text, like a scrolling table, clips them too.
private struct TranscriptLinkedText: View {
    private struct Target: TextAttribute {
        let url: URL
    }

    let value: AttributedString

    var body: some View {
        value.runs[\.link].reduce(Text(verbatim: "")) { text, run in
            let segment = Text(AttributedString(value[run.1]))
            return Text("\(text)\(run.0.map { segment.customAttribute(Target(url: $0)) } ?? segment)")
        }
        .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
            GeometryReader { proxy in
                let targets = layouts.flatMap { anchored in
                    let origin = proxy[anchored.origin]
                    return anchored.layout.flatMap { $0 }.compactMap { run in
                        run[Target.self].map {
                            (run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y), $0.url)
                        }
                    }
                }
                ForEach(targets.indices, id: \.self) { index in
                    let (rect, url) = targets[index]
                    Link(destination: url) { Color.clear.contentShape(Rectangle()) }
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .pointerStyle(.link)
                }
            }
            // The text already lists its links for accessibility.
            .accessibilityHidden(true)
        }
    }
}
#endif

/// Draws Copy Code like a borderless button, without the AppKit control that costs every code
/// block about a millisecond to build.
private struct TranscriptCopyCodeButtonStyle: ButtonStyle {
    let ink: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? Color.primary : ink)
            .contentShape(Rectangle())
    }
}

// Hoisted so rendering a row doesn't compile its pattern again for every line or message.
nonisolated(unsafe) private let mentionPattern = /(?:^|[^a-zA-Z0-9-])@([a-zA-Z0-9][a-zA-Z0-9-]*)/

extension String {
    /// Each @mention, from its @ through its handle, with the handle lowercased, skipping any the
    /// transcript draws as code, as the server does.
    public var mentions: [(range: Range<Index>, handle: String)] {
        let found = mentionsIgnoringCode
        guard !found.isEmpty, mayHoldCode else { return found }
        let code = MarkdownBlock.codeRanges(in: self)
        return found.filter { mention in !code.contains { $0.contains(mention.range.lowerBound) } }
    }

    fileprivate var mentionsIgnoringCode: [(range: Range<Index>, handle: String)] {
        guard utf8.contains(UInt8(ascii: "@")) else { return [] }
        return matches(of: mentionPattern).map { (index(before: $0.1.startIndex)..<$0.1.endIndex, $0.1.lowercased()) }
    }

    /// Code needs a backtick, a tilde fence or an indented line, so most messages skip the parse.
    private var mayHoldCode: Bool {
        utf8.contains { $0 == UInt8(ascii: "`") || $0 == UInt8(ascii: "~") || $0 == UInt8(ascii: "\t") }
            || contains("    ")
    }
}

extension AttributedString {
    /// The mentions in parsed inline Markdown, skipping any in code or a link.
    public var mentions: [(range: Range<Index>, handle: String)] {
        String(characters).mentionsIgnoringCode.compactMap { mention in
            guard let lower = Index(mention.range.lowerBound, within: self),
                  let upper = Index(mention.range.upperBound, within: self),
                  self[lower..<upper].runs.allSatisfy({ $0.inlinePresentationIntent?.contains(.code) != true && $0.link == nil })
            else { return nil }
            return (lower..<upper, mention.handle)
        }
    }
}

/// `mention` takes a lowercased handle and returns its ink, or nil when it names no one.
public func transcriptInlineMarkdown(_ text: String, textScale: CGFloat = 1,
                                     fontSize: CGFloat = TranscriptMarkdown.bodySize,
                                     mention: (String) -> Color?) -> AttributedString {
    var result = MarkdownBlock.parsedInlineMarkdown(text)
    for run in result.runs {
        if run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = .system(size: TranscriptMarkdown.codeSize * textScale, design: .monospaced)
            result[run.range].backgroundColor = .primary.opacity(0.06)
        }
    }
    for found in result.mentions {
        guard let ink = mention(found.handle) else { continue }
        for run in result[found.range].runs {
            let intent = run.inlinePresentationIntent ?? []
            let font = Font.system(size: fontSize * textScale,
                                   weight: intent.contains(.stronglyEmphasized) ? .bold : .semibold)
            result[run.range].font = intent.contains(.emphasized) ? font.italic() : font
            result[run.range].foregroundColor = ink
        }
    }
    return result
}

extension TranscriptMarkdown {
    /// What Find marks: where its matches fall in a message's text and the colors that mark them.
    public struct Highlight {
        /// Each match in a text, as UTF-16 offsets.
        public let ranges: (String) -> [Range<Int>]
        public let background: Color
        public let foreground: Color

        public init(ranges: @escaping (String) -> [Range<Int>], background: Color, foreground: Color) {
            self.ranges = ranges
            self.background = background
            self.foreground = foreground
        }

        /// Marks the matches in `value`, a fragment that starts `offset` into the text `ranges` indexes.
        public func applying(to value: AttributedString, ranges: [Range<Int>]? = nil,
                             offset: Int = 0) -> AttributedString {
            let plain = String(value.characters)
            let occurrences = ranges ?? self.ranges(plain)
            let bounds = offset..<(offset + plain.utf16.count)
            var result = value
            for occurrence in occurrences {
                let lower = max(bounds.lowerBound, occurrence.lowerBound)
                let upper = min(bounds.upperBound, occurrence.upperBound)
                guard lower < upper,
                      let range = Range(NSRange(location: lower - offset, length: upper - lower), in: plain),
                      let start = AttributedString.Index(range.lowerBound, within: result),
                      let end = AttributedString.Index(range.upperBound, within: result) else { continue }
                result[start..<end].backgroundColor = background
                result[start..<end].foregroundColor = foreground
            }
            return result
        }
    }

    /// Where a `file:` link leads. Without one, every `file:` link reads as plain text.
    public struct FileLinks: Equatable, Sendable {
        /// Equal ids lead to the same places, so the environment changes only when the destination does.
        public let id: ObjectIdentifier
        /// What opens `url`, or nil when it leads nowhere. Markdown asks while drawing, so whatever
        /// this reads, Observation redraws the message when it changes.
        public let target: @MainActor @Sendable (URL) -> (@MainActor @Sendable () -> Void)?

        public init(id: ObjectIdentifier,
                    target: @escaping @MainActor @Sendable (URL) -> (@MainActor @Sendable () -> Void)?) {
            self.id = id
            self.target = target
        }

        public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }
}

private struct TranscriptMarkdownFileLinksKey: EnvironmentKey {
    static let defaultValue: TranscriptMarkdown.FileLinks? = nil
}

extension EnvironmentValues {
    public var transcriptMarkdownFileLinks: TranscriptMarkdown.FileLinks? {
        get { self[TranscriptMarkdownFileLinksKey.self] }
        set { self[TranscriptMarkdownFileLinksKey.self] = newValue }
    }
}
