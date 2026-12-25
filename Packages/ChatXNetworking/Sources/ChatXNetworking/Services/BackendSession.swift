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

public enum BackendSessionError: Error, LocalizedError {
    case invalidResponse
    case accountChanged
    /// Server error_code IDENTITY_PROOF_REQUIRED: the account is bound to
    /// Apple/StoreKit and guest-style login was refused, even after one
    /// retry with a freshly fetched signed App Transaction.
    case identityProofRequired
    /// Server error_code ACCOUNT_RECOVERY_REQUIRED: a legacy asset-holding
    /// guest account is locked pending account recovery.
    case accountRecoveryRequired
    /// Server error_code GUEST_CREDENTIAL_REQUIRED: the account is bound to
    /// a guest credential this device could not present.
    case guestCredentialRequired
    case server(status: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The Velora server returned an invalid response."
        case .accountChanged:
            return "Your Velora account changed. Reopen this conversation before sending another message."
        case .identityProofRequired, .accountRecoveryRequired, .guestCredentialRequired:
            return "Your Velora account needs recovery before it can sign in on this device."
        case .server(_, let message):
            return message
        }
    }
}

public actor BackendSession {
    public static let shared = BackendSession()

    private struct BootstrapAttempt {
        let id: UUID
        let installationID: UUID
        let baseURL: URL
        let generation: UUID
        let isGuestRecovery: Bool
        let task: Task<BackendAccountSnapshot, Error>
    }

    private var attempt: BootstrapAttempt?
    private var rememberedInstallation: (id: UUID, generation: UUID)?

    public func bootstrap(
        installationID: UUID,
        baseURL: URL = GatewayBaseURL.current,
        session: URLSession = .shared
    ) async throws -> BackendAccountSnapshot {
        try await startBootstrap(installationID: installationID, baseURL: baseURL, session: session) {
            guard let verification = try? await AppTransaction.shared, case .verified = verification else { return nil }
            return verification.jwsRepresentation
        }
    }

    func bootstrap(
        installationID: UUID,
        signedAppTransaction: String?,
        baseURL: URL,
        session: URLSession
    ) async throws -> BackendAccountSnapshot {
        try await startBootstrap(installationID: installationID, baseURL: baseURL, session: session) {
            signedAppTransaction
        }
    }

    /// Exchanges the user's Sign in with Apple proof for a credential on the
    /// account already associated with this installation.
    public func recoverGuestCredential(
        installationID: UUID,
        identityToken: String,
        baseURL: URL = GatewayBaseURL.current,
        session: URLSession = .shared
    ) async throws -> BackendAccountSnapshot {
        guard !identityToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BackendSessionError.identityProofRequired
        }
        return try await startBootstrap(
            installationID: installationID, baseURL: baseURL, session: session, identityToken: identityToken
        ) { nil }
    }

    private func startBootstrap(
        installationID: UUID,
        baseURL: URL,
        session: URLSession,
        identityToken: String? = nil,
        appTransaction: @escaping @Sendable () async -> String?
    ) async throws -> BackendAccountSnapshot {
        let generation = BackendCredentialStore.generation
        rememberedInstallation = (installationID, generation)
        if let attempt, attempt.installationID == installationID, attempt.baseURL == baseURL, attempt.generation == generation {
            guard identityToken != nil else { return try await attempt.task.value }
            guard !attempt.isGuestRecovery else { throw BackendSessionError.accountChanged }
            // A foreground bootstrap may already be in flight. Let it finish
            // before exchanging the proof, which invalidates existing sessions.
            do {
                _ = try await attempt.task.value
            } catch let error as BackendSessionError {
                switch error {
                case .identityProofRequired, .guestCredentialRequired: break
                default: throw error
                }
            }
            guard BackendCredentialStore.generation == generation else { throw BackendSessionError.accountChanged }
            return try await startBootstrap(
                installationID: installationID, baseURL: baseURL, session: session,
                identityToken: identityToken, appTransaction: appTransaction
            )
        }

        let id = UUID()
        let task = Task {
            defer { if attempt?.id == id { attempt = nil } }
            let payload: SessionPayload
            if let identityToken {
                let migration = try await Self.requestGuestCredential(
                    installationID: installationID, identityToken: identityToken, baseURL: baseURL, session: session
                )
                guard attempt?.id == id, BackendCredentialStore.generation == generation else {
                    throw BackendSessionError.accountChanged
                }
                // Persist the one-time secret before login so a transient
                // session request failure does not strand the recovered account.
                guard BackendCredentialStore.saveGuestCredential(migration.credential, generation: generation) else {
                    throw BackendSessionError.invalidResponse
                }
                payload = try await Self.requestBoundGuestSession(
                    installationID: installationID, guestCredential: migration.credential,
                    baseURL: baseURL, session: session
                )
                guard payload.userId == migration.userID else { throw BackendSessionError.accountChanged }
            } else {
                payload = try await Self.requestSessionRecovering(
                    installationID: installationID, appTransaction: appTransaction,
                    baseURL: baseURL, session: session
                )
            }
            guard attempt?.id == id, BackendCredentialStore.save(
                token: payload.sessionToken, userID: payload.userId,
                installationID: installationID.uuidString.lowercased(),
                sessionInstallationID: payload.installationId ?? installationID.uuidString.lowercased(),
                guestCredential: payload.guestCredential, generation: generation
            ) else { throw BackendSessionError.accountChanged }
            return BackendAccountSnapshot(
                userId: payload.userId, tier: payload.tier, energyBalance: payload.energyBalance,
                trialExpiresAt: payload.trialExpiresAt, subscriptionExpiresAt: nil
            )
        }
        attempt = BootstrapAttempt(
            id: id, installationID: installationID, baseURL: baseURL, generation: generation,
            isGuestRecovery: identityToken != nil, task: task
        )
        return try await task.value
    }

    /// One session request, with the error_code recovery paths from the
    /// guest-credential contract. Never falls back to a silent new guest:
    /// IDENTITY_PROOF_REQUIRED can retry with refreshed StoreKit proof or a
    /// saved guest credential. GUEST_CREDENTIAL_REQUIRED retries once if a
    /// stored credential appeared since the first attempt, and
    /// ACCOUNT_RECOVERY_REQUIRED surfaces immediately for the recovery UI.
    private static func requestSessionRecovering(
        installationID: UUID,
        appTransaction: @escaping @Sendable () async -> String?,
        baseURL: URL,
        session: URLSession
    ) async throws -> SessionPayload {
        let credential = BackendCredentialStore.guestCredential
        let transaction = await appTransaction()
        do {
            return try await requestSession(
                installationID: installationID, signedAppTransaction: transaction,
                guestCredential: credential, baseURL: baseURL, session: session
            )
        } catch BackendSessionError.identityProofRequired {
            let retryTransaction = await appTransaction()
            if let retryTransaction, !retryTransaction.isEmpty, retryTransaction != transaction {
                do {
                    return try await requestSession(
                        installationID: installationID, signedAppTransaction: retryTransaction,
                        guestCredential: credential, baseURL: baseURL, session: session
                    )
                } catch BackendSessionError.identityProofRequired {
                    // Apple-linked accounts can authenticate with their bound guest credential.
                }
            }
            guard transaction?.isEmpty == false || retryTransaction?.isEmpty == false,
                  let credential else {
                throw BackendSessionError.identityProofRequired
            }
            return try await requestBoundGuestSession(
                installationID: installationID,
                guestCredential: credential, baseURL: baseURL, session: session
            )
        } catch BackendSessionError.guestCredentialRequired {
            guard credential == nil, let stored = BackendCredentialStore.guestCredential else {
                throw BackendSessionError.guestCredentialRequired
            }
            return try await requestSession(
                installationID: installationID, signedAppTransaction: transaction,
                guestCredential: stored, baseURL: baseURL, session: session
            )
        }
    }

    static func requestGuestCredential(
        installationID: UUID,
        identityToken: String,
        baseURL: URL,
        session: URLSession
    ) async throws -> GuestCredentialMigration {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/auth/guest-credential/migrate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "installation_id": installationID.uuidString.lowercased(),
            "guest_credential_supported": true,
            "identity_token": identityToken
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw BackendSessionError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            if GatewayErrorPayload.errorCode(from: data) == "GUEST_MIGRATION_PROOF_REQUIRED" {
                throw BackendSessionError.identityProofRequired
            }
            throw BackendSessionError.server(
                status: http.statusCode,
                message: GatewayErrorPayload.message(from: data) ?? "Velora account recovery failed (\(http.statusCode))."
            )
        }
        let envelope = try JSONDecoder().decode(GuestCredentialMigrationEnvelope.self, from: data)
        guard envelope.code == 0, let migration = envelope.data,
              !migration.userID.isEmpty, !migration.credential.isEmpty, migration.isBound,
              UUID(uuidString: migration.installationID) == installationID else {
            throw BackendSessionError.invalidResponse
        }
        return migration
    }

    static func requestBoundGuestSession(
        installationID: UUID,
        guestCredential: String,
        baseURL: URL,
        session: URLSession
    ) async throws -> SessionPayload {
        let payload = try await requestSession(
            installationID: installationID, signedAppTransaction: nil, guestCredential: guestCredential,
            baseURL: baseURL, session: session
        )
        // An existing bound account returns no replacement credential.
        guard payload.guestCredentialBound == true, payload.guestCredential == nil,
              payload.installationId.flatMap(UUID.init(uuidString:)) == installationID else {
            throw BackendSessionError.identityProofRequired
        }
        return payload
    }

    private static func requestSession(
        installationID: UUID,
        signedAppTransaction: String?,
        guestCredential: String?,
        baseURL: URL,
        session: URLSession
    ) async throws -> SessionPayload {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/auth/session"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "installation_id": installationID.uuidString.lowercased(),
            "guest_credential_supported": true
        ]
        if let signedAppTransaction, !signedAppTransaction.isEmpty {
            body["signed_app_transaction"] = signedAppTransaction
        }
        if let guestCredential, !guestCredential.isEmpty {
            body["guest_credential"] = guestCredential
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BackendSessionError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            switch GatewayErrorPayload.errorCode(from: data) {
            case "IDENTITY_PROOF_REQUIRED":
                throw BackendSessionError.identityProofRequired
            case "ACCOUNT_RECOVERY_REQUIRED":
                throw BackendSessionError.accountRecoveryRequired
            case "GUEST_CREDENTIAL_REQUIRED":
                throw BackendSessionError.guestCredentialRequired
            default:
                throw BackendSessionError.server(
                    status: http.statusCode,
                    message: GatewayErrorPayload.message(from: data) ?? "Velora session failed (\(http.statusCode))."
                )
            }
        }

        let envelope = try JSONDecoder().decode(SessionEnvelope.self, from: data)
        guard let payload = envelope.data, !payload.sessionToken.isEmpty else {
            throw BackendSessionError.invalidResponse
        }
        return payload
    }

    /// Adopts the session returned by /v1/auth/link. After an account
    /// switch the stored token/user/installation must point at the
    /// switched-to account immediately, or every following request (and
    /// the next bootstrap) keeps presenting the abandoned guest identity.
    public func adoptLinkedSession(
        token: String, userId: String, installationId: String
    ) -> Bool {
        let generation = BackendCredentialStore.generation
        rememberedInstallation = UUID(uuidString: installationId).map { ($0, generation) }
        return BackendCredentialStore.save(
            token: token, userID: userId,
            installationID: installationId,
            sessionInstallationID: installationId,
            generation: generation
        )
    }

    public nonisolated func clearCredentials() {
        BackendCredentialStore.clear()
    }

    /// Stores a guest credential obtained through account recovery. The
    /// next bootstrap presents it automatically.
    public nonisolated func storeGuestCredential(_ credential: String) {
        BackendCredentialStore.saveGuestCredential(credential)
    }

    /// Drops the stored guest credential. Only for account deletion: the
    /// credential is the account's only proof on this device, so clearing
    /// it on ordinary sign-out would lock a credential-bound guest out.
    public nonisolated func clearGuestCredential() {
        BackendCredentialStore.clearGuestCredential()
    }

    public func refresh(
        baseURL: URL = GatewayBaseURL.current,
        session: URLSession = .shared
    ) async throws -> BackendAccountSnapshot {
        let generation = BackendCredentialStore.generation
        let recentInstallation = rememberedInstallation.flatMap { $0.generation == generation ? $0.id : nil }
        guard let installationID = recentInstallation ?? BackendCredentialStore.installationID.flatMap(UUID.init(uuidString:)) else {
            throw BackendSessionError.invalidResponse
        }
        return try await bootstrap(installationID: installationID, baseURL: baseURL, session: session)
    }

    func recoverChatCredential(
        _ rejected: BackendChatCredential, baseURL: URL, session: URLSession
    ) async throws -> BackendChatCredential {
        let current = BackendCredentialStore.chatCredential
        guard rejected.mayReplay(with: current) else { throw BackendSessionError.accountChanged }
        if let authorization = current.authorization, authorization != rejected.authorization { return current }

        _ = try await refresh(baseURL: baseURL, session: session)
        let refreshed = BackendCredentialStore.chatCredential
        guard rejected.mayReplay(with: refreshed) else { throw BackendSessionError.accountChanged }
        guard refreshed.authorization != nil else { throw BackendSessionError.invalidResponse }
        return refreshed
    }
}

private struct GuestCredentialMigrationEnvelope: Decodable {
    let code: Int
    let data: GuestCredentialMigration?
}

struct GuestCredentialMigration: Decodable, Sendable {
    let userID: String
    let installationID: String
    let credential: String
    let isBound: Bool

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case installationID = "installation_id"
        case credential = "guest_credential"
        case isBound = "guest_credential_bound"
    }
}

private struct SessionEnvelope: Decodable {
    let data: SessionPayload?
}

struct SessionPayload: Decodable, Sendable {
    let sessionToken: String
    let userId: String
    let installationId: String?
    let tier: String
    let energyBalance: Int
    let trialExpiresAt: String?
    /// Plaintext guest credential, returned only in the response that
    /// issues it. Must be persisted to the Keychain immediately.
    let guestCredential: String?
    let guestCredentialBound: Bool?

    enum CodingKeys: String, CodingKey {
        case sessionToken = "session_token"
        case userId = "user_id"
        case installationId = "installation_id"
        case tier
        case energyBalance = "energy_balance"
        case trialExpiresAt = "trial_expires_at"
        case guestCredential = "guest_credential"
        case guestCredentialBound = "guest_credential_bound"
    }
}

struct BackendChatCredential: Sendable {
    let authorization: String?
    let userId: String?
    let generation: UUID

    func mayReplay(with credential: Self) -> Bool {
        generation == credential.generation && (userId == nil || userId == credential.userId)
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

    /// Guest credential bound to this device's guest account, if any.
    /// Same Keychain service/accessibility as the device identity, so it
    /// survives uninstall/reinstall on this device.
    static var guestCredential: String? {
        state.lock.withLock { read(account: guestCredentialAccount).flatMap { $0.isEmpty ? nil : $0 } }
    }

    @discardableResult
    static func saveGuestCredential(_ credential: String, generation: UUID? = nil) -> Bool {
        state.lock.withLock {
            guard generation == nil || state.generation == generation else { return false }
            return write(credential, account: guestCredentialAccount)
        }
    }

    static func clearGuestCredential() {
        state.lock.withLock { delete(account: guestCredentialAccount) }
    }

    static var chatCredential: BackendChatCredential {
        state.lock.withLock {
            let authorization = read(account: tokenAccount).flatMap { $0.isEmpty ? nil : "Bearer \($0)" }
            return BackendChatCredential(authorization: authorization, userId: read(account: userAccount), generation: state.generation)
        }
    }

    static func save(
        token: String, userID: String, installationID: String, sessionInstallationID: String,
        guestCredential: String? = nil, generation: UUID
    ) -> Bool {
        state.lock.withLock {
            guard state.generation == generation else { return false }
            write(token, account: tokenAccount)
            write(userID, account: userAccount)
            write(installationID, account: installationAccount)
            write(sessionInstallationID, account: sessionInstallationAccount)
            if let guestCredential, !guestCredential.isEmpty {
                write(guestCredential, account: guestCredentialAccount)
            }
            return true
        }
    }

    static func clear() {
        state.lock.withLock {
            state.generation = UUID()
            delete(account: tokenAccount)
            delete(account: userAccount)
            delete(account: installationAccount)
            delete(account: sessionInstallationAccount)
            // The guest credential deliberately survives sign-out: it is the
            // only proof a credential-bound guest account has on this
            // device, and deleting it would force account recovery. It is
            // removed only on account deletion (clearGuestCredential).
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
