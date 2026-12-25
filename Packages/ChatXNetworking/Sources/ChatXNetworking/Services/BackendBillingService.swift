import Foundation

public struct BackendQuotaSnapshot: Codable, Sendable, Equatable {
    public struct Values: Codable, Sendable, Equatable {
        public let totalImages: Int
        public let ttsMessages: Int

        enum CodingKeys: String, CodingKey {
            case totalImages = "total_images"
            case ttsMessages = "tts_messages"
        }
    }

    public let tier: String
    public let month: String
    public let energyBalance: Int
    public let allowances: Values
    public let usage: Values
    public let remaining: Values

    enum CodingKeys: String, CodingKey {
        case tier, month, allowances, usage, remaining
        case energyBalance = "energy_balance"
    }
}

public protocol BillingService: Sendable {
    func account() async throws -> BackendAccountSnapshot
    func quota() async throws -> BackendQuotaSnapshot
    func sync(signedTransaction: String) async throws -> BackendAccountSnapshot
    func debit(amount: Int, reason: String, referenceID: String) async throws -> BackendAccountSnapshot
}

public final class BackendBillingService: BillingService, Sendable {
    private let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = GatewayBaseURL.current, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    public func account() async throws -> BackendAccountSnapshot {
        // Energy/wallet belongs to the real account only; signed out
        // there is no wallet to read (balance displays as 0).
        guard BackendAuth.isSignedIn else { throw BackendSessionError.guestNotSupported }
        return try await request(path: "v1/wallet", method: "GET", body: nil)
    }

    public func quota() async throws -> BackendQuotaSnapshot {
        guard BackendAuth.isSignedIn else { throw BackendSessionError.guestNotSupported }
        return try await request(path: "v1/quota", method: "GET", body: nil)
    }

    public func sync(signedTransaction: String) async throws -> BackendAccountSnapshot {
        // Subscribing signed out is supported: the transaction identity
        // is the owner until sign-in maps it onto the real account.
        var body: [String: Any] = ["signed_transaction": signedTransaction]
        if let identity = await AppleTransactionIdentity.current() {
            body["app_transaction_id"] = identity.appTransactionID
            body["signed_app_transaction"] = identity.signedAppTransaction
        }
        return try await request(path: "v1/iap/sync", method: "POST", body: body, allowSignedOut: true)
    }

    public func debit(amount: Int, reason: String, referenceID: String) async throws -> BackendAccountSnapshot {
        guard BackendAuth.isSignedIn else { throw BackendSessionError.guestNotSupported }
        return try await request(path: "v1/wallet/debit", method: "POST", body: [
            "amount": amount,
            "reason": reason,
            "reference_id": referenceID
        ])
    }

    private func request<T: Decodable>(
        path: String,
        method: String,
        body: [String: Any]?,
        canRefreshSession: Bool = true,
        allowSignedOut: Bool = false
    ) async throws -> T {
        var urlRequest = URLRequest(url: baseURL.appendingPathComponent(path))
        urlRequest.httpMethod = method
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        BackendAuth.attach(to: &urlRequest)
        if let body { urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body) }
        urlRequest.timeoutInterval = 20

        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw BackendSessionError.invalidResponse
        }
        if http.statusCode == 401, canRefreshSession {
            let result = try await BackendSession.shared.refresh(baseURL: baseURL, session: session)
            if case .guestLocal = result {
                // Signed-out subscription sync stays on the Apple
                // transaction identity. Other billing calls still need
                // the real account.
                if allowSignedOut {
                    return try await request(
                        path: path, method: method, body: body,
                        canRefreshSession: false, allowSignedOut: true
                    )
                }
                throw BackendSessionError.guestNotSupported
            }
            return try await request(
                path: path, method: method, body: body,
                canRefreshSession: false, allowSignedOut: allowSignedOut
            )
        }
        guard (200...299).contains(http.statusCode) else {
            throw BackendSessionError.server(
                status: http.statusCode,
                message: GatewayErrorPayload.message(from: data) ?? "Velora request failed (\(http.statusCode))."
            )
        }
        guard let payload = try JSONDecoder().decode(Envelope<T>.self, from: data).data else {
            throw BackendSessionError.invalidResponse
        }
        return payload
    }
}

private struct Envelope<Value: Decodable>: Decodable {
    let data: Value?
}
