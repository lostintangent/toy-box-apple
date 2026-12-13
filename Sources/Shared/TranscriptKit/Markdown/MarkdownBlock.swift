import Foundation

nonisolated(unsafe) private let headingPattern = /^(#{1,6})\s+(.+?)\s*#*\s*$/
nonisolated(unsafe) private let listItemPattern = /^(\s*)([-+*]|\d+[.)])\s+(.+)$/

public struct MarkdownBlock: Identifiable, Equatable {
    public enum Kind: Equatable {
        case paragraph(String)
        case heading(Int, String)
        case listItem(String, String, Int)
        case quote(String)
        case code(String, String)
        case table([[String]])
        case rule
    }

    public var id: Int
    public var kind: Kind

    public init(id: Int, kind: Kind) {
        self.id = id
        self.kind = kind
    }

    /// Links become their text, code keeps its contents, list items keep a bullet and each block
    /// takes one line.
    public static func plainText(_ markdown: String) -> String {
        func unformatted(_ text: String) -> String { String(parsedInlineMarkdown(text).characters) }
        return parse(markdown).compactMap { block -> String? in
            switch block.kind {
            case .paragraph(let text), .heading(_, let text), .quote(let text): unformatted(text)
            case .listItem(_, let text, _): "\u{2022} " + unformatted(text)
            case .code(_, let code): code
            case .table(let rows): rows.map { $0.map(unformatted).joined(separator: "  ") }.joined(separator: "\n")
            case .rule: nil
            }
        }
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    /// Keep the same inline whitespace in plain-text projections, Find offsets and rendered text.
    public static func parsedInlineMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    public static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = lines(of: source).map(String.init)
        return parsed(lines).enumerated().map { .init(id: $0.offset, kind: $0.element.kind) }
    }

    /// The source ranges drawn as code: code blocks, including their fences, and inline code spans.
    public static func codeRanges(in source: String) -> [Range<String.Index>] {
        let sourceLines = lines(of: source)
        var ranges: [Range<String.Index>] = []
        for block in parsed(sourceLines.map(String.init)) where !block.lines.isEmpty {
            let text = source[sourceLines[block.lines.lowerBound].startIndex..<sourceLines[block.lines.upperBound - 1].endIndex]
            if case .code = block.kind { ranges.append(text.startIndex..<text.endIndex) }
            else { ranges += codeSpans(in: text) }
        }
        return ranges
    }

    private static func lines(of source: String) -> [Substring] {
        source.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
    }

    /// Each block with the lines it came from.
    private static func parsed(_ lines: [String]) -> [(kind: Kind, lines: Range<Int>)] {
        var blocks: [(kind: Kind, lines: Range<Int>)] = []
        var paragraph: [String] = []
        var paragraphStart = 0
        var index = 0
        var afterBlankLine = false
        // Where the open list item's text starts. Its indented lines belong to it, not to code.
        var listContentColumn: Int?
        func append(_ kind: Kind, from start: Int, through end: Int) { blocks.append((kind, start..<end + 1)) }
        func flush() {
            if !paragraph.isEmpty {
                blocks.append((.paragraph(paragraph.joined(separator: "\n")), paragraphStart..<paragraphStart + paragraph.count))
                paragraph.removeAll()
            }
        }
        while index < lines.count {
            let line = lines[index]
            let start = index
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let separatedByBlankLine = afterBlankLine
            afterBlankLine = trimmed.isEmpty
            let indent = indentColumns(line)
            if !trimmed.isEmpty, let column = listContentColumn, indent < column,
               separatedByBlankLine || !paragraph.isEmpty || !(blocks.last.map { if case .listItem = $0.kind { true } else { false } } ?? false) {
                listContentColumn = nil
            }
            let codeIndent = (listContentColumn ?? 0) + 4
            // An indented block can't interrupt a paragraph or continue a list item or quote.
            let mayStartIndentedCode = paragraph.isEmpty && (separatedByBlankLine || blocks.last.map {
                switch $0.kind { case .heading, .rule, .code: true; default: false }
            } ?? true)
            if trimmed.isEmpty {
                flush()
            } else if indent >= codeIndent, mayStartIndentedCode {
                var end = index
                while index + 1 < lines.count, lines[index + 1].allSatisfy({ $0 == " " || $0 == "\t" })
                        || indentColumns(lines[index + 1]) >= codeIndent {
                    index += 1
                    if !lines[index].allSatisfy({ $0 == " " || $0 == "\t" }) { end = index }
                }
                index = end
                afterBlankLine = false
                append(.code("", lines[start...end].map { dropIndent($0, columns: codeIndent) }.joined(separator: "\n")),
                       from: start, through: end)
            } else if let fence = fenceOpening(trimmed) {
                flush()
                let language = String(trimmed.dropFirst(fence.length)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                index += 1
                while index < lines.count && !closesFence(lines[index], marker: fence.marker, length: fence.length) {
                    code.append(lines[index])
                    index += 1
                }
                append(.code(language, code.joined(separator: "\n")), from: start, through: min(index, lines.count - 1))
            } else if index + 1 < lines.count, line.contains("|"), isTableRule(lines[index + 1]) {
                flush()
                var rows = [tableCells(line)]
                index += 2
                while index < lines.count && lines[index].contains("|")
                    && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(tableCells(lines[index]))
                    index += 1
                }
                append(.table(rows), from: start, through: index - 1)
                continue
            } else if !paragraph.isEmpty, let level = setextLevel(trimmed) {
                blocks.append((.heading(level, paragraph.joined(separator: "\n")), paragraphStart..<index + 1))
                paragraph.removeAll()
            } else if let heading = trimmed.firstMatch(of: headingPattern) {
                flush()
                append(.heading(heading.1.count, String(heading.2)), from: start, through: index)
            } else if isThematicBreak(trimmed) {
                flush()
                append(.rule, from: start, through: index)
            } else if trimmed.hasPrefix(">") {
                flush()
                var quote = [String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)]
                while index + 1 < lines.count,
                      lines[index + 1].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    index += 1
                    quote.append(String(lines[index].trimmingCharacters(in: .whitespaces).dropFirst())
                        .trimmingCharacters(in: .whitespaces))
                }
                append(.quote(quote.joined(separator: "\n")), from: start, through: index)
            } else if let item = line.firstMatch(of: listItemPattern) {
                flush()
                let marker = String(item.2)
                let body = String(item.3)
                let taskMarker: String? = body.hasPrefix("[ ] ") ? "\u{2610}"
                    : body.lowercased().hasPrefix("[x] ") ? "\u{2611}" : nil
                append(.listItem(taskMarker ?? (["-", "+", "*"].contains(marker) ? "\u{2022}" : marker),
                                 taskMarker == nil ? body : String(body.dropFirst(4)), item.1.count / 2),
                       from: start, through: index)
                listContentColumn = columns(of: line[..<item.3.startIndex])
            } else if !separatedByBlankLine, paragraph.isEmpty, let last = blocks.indices.last,
                      case .listItem(let marker, let text, let depth) = blocks[last].kind {
                let continuation = line.drop(while: { $0 == " " || $0 == "\t" })
                blocks[last] = (.listItem(marker, text + "\n" + String(continuation), depth), blocks[last].lines.lowerBound..<index + 1)
            } else {
                if paragraph.isEmpty { paragraphStart = index }
                paragraph.append(line)
            }
            index += 1
        }
        flush()
        return blocks
    }

    /// A fence is at least three backticks or tildes, and a backtick fence's info has no backtick,
    /// so ```code``` on one line stays inline code.
    private static func fenceOpening(_ line: String) -> (marker: Character, length: Int)? {
        guard let marker = line.first, marker == "`" || marker == "~" else { return nil }
        let length = line.prefix(while: { $0 == marker }).count
        guard length >= 3, marker == "~" || !line.dropFirst(length).contains("`") else { return nil }
        return (marker, length)
    }

    /// Columns of leading whitespace, with a tab reaching the next multiple of four.
    private static func indentColumns(_ line: String) -> Int {
        columns(of: line.prefix(while: { $0 == " " || $0 == "\t" }))
    }

    private static func columns(of text: Substring) -> Int {
        text.reduce(0) { $1 == "\t" ? $0 + 4 - $0 % 4 : $0 + 1 }
    }

    private static func dropIndent(_ line: String, columns: Int) -> String {
        var dropped = 0
        var rest = line[...]
        while dropped < columns, let first = rest.first, first == " " || first == "\t" {
            let width = first == "\t" ? 4 - dropped % 4 : 1
            if dropped + width > columns {
                return String(repeating: " ", count: dropped + width - columns) + rest.dropFirst()
            }
            dropped += width
            rest = rest.dropFirst()
        }
        return String(rest)
    }

    /// CommonMark's code spans: a run of backticks closed by the next run of the same length. An
    /// escaped backtick opens nothing, and an unmatched run stays literal.
    static func codeSpans(in text: Substring) -> [Range<String.Index>] {
        var spans: [Range<String.Index>] = []
        var index = text.startIndex
        func run(at start: String.Index) -> String.Index {
            text[start...].firstIndex(where: { $0 != "`" }) ?? text.endIndex
        }
        while index < text.endIndex {
            let character = text[index]
            if character == "\\" {
                index = text.index(after: index)
                if index < text.endIndex, text[index] == "`" { index = text.index(after: index) }
            } else if character == "`" {
                let openingEnd = run(at: index)
                let length = text.distance(from: index, to: openingEnd)
                var search = openingEnd
                var closingEnd: String.Index?
                while let next = text[search...].firstIndex(of: "`") {
                    let end = run(at: next)
                    if text.distance(from: next, to: end) == length { closingEnd = end; break }
                    search = end
                }
                if let closingEnd {
                    spans.append(index..<closingEnd)
                    index = closingEnd
                } else {
                    index = openingEnd
                }
            } else {
                index = text.index(after: index)
            }
        }
        return spans
    }

    private static func setextLevel(_ line: String) -> Int? {
        guard let marker = line.first, marker == "=" || marker == "-",
              line.drop(while: { $0 == marker }).allSatisfy(\.isWhitespace) else { return nil }
        return marker == "=" ? 1 : 2
    }

    private static func isThematicBreak(_ line: String) -> Bool {
        guard let marker = line.first, marker == "*" || marker == "-" || marker == "_" else { return false }
        var count = 0
        for character in line {
            if character == marker { count += 1 }
            else if !character.isWhitespace { return false }
        }
        return count >= 3
    }

    private static func isTableRule(_ line: String) -> Bool {
        let cells = tableCells(line)
        return !cells.isEmpty && cells.allSatisfy(isTableRuleCell)
    }

    private static func isTableRuleCell(_ cell: String) -> Bool {
        var markers = cell[...]
        if markers.first == ":" { markers.removeFirst() }
        if markers.last == ":" { markers.removeLast() }
        return markers.count >= 3 && markers.allSatisfy { $0 == "-" }
    }

    private static func closesFence(_ line: String, marker: Character, length: Int) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let count = trimmed.prefix(while: { $0 == marker }).count
        return count >= length && trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func tableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        var inCode = false
        for character in trimmed {
            if character == "|" && !escaped && !inCode {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
            if character == "`" && !escaped { inCode.toggle() }
            escaped = character == "\\" && !escaped
        }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }
}
