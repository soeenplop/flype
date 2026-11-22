import Darwin
import Foundation

public enum RecentEmoji {
    public static let limit = 30

    /// Keeps the order of first occurrence, with the most recent entries first.
    public static func combined(_ emoji: [String]) -> [String] {
        var seen: Set<String> = []
        return Array(emoji.filter { seen.insert($0).inserted }.prefix(limit))
    }

    public static func merge(base: [String]?, local: [String]?, remote: [String]?) -> [String]? {
        guard let remote else { return local }
        guard let local, local != base else { return remote }
        guard remote != base, remote != local else { return local }
        // Tapping moves items to the front. When both devices have edits, keep both
        // changed prefixes ahead of the older entries.
        let positions = Dictionary((base ?? []).enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        var lastPosition = Int.max
        let unchangedSuffix = local.reversed().prefix { emoji in
            guard let position = positions[emoji], position < lastPosition else { return false }
            lastPosition = position
            return true
        }
        return combined(Array(local.dropLast(unchangedSuffix.count)) + remote + local)
    }
}

/// The keyboard and app share a small file. Writes and read-modify-write operations use the same lock.
public struct RecentEmojiStore {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public static func shared() throws -> Self {
        let dictionary = try PersonalDictionaryStore.shared()
        return Self(directory: dictionary.directory.deletingLastPathComponent().appendingPathComponent("Emoji"))
    }

    public func withHistory<T>(_ body: ([String], ([String]) throws -> Void) throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent("store.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(fd, LOCK_UN) }
        let file = directory.appendingPathComponent("recent.json")
        let current: [String]
        do {
            current = try JSONDecoder().decode([String].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            current = []
        }
        return try body(current) { emoji in
            guard emoji != current else { return }
            #if os(iOS)
                try JSONEncoder().encode(emoji).write(to: file, options: [.atomic, .completeFileProtection])
            #else
                try JSONEncoder().encode(emoji).write(to: file, options: .atomic)
            #endif
            SessionSignal.recentEmoji.post()
        }
    }
}
