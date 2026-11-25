import Foundation

/// Finds emoji by their name and keywords, as the native keyboard's emoji search does.
public struct EmojiSearchIndex: Sendable {
    private struct Entry: Sendable {
        let emoji: String
        let name: String
        let keywords: [String]
        let words: [String]
    }

    private let entries: [Entry]

    /// Reads one emoji per line: the emoji, a tab, its name, a tab and its keywords, split by `|`.
    public init(annotations: String) {
        entries = annotations.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2 else { return nil }
            let name = Self.fold(String(fields[1]))
            let keywords = fields.count > 2 ? fields[2].split(separator: "|").map { Self.fold(String($0)) } : []
            let words = Set(([name] + keywords).flatMap(Self.words))
            return Entry(emoji: String(fields[0]), name: name, keywords: keywords, words: Array(words))
        }
    }

    /// Every emoji whose words start with each word of the query. Exact names and keywords come first, then names
    /// and keywords that start with the query, each group in the order of the emoji pages.
    public func search(_ query: String) -> [String] {
        let folded = Self.fold(query).trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = Self.words(folded)
        guard !tokens.isEmpty else { return [] }
        var ranked: [(rank: Int, index: Int, emoji: String)] = []
        for (index, entry) in entries.enumerated() {
            guard tokens.allSatisfy({ token in entry.words.contains { $0.hasPrefix(token) } }) else { continue }
            let rank: Int
            if entry.name == folded || entry.keywords.contains(folded) {
                rank = 0
            } else if entry.name.hasPrefix(folded) {
                rank = 1
            } else if entry.keywords.contains(where: { $0.hasPrefix(folded) }) {
                rank = 2
            } else {
                rank = 3
            }
            ranked.append((rank, index, entry.emoji))
        }
        return ranked.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map(\.emoji)
    }

    /// Case and accents do not matter, so "uber" finds "über" and "cafe" "Café".
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func words(_ text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
