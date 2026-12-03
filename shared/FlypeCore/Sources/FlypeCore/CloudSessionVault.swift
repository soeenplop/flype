import Foundation
import Security

/// Stores the signed-in Supabase session in the Keychain, device-only.
/// On iOS the item lives in the App Group's Keychain access group so the keyboard extension
/// can run cloud transcription and cloud cleanup without leaving the active app.
public enum CloudSessionVault {
    private static let service = "one.binda.flype.account"
    private static let account = "supabase-session"

    /// The App Group access group shared with the keyboard on iOS, or nil for the default group on Mac.
    public static var sharedAccessGroup: String? {
        #if os(iOS)
            return ResultStore.appGroup
        #else
            return nil
        #endif
    }

    private static func baseQuery(group: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    /// Reads the shared item first, falling back to one saved by an older version in the app's own group.
    public static func read(accessGroup: String? = sharedAccessGroup) throws -> CloudSession? {
        if let accessGroup, let shared = try readMatching(baseQuery(group: accessGroup)) { return shared }
        return try readMatching(baseQuery(group: nil))
    }

    /// Moves a session saved before the keyboard could read it into the shared access group.
    public static func migrateIfNeeded(accessGroup: String? = sharedAccessGroup) {
        guard let accessGroup else { return }
        guard (try? readMatching(baseQuery(group: accessGroup))) == nil,
            let legacy = try? readMatching(baseQuery(group: nil))
        else { return }
        if write(legacy, group: accessGroup) == errSecSuccess {
            removeOutsideSharedGroup(keeping: accessGroup)
        }
    }

    public static func save(_ session: CloudSession, accessGroup: String? = sharedAccessGroup) throws {
        if let accessGroup {
            let status = write(session, group: accessGroup)
            if status == errSecSuccess {
                removeOutsideSharedGroup(keeping: accessGroup)
                return
            }
        }
        guard write(session, group: nil) == errSecSuccess else { throw SupabaseAPI.Failure.unavailable }
    }

    public static func delete() throws {
        let status = SecItemDelete(baseQuery(group: nil) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SupabaseAPI.Failure.unavailable }
    }

    /// Returns a fresh access token, renewing an expired session and persisting it back to the shared Keychain.
    public static func validAccessToken(api: SupabaseAPI = SupabaseAPI()) async throws -> String {
        try await CloudSessionRefresher.shared.validAccessToken(api: api)
    }

    private static func readMatching(_ base: [String: Any]) throws -> CloudSession? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw SupabaseAPI.Failure.unavailable }
        return try JSONDecoder().decode(CloudSession.self, from: data)
    }

    private static func write(_ session: CloudSession, group: String?) -> OSStatus {
        guard let data = try? JSONEncoder().encode(session) else { return errSecParam }
        let base = baseQuery(group: group)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updated = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return errSecSuccess }
        guard updated == errSecItemNotFound else { return updated }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    /// Deletes copies in other groups by explicit group name so the shared item survives.
    private static func removeOutsideSharedGroup(keeping accessGroup: String) {
        var lookup = baseQuery(group: nil)
        lookup[kSecReturnAttributes as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
            let items = result as? [[String: Any]]
        else { return }
        for group in items.compactMap({ $0[kSecAttrAccessGroup as String] as? String }) where group != accessGroup {
            SecItemDelete(baseQuery(group: group) as CFDictionary)
        }
    }
}

/// Serializes token refreshes inside a process and recovers if another process refreshed the single-use token first.
private actor CloudSessionRefresher {
    static let shared = CloudSessionRefresher()

    func validAccessToken(api: SupabaseAPI) async throws -> String {
        guard let stored = try CloudSessionVault.read() else { throw SupabaseAPI.Failure.unauthorized }
        if !stored.needsRefresh { return stored.accessToken }
        do {
            var fresh = try await api.refresh(token: stored.refreshToken)
            fresh.savedAt = Date()
            fresh.providerRefreshToken = stored.providerRefreshToken
            fresh.providerToken = stored.providerToken
            try CloudSessionVault.save(fresh)
            return fresh.accessToken
        } catch SupabaseAPI.Failure.sessionExpired {
            // The app or keyboard may have just rotated the single-use refresh token.
            if let latest = try CloudSessionVault.read(),
                latest.refreshToken != stored.refreshToken, !latest.needsRefresh
            {
                return latest.accessToken
            }
            throw SupabaseAPI.Failure.sessionExpired
        }
    }
}
