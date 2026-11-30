import SwiftUI
import ToyBoxKit
import TranscriptKit

extension TranscriptMarkdown {
    /// A channel's Markdown: its agents' mentions in `mentionInk`, `@everyone` in the ink for no agent,
    /// Find's matches, and the secondary ink of either app.
    public init(content: String, messageID: AnyHashable? = nil, agents: [ChannelAgent] = [], baseURL: URL? = nil,
                selectable: Bool = true, findHighlight: TranscriptFindHighlight? = nil,
                bodySize: CGFloat = 14, codeSize: CGFloat = 12, lineSpacing: CGFloat = 3,
                textScale: CGFloat = 1, preservesLineBreaks: Bool = true,
                copyCode: @escaping (String) -> Void, mentionInk: @escaping (ChannelAgent?) -> Color) {
        self.init(content: content, messageID: messageID, baseURL: baseURL, selectable: selectable, highlight: findHighlight?.markdown,
                  bodySize: bodySize, codeSize: codeSize, lineSpacing: lineSpacing, textScale: textScale,
                  preservesLineBreaks: preservesLineBreaks, secondaryInk: ChannelInk.secondary, copyCode: copyCode,
                  mention: { mentionColor($0, agents: agents, mentionInk: mentionInk) })
    }
}

public func transcriptInlineMarkdown(_ text: String, agents: [ChannelAgent], textScale: CGFloat = 1,
                                     fontSize: CGFloat = 14, codeSize: CGFloat = 12,
                                     mentionInk: (ChannelAgent?) -> Color) -> AttributedString {
    transcriptInlineMarkdown(text, textScale: textScale, fontSize: fontSize, codeSize: codeSize,
                             mention: { mentionColor($0, agents: agents, mentionInk: mentionInk) })
}

private func mentionColor(_ handle: String, agents: [ChannelAgent],
                          mentionInk: (ChannelAgent?) -> Color) -> Color? {
    if let agent = agents.first(where: { $0.handle == handle }) { return mentionInk(agent) }
    return handle == "everyone" ? mentionInk(nil) : nil
}
