import FlypeCore
import Foundation

/// The emoji pages of the native keyboard, with the recently used ones in front.
enum EmojiCatalog {
    enum Category: CaseIterable {
        case recent, smileysAndPeople, animalsAndNature, foodAndDrink, activity, travelAndPlaces, objects, symbols,
            flags

        var title: String {
            switch self {
            case .recent: L10n.text("Häufig benutzt")
            case .smileysAndPeople: L10n.text("Smileys & Personen")
            case .animalsAndNature: L10n.text("Tiere & Natur")
            case .foodAndDrink: L10n.text("Essen & Trinken")
            case .activity: L10n.text("Aktivitäten")
            case .travelAndPlaces: L10n.text("Reisen & Orte")
            case .objects: L10n.text("Objekte")
            case .symbols: L10n.text("Symbole")
            case .flags: L10n.text("Flaggen")
            }
        }

        var symbol: String {
            switch self {
            case .recent: "clock"
            case .smileysAndPeople: "face.smiling"
            case .animalsAndNature: "pawprint"
            case .foodAndDrink: "fork.knife"
            case .activity: "basketball"
            case .travelAndPlaces: "car"
            case .objects: "lightbulb"
            case .symbols: "music.note"
            case .flags: "flag"
            }
        }
    }

    struct Page {
        let category: Category
        let emoji: [String]
    }

    private static let recentKey = "recentEmoji"

    /// Every page with content, so the recent page only appears once something has been sent.
    static func pages(recentEmoji: [String]) -> [Page] {
        let recent = Page(category: .recent, emoji: recentEmoji.filter(drawableEmoji.contains))
        return ([recent] + fixedPages).filter { !$0.emoji.isEmpty }
    }

    static func recentEmoji(fullAccess: Bool, remembering emoji: String? = nil) -> [String] {
        let local = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
        let selected = emoji.map { [$0] } ?? []
        if fullAccess, let store = try? RecentEmojiStore.shared(),
            let history = try? store.withHistory({ current, save in
                let updated = RecentEmoji.combined(selected + local + current)
                try save(updated)
                return updated
            })
        {
            if !local.isEmpty { UserDefaults.standard.removeObject(forKey: recentKey) }
            return history
        }
        let updated = RecentEmoji.combined(selected + local)
        if emoji != nil { UserDefaults.standard.set(updated, forKey: recentKey) }
        return updated
    }

    private static let fixedPages: [Page] = Category.allCases.filter { $0 != .recent }.map { category in
        Page(category: category, emoji: category.allEmoji.filter(isDrawable).map(String.init))
    }
    private static let drawableEmoji = Set(fixedPages.flatMap(\.emoji))

    /// Whether the emoji is on one of the pages, so this system can draw it.
    static func isAvailable(_ emoji: String) -> Bool { drawableEmoji.contains(emoji) }

    private static func isDrawable(_ emoji: Character) -> Bool {
        if #available(iOS 26.4, *) { return true }
        return !Category.newerEmoji.contains(emoji)
    }
}
