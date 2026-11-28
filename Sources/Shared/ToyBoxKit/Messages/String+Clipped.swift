import Foundation

extension String {
    /// At most `limit` characters, cut at a word with an ellipsis when it's longer.
    public func clipped(to limit: Int) -> String {
        guard count > limit else { return self }
        let prefix = self.prefix(limit - 1)
        let cut = prefix.lastIndex(where: \.isWhitespace).map { prefix[..<$0] } ?? prefix
        return cut.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:.-"))) + "\u{2026}"
    }
}
