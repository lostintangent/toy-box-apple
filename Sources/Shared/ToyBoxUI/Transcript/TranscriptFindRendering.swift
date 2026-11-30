import SwiftUI
import ToyBoxClient
import TranscriptKit

public struct TranscriptFindHighlight: Equatable {
    public let query: String
    public let isCurrent: Bool
    public let background: Color
    public let foreground: Color

    public init(query: String, isCurrent: Bool, background: Color, foreground: Color) {
        self.query = query
        self.isCurrent = isCurrent
        self.background = background
        self.foreground = foreground
    }

    /// Find's matches for Markdown, the current one opaque and the rest translucent.
    public var markdown: TranscriptMarkdown.Highlight {
        TranscriptMarkdown.Highlight(ranges: { [query] in TranscriptFindPattern(query).ranges(in: $0) },
                                     background: background.opacity(isCurrent ? 1 : 0.45), foreground: foreground)
    }

    public func applying(to value: AttributedString, ranges: [Range<Int>]? = nil,
                         offset: Int = 0) -> AttributedString {
        markdown.applying(to: value, ranges: ranges, offset: offset)
    }
}

extension TranscriptFind {
    /// Every match while Find is open, by sequence, with the current one emphasized.
    public func highlights(_ make: (_ query: String, _ isCurrent: Bool) -> TranscriptFindHighlight)
        -> [Int: TranscriptFindHighlight] {
        guard isPresented else { return [:] }
        return Dictionary(uniqueKeysWithValues: matches.map { ($0.sequence, make(query, $0.sequence == selectedSequence)) })
    }
}
