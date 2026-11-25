import FlypeCore

/// Emoji search in the keyboard's language, with English names as a fallback, as many people know those too.
@MainActor
enum EmojiSearch {
    /// Built on the first search, so the keyboard pays for the names only when they are needed.
    private static var indexes: [FlypeLanguage: EmojiSearchIndex] = [:]

    static func search(_ query: String, language: FlypeLanguage) -> [String] {
        let languages = language == .en ? [language] : [language, .en]
        var seen = Set<String>()
        return languages.flatMap { index(for: $0).search(query) }.filter {
            EmojiCatalog.isAvailable($0) && seen.insert($0).inserted
        }
    }

    private static func index(for language: FlypeLanguage) -> EmojiSearchIndex {
        if let index = indexes[language] { return index }
        let index = EmojiSearchIndex(annotations: annotations(for: language))
        indexes[language] = index
        return index
    }
}
