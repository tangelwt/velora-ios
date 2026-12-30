import Foundation
import Security
import StoreKit

public struct BackendAccountSnapshot: Codable, Sendable, Equatable {
    public let userId: String
    public let tier: String
    public let energyBalance: Int
    public let trialExpiresAt: String?
    public let subscriptionExpiresAt: String?

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case tier
        case energyBalance = "energy_balance"
        case trialExpiresAt = "trial_expires_at"
        case subscriptionExpiresAt = "subscription_expires_at"
    }
}

/// Conventional account model (owner decision 2026-12-25): the only
/// server account is the real Apple-linked account. Signed out, the
/// device is `guestLocal` — a purely local identity (`guest-local`
/// namespace on device); the backend keeps no guest row and issues no
/// session. Subscriptions ride the Apple transaction identity and are
/// mapped onto the real account at sign-in.
public enum BackendBootstrapResult: Sendable, Equatable {
    case account(BackendAccountSnapshot)
    /// No real account on this device. `previousUserID` is the stored
    /// session identity that was just dropped (a legacy guest row, or a
    /// real account the backend could not map from this device's
    /// transaction identity); its local namespace still needs merging
    /// into wherever the user lands next.
    case guestLocal(previousUserID: String?)
}

public enum BackendSessionError: Error, LocalizedError {
    case invalidResponse
    case accountChanged
    /// Server error_code IDENTITY_PROOF_REQUIRED: the account is bound to
    /// Apple/StoreKit and this device's proof was refused, even after one
    /// retry with a freshly fetched signed App Transaction. The user
    /// recovers by signing in with Apple again (link flow).
    case identityProofRequired
    /// The backend no longer supports guest sessions
    /// (error_code guest_not_supported), or an account-only endpoint was
    /// called signed out. Callers prompt sign-in instead of retrying.
    case guestNotSupported
    /// Free daily chat allowance exhausted (local counter or backend
    /// app_transaction_id counter). Callers prompt sign-in / subscribe.
    case freeChatLimitReached
    case freeChatResets(Date)
    case server(status: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The Velora server returned an invalid response."
        case .accountChanged:
            return "Your Velora account changed. Reopen this conversation before sending another message."
        case .identityProofRequired:
            return "Your Velora account needs Apple sign-in before it can continue on this device."
        case .guestNotSupported:
            return "Sign in with Apple to use this feature."
        case .freeChatLimitReached:
            return "Free daily chat limit reached."
        case .freeChatResets(let reset):
            return "Free daily chat limit reached. Resets " + reset.formatted(date: .abbreviated, time: .shortened)
        case .server(_, let message):
            return message
        }
    }
}

/// The Apple transaction identity for this app on this Apple Account:
/// stable across reinstalls, no Velora account needed. It is what the
/// backend keys guest free-chat counting and signed-out subscriptions
/// on, and what sign-in maps onto the real account.
public enum AppleTransactionIdentity {
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var appTransactionID: String?
    }
    private static let cache = Cache()

    public static var cachedAppTransactionID: String? {
        cache.lock.withLock { cache.appTransactionID }
    }

    public static func current() async -> (appTransactionID: String, signedAppTransaction: String)? {
        guard let verification = try? await AppTransaction.shared,
              case .verified(let transaction) = verification else { return nil }
        let id = transaction.appTransactionID
        cache.lock.withLock { cache.appTransactionID = id }
        return (id, verification.jwsRepresentation)
    }

    public static func appTransactionID() async -> String? {
        if let cachedAppTransactionID { return cachedAppTransactionID }
        return await current()?.appTransactionID
    }
}

public actor BackendSession {
    public static let shared = BackendSession()

    private struct BootstrapAttempt {
        let id: UUID
        let installationID: UUID
        let baseURL: URL
        let generation: UUID
        let task: Task<BackendBootstrapResult, Error>
    }

    private var attempt: BootstrapAttempt?
    private var rememberedInstallation: (id: UUID, generation: UUID)?

    /// UserDefaults key recording a dropped legacy-guest (or unmapped)
    /// session identity whose on-device namespace has not been merged
    /// yet. Written when bootstrap enters guest-local mode; the app
    /// layer performs the merge and clears it, so a bootstrap that
    /// happens deep inside a billing/chat retry cannot strand the data.
    public static let pendingLegacyMigrationKey = "velora.auth.pendingLegacyGuestMigrationUserID"

    public nonisolated static var pendingLegacyMigrationUserID: String? {
        UserDefaults.standard.string(forKey: pendingLegacyMigrationKey)
    }

    public nonisolated static func clearPendingLegacyMigration() {
        UserDefaults.standard.removeObject(forKey: pendingLegacyMigrationKey)
    }

    public func bootstrap(
        installationID: UUID,
        baseURL: URL = GatewayBaseURL.current,
        session: URLSession = .shared
    ) async throws -> BackendBootstrapResult {
        try await startBootstrap(installationID: installationID, baseURL: baseURL, session: session) {
            await AppleTransactionIdentity.current()
        }
    }

    func bootstrap(
        installationID: UUID,
        signedAppTransaction: String?,
        appTransactionID: String? = nil,
        baseURL: URL,
        session: URLSession
    ) async throws -> BackendBootstrapResult {
        try await startBootstrap(installationID: installationID, baseURL: baseURL, session: session) {
            guard let signedAppTransaction else { return nil }
            return (appTransactionID ?? "", signedAppTransaction)
        }
    }

    private func startBootstrap(
        installationID: UUID,
        baseURL: URL,
        session: URLSession,
        identity: @escaping @Sendable () async -> (appTransactionID: String, signedAppTransaction: String)?
    ) async throws -> BackendBootstrapResult {
        let generation = BackendCredentialStore.generation
        let hadStoredSession = BackendCredentialStore.userID?.isEmpty == false
        rememberedInstallation = (installationID, generation)
        if let attempt, attempt.installationID == installationID,
           attempt.baseURL == baseURL, attempt.generation == generation {
            return try await attempt.task.value
        }

        let id = UUID()
        let task = Task {
            defer { if attempt?.id == id { attempt = nil } }
            let payload = try await Self.requestSessionRecovering(
                installationID: installationID, identity: identity,
                baseURL: baseURL, session: session
            )
            guard attempt?.id == id, BackendCredentialStore.generation == generation else {
                throw BackendSessionError.accountChanged
            }
            switch payload {
            case .guestLocal(let downgradedStoredSession):
                // A 200 guest_local answer to a resume request must not
                // silently sign out a stored real account (2026-12-30:
                // link succeeded, the next bootstrap downgraded to
                // guest and cleared the session with no UI signal).
                // Preserve the session and surface recovery instead.
                // Legacy-guest refusals arrive as error codes, not this
                // path, and still clear below.
                if downgradedStoredSession && hadStoredSession {
                    throw BackendSessionError.identityProofRequired
                }
                // No account session is stored for a guest — ever. Any
                // stored identity was a legacy guest row (or an account
                // this device can no longer prove); drop it and record
                // its namespace for the app layer to merge locally.
                let previous = BackendCredentialStore.userID
                guard BackendCredentialStore.clear(
                    expected: generation, recordLegacy: true, remembering: installationID.uuidString.lowercased()
                ) else {
                    throw BackendSessionError.accountChanged
                }
                return BackendBootstrapResult.guestLocal(previousUserID: previous)
            case .account(let session):
                guard BackendCredentialStore.save(
                    token: session.sessionToken, userID: session.userId,
                    installationID: installationID.uuidString.lowercased(),
                    sessionInstallationID: session.installationId ?? installationID.uuidString.lowercased(),
                    generation: generation
                ) else { throw BackendSessionError.accountChanged }
                return BackendBootstrapResult.account(BackendAccountSnapshot(
                    userId: session.userId, tier: session.tier,
                    energyBalance: session.energyBalance,
                    trialExpiresAt: session.trialExpiresAt,
                    subscriptionExpiresAt: session.subscriptionExpiresAt
                ))
            }
        }
        attempt = BootstrapAttempt(
            id: id, installationID: installationID, baseURL: baseURL,
            generation: generation, task: task
        )
        return try await task.value
    }

    /// One session request. IDENTITY_PROOF_REQUIRED retries once with a
    /// freshly fetched App Transaction, then surfaces for the Apple
    /// sign-in recovery prompt. The legacy-guest refusals
    /// (guest_not_supported and its predecessors) are not errors in the
    /// conventional model: they resolve to guest-local mode.
    private static func requestSessionRecovering(
        installationID: UUID,
        identity: @escaping @Sendable () async -> (appTransactionID: String, signedAppTransaction: String)?,
        baseURL: URL,
        session: URLSession
    ) async throws -> SessionOutcome {
        let first = await identity()
        do {
            return try await requestSession(
                installationID: installationID, identity: first,
                baseURL: baseURL, session: session
            )
        } catch BackendSessionError.identityProofRequired {
            let retry = await identity()
            guard let retry, retry.signedAppTransaction != first?.signedAppTransaction else {
                throw BackendSessionError.identityProofRequired
            }
            return try await requestSession(
                installationID: installationID, identity: retry,
                baseURL: baseURL, session: session
            )
        }
    }

    private enum SessionOutcome: Sendable {
        case account(AccountSessionPayload)
        /// `downgradedStoredSession` is true only for a 200 guest_local
        /// payload (the server answered a resume as a guest), false for
        /// legacy-guest refusal error codes that must clear locally.
        case guestLocal(downgradedStoredSession: Bool)
    }

    private static func requestSession(
        installationID: UUID,
        identity: (appTransactionID: String, signedAppTransaction: String)?,
        baseURL: URL,
        session: URLSession
    ) async throws -> SessionOutcome {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/auth/session"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "installation_id": installationID.uuidString.lowercased(),
            // Current clients can store a guest credential; without this
            // flag the gateway's legacy-guest判定 treats bootstrap as a
            // pre-credential 1.0.0 client and answers guest_local even
            // for Apple-bound accounts.
            "guest_credential_supported": true
        ]
        if let identity, !identity.signedAppTransaction.isEmpty {
            body["signed_app_transaction"] = identity.signedAppTransaction
        }
        if let identity, !identity.appTransactionID.isEmpty {
            body["app_transaction_id"] = identity.appTransactionID
        }
        // Resume only while this device still holds a real-account session.
        // Sign-out clears that session, so the next launch stays guest-local.
        if BackendAuth.isSignedIn {
            body["resume_session"] = true
            BackendAuth.attach(to: &request)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BackendSessionError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            switch GatewayErrorPayload.errorCode(from: data)?.lowercased() {
            case "identity_proof_required":
                throw BackendSessionError.identityProofRequired
            case "guest_not_supported", "account_recovery_required",
                 "guest_credential_required":
                // Legacy guest identity refused: signed-out local mode,
                // not a recovery dead end. Local data is preserved by
                // the namespace merge the app layer runs next.
                return .guestLocal(downgradedStoredSession: false)
            default:
                throw BackendSessionError.server(
                    status: http.statusCode,
                    message: GatewayErrorPayload.message(from: data) ?? "Velora session failed (\(http.statusCode))."
                )
            }
        }

        let envelope = try JSONDecoder().decode(SessionEnvelope.self, from: data)
        guard let payload = envelope.data else {
            throw BackendSessionError.invalidResponse
        }
        // guest_local mode (or simply no session issued) means this
        // device has no real account yet: store nothing.
        let mode = (payload.mode ?? payload.accountType)?.lowercased()
        guard mode != "guest_local", payload.guestLocal != true,
              let token = payload.sessionToken, !token.isEmpty,
              let userId = payload.userId, !userId.isEmpty else {
            return .guestLocal(downgradedStoredSession: BackendAuth.isSignedIn)
        }
        return .account(AccountSessionPayload(
            sessionToken: token, userId: userId,
            installationId: payload.installationId,
            tier: payload.tier ?? "free",
            energyBalance: payload.energyBalance ?? 0,
            trialExpiresAt: payload.trialExpiresAt,
            subscriptionExpiresAt: payload.subscriptionExpiresAt
        ))
    }

    public nonisolated var credentialGeneration: UUID { BackendCredentialStore.generation }

    /// Adopts the session returned by /v1/auth/link. After sign-in the
    /// stored token/user/installation must point at the real account
    /// immediately, or every following request keeps presenting the
    /// signed-out (or abandoned) identity.
    public nonisolated func adoptLinkedSession(
        token: String, userId: String, installationId: String, expectedGeneration: UUID
    ) -> Bool {
        BackendCredentialStore.save(
            token: token, userID: userId, installationID: installationId,
            sessionInstallationID: installationId, generation: expectedGeneration, rotate: true
        )
    }

    public nonisolated func clearCredentials() {
        BackendCredentialStore.clear()
    }

    /// Re-bootstrap the current installation without reviving an earlier session.
    public func refresh(
        baseURL: URL = GatewayBaseURL.current,
        session: URLSession = .shared
    ) async throws -> BackendBootstrapResult {
        let generation = BackendCredentialStore.generation
        let recentInstallation = rememberedInstallation.flatMap { $0.generation == generation ? $0.id : nil }
        guard let installationID = recentInstallation ?? BackendCredentialStore.installationID.flatMap(UUID.init(uuidString:)) else {
            // Signed out with no remembered installation: guest-local is
            // the answer, not an error — there is no session to refresh.
            return .guestLocal(previousUserID: nil)
        }
        return try await bootstrap(installationID: installationID, baseURL: baseURL, session: session)
    }

    func recoverChatCredential(
        _ rejected: BackendChatCredential, baseURL: URL, session: URLSession
    ) async throws -> BackendChatCredential {
        let current = BackendCredentialStore.chatCredential
        guard rejected.mayReplay(with: current) else { throw BackendSessionError.accountChanged }
        if let authorization = current.authorization, authorization != rejected.authorization { return current }

        let result = try await refresh(baseURL: baseURL, session: session)
        if case .guestLocal = result {
            // The rejected token was a legacy guest session. The caller
            // retries once as a signed-out guest instead of failing.
            throw BackendSessionError.guestNotSupported
        }
        let refreshed = BackendCredentialStore.chatCredential
        guard rejected.mayReplay(with: refreshed) else { throw BackendSessionError.accountChanged }
        guard refreshed.authorization != nil else { throw BackendSessionError.invalidResponse }
        return refreshed
    }
}

private struct SessionEnvelope: Decodable {
    let data: SessionPayload?
}

/// Wire shape of /v1/auth/session. Every account field is optional:
/// in guest_local mode the backend issues no session at all.
struct SessionPayload: Decodable, Sendable {
    let mode: String?
    let accountType: String?
    let guestLocal: Bool?
    let sessionToken: String?
    let userId: String?
    let installationId: String?
    let tier: String?
    let energyBalance: Int?
    let trialExpiresAt: String?
    let subscriptionExpiresAt: String?

    enum CodingKeys: String, CodingKey {
        case mode
        case accountType = "account_type"
        case guestLocal = "guest_local"
        case sessionToken = "session_token"
        case userId = "user_id"
        case installationId = "installation_id"
        case tier
        case energyBalance = "energy_balance"
        case trialExpiresAt = "trial_expires_at"
        case subscriptionExpiresAt = "subscription_expires_at"
    }
}

private struct AccountSessionPayload: Sendable {
    let sessionToken: String
    let userId: String
    let installationId: String?
    let tier: String
    let energyBalance: Int
    let trialExpiresAt: String?
    let subscriptionExpiresAt: String?
}

struct BackendChatCredential: Sendable {
    let authorization: String?
    let userId: String?
    let generation: UUID

    func mayReplay(with credential: Self) -> Bool {
        generation == credential.generation && (userId == nil || userId == credential.userId)
    }
}

/// The account that was shown in the confirmation dialog. Do not keep
/// the bearer in view state. A new login, even to the same ID, invalidates it.
public struct AccountDeletionTarget: Equatable, Sendable {
    public let userID: String
    let generation: UUID

    public static var current: Self? {
        let session = BackendCredentialStore.chatCredential
        guard let userID = session.userId, !userID.isEmpty, session.authorization != nil else { return nil }
        return Self(userID: userID, generation: session.generation)
    }

    func authorization(for session: BackendChatCredential) throws -> String {
        guard session.generation == generation, session.userId == userID,
              let header = session.authorization else { throw BackendSessionError.accountChanged }
        return header
    }

    public func clearIfCurrent() -> Bool {
        BackendCredentialStore.clear(expected: generation, expectedUserID: userID)
    }
}

enum BackendCredentialStore {
    private static let service = "com.aipeini.velora.gateway-session"
    private static let tokenAccount = "bearer-token"
    private static let userAccount = "server-user-id"
    private static let installationAccount = "installation-id"
    private static let sessionInstallationAccount = "session-installation-id"
    private static let guestCredentialAccount = "guest-credential"

    private final class AuthorizationState: @unchecked Sendable {
        let lock = NSLock()
        var generation = UUID()
    }

    private static let state = AuthorizationState()

    static var token: String? { state.lock.withLock { read(account: tokenAccount) } }
    static var userID: String? { state.lock.withLock { read(account: userAccount) } }
    static var installationID: String? { state.lock.withLock { read(account: installationAccount) } }
    static var sessionInstallationID: String? {
        state.lock.withLock { read(account: sessionInstallationAccount) ?? read(account: installationAccount) }
    }
    static var generation: UUID { state.lock.withLock { state.generation } }

    static var chatCredential: BackendChatCredential {
        state.lock.withLock {
            let authorization = read(account: tokenAccount).flatMap { $0.isEmpty ? nil : "Bearer \($0)" }
            return BackendChatCredential(authorization: authorization, userId: read(account: userAccount), generation: state.generation)
        }
    }

    static func save(
        token: String, userID: String, installationID: String, sessionInstallationID: String,
        generation: UUID, rotate: Bool = false
    ) -> Bool {
        state.lock.withLock {
            guard state.generation == generation else { return false }
            // Invalidate all earlier bootstrap and retry attempts atomically.
            if rotate { state.generation = UUID() }
            guard write(installationID, account: installationAccount),
                  write(sessionInstallationID, account: sessionInstallationAccount),
                  write(userID, account: userAccount),
                  write(token, account: tokenAccount) else {
                // Never present a previous token with a newly written user ID.
                state.generation = UUID()
                delete(account: tokenAccount)
                delete(account: userAccount)
                delete(account: sessionInstallationAccount)
                return false
            }
            // A real session supersedes any legacy guest credential.
            delete(account: guestCredentialAccount)
            return true
        }
    }

    @discardableResult
    static func clear(
        expected: UUID? = nil, expectedUserID: String? = nil,
        recordLegacy: Bool = false, remembering installationID: String? = nil
    ) -> Bool {
        state.lock.withLock {
            if let expected, state.generation != expected { return false }
            if let expectedUserID, read(account: userAccount) != expectedUserID { return false }
            if let installationID { write(installationID, account: installationAccount) }
            // A partial Keychain write may leave a bearer without an owner.
            // Only migration needs an ID. Always invalidate the old session.
            if recordLegacy, let previous = read(account: userAccount), !previous.isEmpty {
                UserDefaults.standard.set(previous, forKey: BackendSession.pendingLegacyMigrationKey)
            }
            state.generation = UUID()
            delete(account: tokenAccount)
            delete(account: userAccount)
            delete(account: sessionInstallationAccount)
            // The legacy guest credential goes too: signed out is
            // guest-local now, and presenting it again could only
            // resurrect a guest row the backend no longer supports.
            delete(account: guestCredentialAccount)
            return true
        }
    }

    private static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private static func write(_ value: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            attributes.forEach { item[$0.key] = $0.value }
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    private static func delete(account: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ] as CFDictionary)
    }
}

enum GatewayErrorPayload {
    static func message(from data: Data) -> String? {
        decode(data)?.message
    }

    static func errorCode(from data: Data) -> String? {
        decode(data)?.errorCode
    }

    static func decode(_ data: Data) -> Payload? {
        try? JSONDecoder().decode(Payload.self, from: data)
    }

    struct Payload: Decodable {
        let code: Int?
        let message: String?
        let errorCode: String?

        enum CodingKeys: String, CodingKey {
            case code
            case message
            case errorCode = "error_code"
        }

        var isGuestNotSupported: Bool {
            errorCode?.lowercased() == "guest_not_supported"
        }

        var isFreeChatLimit: Bool {
            if code == 42910 || code == 429 { return true }
            guard let errorCode = errorCode?.lowercased() else { return false }
            return errorCode.contains("quota") || errorCode.contains("daily_limit")
                || errorCode.contains("chat_limit") || errorCode.contains("allowance")
        }

        var isSessionRejection: Bool {
            guard code == 401, let message else { return false }
            switch message {
            case "Bearer session token is required.", "Invalid session token.",
                 "Session token has expired.", "Session is no longer active.":
                return true
            default:
                return false
            }
        }
    }
}
