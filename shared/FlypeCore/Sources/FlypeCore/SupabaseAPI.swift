import Foundation

public struct CloudSession: Codable, Sendable {
    public struct User: Codable, Sendable {
        public struct Metadata: Codable, Sendable { public let provider: String? }
        enum CodingKeys: String, CodingKey {
            case id, email
            case metadata = "app_metadata"
        }
        public let id: UUID
        public let email: String?
        public let metadata: Metadata?
    }
    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case providerRefreshToken = "provider_refresh_token"
        case providerToken = "provider_token"
        case user, savedAt
    }
    public let accessToken: String
    public let refreshToken: String
    public let expiresIn: Double
    public let user: User
    public var savedAt: Date? = Date()
    /// Only sign-in responses contain it. Apple requires revoking this token when deleting an account.
    public var providerRefreshToken: String?
    public var providerToken: String?
    public var appleRevocationToken: (value: String, hint: String)? {
        if let value = providerRefreshToken, !value.isEmpty { return (value, "refresh_token") }
        if let value = providerToken, !value.isEmpty { return (value, "access_token") }
        return nil
    }
    public var needsRefresh: Bool { Date().timeIntervalSince(savedAt ?? .distantPast) > expiresIn - 90 }
}
/// The opt-in stays on this device, so a new device never starts sending text on its own.
public enum CloudCleanup {
    public static let consentKey = "cloudCleanupConsent"
    public static func isEnabled(defaults: UserDefaults = FlypePreferences.defaults) -> Bool {
        defaults.bool(forKey: consentKey)
    }
}
/// The opt-in stays on this device, so a new device never starts sending audio on its own.
public enum CloudSpeech {
    public static let consentKey = "cloudSpeechConsent"
    public static func isEnabled(defaults: UserDefaults = FlypePreferences.defaults) -> Bool {
        defaults.bool(forKey: consentKey)
    }
}
public struct CloudDictionary: Codable, Sendable {
    public let revision: Int
    public let entries: [PersonalDictionaryEntry]
    public let applied: Bool?
}
public struct SupabaseAPI: Sendable {
    public static let projectURL = URL(string: "https://leystmzdybimmbaruywp.supabase.co")!
    public static let publicKey = "sb_publishable_2zHoQOrrV-v1zqaDNUmbwQ_WYSF4j2V"
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }
    public enum Failure: LocalizedError {
        case unauthorized, sessionExpired, rejected, unavailable, setupRequired, appleRevocationUnavailable
        case subscriptionCancellationUnavailable, purchaseOwnedElsewhere
        case limitReached, weeklyLimitReached
        /// Both limits keep the original text and are explained to the person instead of a generic error.
        public var isLimit: Bool { self == .limitReached || self == .weeklyLimitReached }
        public var errorDescription: String? {
            switch self {
            case .appleRevocationUnavailable:
                "Die Apple-Verknüpfung konnte nicht aufgehoben werden. Dein Konto wurde nicht gelöscht. Bitte versuche es später erneut."
            case .purchaseOwnedElsewhere:
                "Dieses Abo gehört zu einem anderen Flype-Konto. Melde dich mit dem Konto an, mit dem du Flype Pro abgeschlossen hast."
            case .subscriptionCancellationUnavailable:
                "Dein Abo konnte nicht beendet werden. Dein Konto wurde nicht gelöscht. Bitte versuche es später erneut."
            case .limitReached:
                "Das Limit für die Cloud-Bereinigung ist gerade erreicht. Dein Originaltext ist bereit."
            case .weeklyLimitReached:
                "Deine kostenlosen Bereinigungen für diese Woche sind aufgebraucht. Dein Originaltext ist bereit."
            case .unauthorized: "Bitte melde dich erneut an. Deine lokalen Begriffe bleiben erhalten."
            case .sessionExpired:
                "Deine Anmeldung ist abgelaufen. Bitte melde dich erneut an. Deine lokalen Begriffe bleiben erhalten."
            case .rejected:
                "Der Server hat die Anfrage abgelehnt. Deine Begriffe bleiben auf diesem Gerät verfügbar."
            case .unavailable:
                "Die Verbindung ist gerade nicht möglich. Deine Begriffe bleiben auf diesem Gerät verfügbar."
            case .setupRequired:
                "Die Anmeldung oder Synchronisierung wird noch eingerichtet. Bitte versuche es später erneut."
            }
        }
    }
    public func authorizationURL(provider: String, callback: String, challenge: String) -> URL {
        var url = URLComponents(
            url: Self.projectURL.appendingPathComponent("auth/v1/authorize"), resolvingAgainstBaseURL: false)!
        url.queryItems = [
            URLQueryItem(name: "provider", value: provider), URLQueryItem(name: "redirect_to", value: callback),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "s256"),
        ]
        return url.url!
    }
    public func exchange(code: String, verifier: String) async throws -> CloudSession {
        try await request(path: "auth/v1/token?grant_type=pkce", body: ["auth_code": code, "code_verifier": verifier])
    }
    public func refresh(token: String) async throws -> CloudSession {
        do {
            return try await request(path: "auth/v1/token?grant_type=refresh_token", body: ["refresh_token": token])
        } catch Failure.rejected, Failure.unauthorized {
            // A revoked or already used refresh token cannot succeed on a later attempt.
            throw Failure.sessionExpired
        }
    }
    public func logout(token: String) async throws {
        let _: Empty = try await request(path: "auth/v1/logout?scope=local", token: token, body: [:])
    }
    public func deleteAccount(token: String) async throws {
        struct Result: Decodable { let deleted: Bool }
        let result: Result = try await request(path: "rest/v1/rpc/flype_delete_account", token: token, body: [:])
        guard result.deleted else { throw Failure.rejected }
    }
    /// Never discard the account (and its only revocation credentials) after a failed Apple request.
    /// A Stripe subscription ends first, because nobody could cancel it once the account is gone.
    public func deleteAccount(session: CloudSession) async throws {
        let usesApple = session.user.metadata?.provider == "apple"
        if usesApple, session.appleRevocationToken == nil { throw Failure.appleRevocationUnavailable }
        try await cancelSubscriptions(token: session.accessToken)
        if usesApple, let credential = session.appleRevocationToken {
            do {
                let _: Empty = try await request(
                    path: "functions/v1/revoke-apple-token", token: session.accessToken,
                    body: ["provider_token": credential.value, "token_type_hint": credential.hint])
            } catch { throw Failure.appleRevocationUnavailable }
        }
        try await deleteAccount(token: session.accessToken)
    }
    public func subscriptionStatus(token: String) async throws -> SubscriptionStatus {
        try await request(path: "rest/v1/rpc/flype_subscription_status", token: token, body: [:])
    }
    /// A Stripe page to open in the browser: checkout for a plan, or the customer portal without one.
    /// The server answers with the portal instead of a checkout while a subscription runs.
    public func billingPage(token: String, period: BillingPeriod?) async throws -> URL {
        struct Result: Decodable { let url: URL }
        let body = period.map { ["action": "checkout", "period": $0.rawValue] } ?? ["action": "portal"]
        let result: Result = try await request(path: "functions/v1/billing", token: token, body: body)
        guard Self.isStripePage(result.url) else { throw Failure.rejected }
        return result.url
    }
    static func isStripePage(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host() else { return false }
        return host == "stripe.com" || host.hasSuffix(".stripe.com")
    }
    /// Reports an App Store transaction. The server checks it with Apple and answers with the new status.
    public func verifyAppStorePurchase(token: String, transactionID: UInt64) async throws -> SubscriptionStatus {
        try await request(
            path: "functions/v1/app-store-verify", token: token, body: ["transactionId": String(transactionID)])
    }
    /// Ends every Stripe subscription of the account right away. Without the billing function deployed,
    /// no subscription can exist.
    public func cancelSubscriptions(token: String) async throws {
        struct Result: Decodable { let canceled: Int }
        do {
            let _: Result = try await request(path: "functions/v1/billing", token: token, body: ["action": "cancel"])
        } catch Failure.setupRequired {
            return
        } catch { throw Failure.subscriptionCancellationUnavailable }
    }
    public func readDictionary(token: String) async throws -> CloudDictionary {
        try await request(path: "rest/v1/rpc/flype_read_dictionary", token: token, body: [:])
    }
    public func writeDictionary(token: String, revision: Int, entries: [PersonalDictionaryEntry]) async throws
        -> CloudDictionary
    {
        struct Write: Encodable {
            enum CodingKeys: String, CodingKey {
                case expectedRevision = "expected_revision"
                case entries = "p_entries"
            }
            let expectedRevision: Int
            let entries: [PersonalDictionaryEntry]
        }
        return try await send(
            path: "rest/v1/rpc/flype_write_dictionary", token: token,
            data: JSONEncoder().encode(Write(expectedRevision: revision, entries: entries)))
    }
    public func readSettings(token: String) async throws -> CloudSettings {
        try await request(path: "rest/v1/rpc/flype_read_settings", token: token, body: [:])
    }
    public func writeSettings(token: String, revision: Int, settings: SyncedSettings) async throws -> CloudSettings {
        struct Write: Encodable {
            enum CodingKeys: String, CodingKey {
                case expectedRevision = "expected_revision"
                case settings = "p_settings"
            }
            let expectedRevision: Int
            let settings: SyncedSettings
        }
        return try await send(
            path: "rest/v1/rpc/flype_write_settings", token: token,
            data: JSONEncoder().encode(Write(expectedRevision: revision, settings: settings)))
    }
    public func cleanDictation(
        token: String, text: String, terms: [String], language: FlypeLanguage, context: String? = nil,
        following: String? = nil, soundAlikes: [DictionarySoundAlike] = []
    ) async throws -> String {
        struct Request: Encodable {
            let text: String
            let terms: [String]
            let language: String
            let context: String?
            let following: String?
            let soundAlikes: [DictionarySoundAlike]?
        }
        struct Result: Decodable { let text: String }
        let result: Result = try await send(
            path: "functions/v1/cloud-cleanup", token: token,
            data: JSONEncoder().encode(
                Request(
                    text: text, terms: terms, language: language.rawValue, context: context, following: following,
                    soundAlikes: soundAlikes.isEmpty ? nil : soundAlikes)),
            // The app keeps the original text after this, so waiting longer would only delay it.
            timeout: 10)
        return result.text
    }
    /// Opens the connection and wakes the cleanup function while someone is still speaking.
    /// Sends no token and no text; the function answers 405 without counting anything.
    public func warmCleanup() async {
        var request = URLRequest(url: Self.projectURL.appendingPathComponent("functions/v1/cloud-cleanup"))
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        request.setValue(Self.publicKey, forHTTPHeaderField: "apikey")
        _ = try? await session.data(for: request)
    }
    /// Opens the connection and wakes the transcription function while someone is still speaking.
    public func warmTranscribe() async {
        var request = URLRequest(url: Self.projectURL.appendingPathComponent("functions/v1/cloud-transcribe"))
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        request.setValue(Self.publicKey, forHTTPHeaderField: "apikey")
        _ = try? await session.data(for: request)
    }
    /// Uploads audio to the cloud transcription Edge Function (OpenAI gpt-4o-transcribe).
    public func transcribeDictation(
        token: String, audio: Data, filename: String = "dictation.m4a", mimeType: String = "audio/mp4",
        language: FlypeLanguage, duration: TimeInterval
    ) async throws -> String {
        struct Result: Decodable { let text: String }
        let boundary = "FlypeBoundary-\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
        append("\(language.rawValue)\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"duration\"\r\n\r\n")
        append(String(format: "%.2f", max(0, duration)) + "\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: \(mimeType)\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: Self.projectURL.appendingPathComponent("functions/v1/cloud-transcribe"))
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 30
        request.setValue(Self.publicKey, forHTTPHeaderField: "apikey")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (responseData, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.unavailable }
        if status == 401 { throw Failure.unauthorized }
        if status == 400 { throw Failure.rejected }
        if status == 404 { throw Failure.setupRequired }
        if status == 429 {
            let scope = (try? JSONDecoder().decode(LimitBody.self, from: responseData))?.scope
            throw scope == "week" ? Failure.weeklyLimitReached : Failure.limitReached
        }
        guard (200...299).contains(status) else { throw Failure.unavailable }
        return try JSONDecoder().decode(Result.self, from: responseData).text
    }
    private struct Empty: Decodable {}
    private struct LimitBody: Decodable { let scope: String? }
    private func request<T: Decodable>(path: String, token: String? = nil, body: [String: String]) async throws -> T {
        try await send(path: path, token: token, data: JSONEncoder().encode(body))
    }
    private func send<T: Decodable>(path: String, token: String?, data: Data, timeout: TimeInterval = 20) async throws
        -> T
    {
        var request = URLRequest(url: URL(string: path, relativeTo: Self.projectURL.appendingPathComponent("/"))!)
        request.httpMethod = "POST"
        request.httpBody = data
        request.timeoutInterval = timeout
        request.setValue(Self.publicKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (responseData, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.unavailable }
        if status == 401 { throw Failure.unauthorized }
        if status == 400 { throw Failure.rejected }
        if status == 404 { throw Failure.setupRequired }
        if status == 409 { throw Failure.purchaseOwnedElsewhere }
        if status == 429 {
            let scope = (try? JSONDecoder().decode(LimitBody.self, from: responseData))?.scope
            throw scope == "week" ? Failure.weeklyLimitReached : Failure.limitReached
        }
        guard (200...299).contains(status) else { throw Failure.unavailable }
        return try JSONDecoder().decode(T.self, from: responseData.isEmpty ? Data("{}".utf8) : responseData)
    }
}

/// Deletion confirmation belongs to one account, independently of transient UI messages.
public struct AccountDeletionConfirmation: Sendable {
    private var requestedAccount: UUID?
    private var confirmedAccount: UUID?
    public init() {}
    public mutating func request(for account: UUID) {
        requestedAccount = account
        confirmedAccount = nil
    }
    public mutating func signedIn(account: UUID, provider: String?) {
        confirmedAccount = provider == "apple" && requestedAccount == account ? account : nil
        requestedAccount = nil
    }
    public func isConfirmed(for account: UUID) -> Bool { confirmedAccount == account }
}
