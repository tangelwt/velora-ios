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
    case server(status: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The Velora server returned an invalid response."
        case .server(_, let message):
            return message
        }
    }
}

public actor BackendSession {
    public static let shared = BackendSession()

    public func bootstrap(
        installationID: UUID,
        baseURL: URL = GatewayBaseURL.current,
        session: URLSession = .shared
    ) async throws -> BackendAccountSnapshot {
        let signedAppTransaction: String?
        if let verification = try? await AppTransaction.shared,
           case .verified = verification {
            signedAppTransaction = verification.jwsRepresentation
        } else {
            signedAppTransaction = nil
        }

        return try await bootstrap(
            installationID: installationID,
            signedAppTransaction: signedAppTransaction,
            baseURL: baseURL,
            session: session
        )
    }

    func bootstrap(
        installationID: UUID,
        signedAppTransaction: String?,
        baseURL: URL,
        session: URLSession
    ) async throws -> BackendAccountSnapshot {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/auth/session"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = ["installation_id": installationID.uuidString.lowercased()]
        if let signedAppTransaction, !signedAppTransaction.isEmpty {
            body["signed_app_transaction"] = signedAppTransaction
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BackendSessionError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw BackendSessionError.server(
                status: http.statusCode,
                message: GatewayErrorPayload.message(from: data) ?? "Velora session failed (\(http.statusCode))."
            )
        }

        let envelope = try JSONDecoder().decode(SessionEnvelope.self, from: data)
        guard let payload = envelope.data, !payload.sessionToken.isEmpty else {
            throw BackendSessionError.invalidResponse
        }
        BackendCredentialStore.save(
            token: payload.sessionToken,
            userID: payload.userId,
            installationID: installationID.uuidString.lowercased()
        )
        return BackendAccountSnapshot(
            userId: payload.userId,
            tier: payload.tier,
            energyBalance: payload.energyBalance,
            trialExpiresAt: payload.trialExpiresAt,
            subscriptionExpiresAt: nil
        )
    }

    public nonisolated func clearCredentials() {
        BackendCredentialStore.clear()
    }

    public func refresh(
        baseURL: URL = GatewayBaseURL.current,
        session: URLSession = .shared
    ) async throws -> BackendAccountSnapshot {
        guard let value = BackendCredentialStore.installationID,
              let installationID = UUID(uuidString: value) else {
            throw BackendSessionError.invalidResponse
        }
        return try await bootstrap(installationID: installationID, baseURL: baseURL, session: session)
    }
}

private struct SessionEnvelope: Decodable {
    let data: SessionPayload?
}

private struct SessionPayload: Decodable {
    let sessionToken: String
    let userId: String
    let tier: String
    let energyBalance: Int
    let trialExpiresAt: String?

    enum CodingKeys: String, CodingKey {
        case sessionToken = "session_token"
        case userId = "user_id"
        case tier
        case energyBalance = "energy_balance"
        case trialExpiresAt = "trial_expires_at"
    }
}

enum BackendCredentialStore {
    private static let service = "com.aipeini.velora.gateway-session"
    private static let tokenAccount = "bearer-token"
    private static let userAccount = "server-user-id"
    private static let installationAccount = "installation-id"

    static var token: String? { read(account: tokenAccount) }
    static var userID: String? { read(account: userAccount) }
    static var installationID: String? { read(account: installationAccount) }

    static func save(token: String, userID: String, installationID: String) {
        write(token, account: tokenAccount)
        write(userID, account: userAccount)
        write(installationID, account: installationAccount)
    }

    static func clear() {
        delete(account: tokenAccount)
        delete(account: userAccount)
        delete(account: installationAccount)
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

    private static func write(_ value: String, account: String) {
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
            SecItemAdd(item as CFDictionary, nil)
        }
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
        (try? JSONDecoder().decode(Payload.self, from: data))?.message
    }

    private struct Payload: Decodable { let message: String? }
}
