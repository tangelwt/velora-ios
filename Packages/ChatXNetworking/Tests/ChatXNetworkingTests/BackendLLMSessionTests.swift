import Foundation
import XCTest
import ChatXCore
@testable import ChatXNetworking

final class BackendLLMSessionTests: XCTestCase {
    func testSessionRejectionRetriesOnceWithTheFreshBearer() async throws {
        let script = Script([
            .unauthorized("Session token has expired."),
            .init(status: 200, body: "data: {\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}\n\ndata: [DONE]\n\n")
        ])
        let service = makeService(script: script) { rejected in
            XCTAssertEqual(rejected.authorization, "Bearer stale")
            return rejected.withAuthorization("Bearer fresh")
        }

        var deltas: [String] = []
        for try await event in service.chatStream(Self.chat) {
            if case .delta(let text) = event { deltas.append(text) }
        }

        XCTAssertEqual(deltas, ["Hi"])
        XCTAssertEqual(script.authorizations, ["Bearer stale", "Bearer fresh"])
    }

    func testProviderUnauthorizedDoesNotReplayTheChat() async throws {
        let message = "The service is temporarily unavailable."
        let script = Script([.unauthorized(message)])
        let service = makeService(script: script) { _ in
            XCTFail("Provider errors must not refresh the Gateway session")
            throw TestFailure.unexpectedRequest
        }

        do {
            for try await _ in service.chatStream(Self.chat) {}
            XCTFail("Expected the provider error to reach the caller")
        } catch BackendSessionError.server(let status, let description) {
            XCTAssertEqual(status, 401)
            XCTAssertEqual(description, message)
        }

        XCTAssertEqual(script.authorizations, ["Bearer stale"])
    }

    func testSecondSessionRejectionDoesNotRetryAgain() async throws {
        let message = "Session is no longer active."
        let script = Script([.unauthorized(message), .unauthorized(message)])
        let service = makeService(script: script) { rejected in
            rejected.withAuthorization("Bearer fresh")
        }

        do {
            for try await _ in service.chatStream(Self.chat) {}
            XCTFail("Expected the second rejection to reach the caller")
        } catch BackendSessionError.server(let status, let description) {
            XCTAssertEqual(status, 401)
            XCTAssertEqual(description, message)
        }

        XCTAssertEqual(script.authorizations, ["Bearer stale", "Bearer fresh"])
    }

    func testAccountChangeNeverReplaysThePreviousAccountsChat() async throws {
        let script = Script([.unauthorized("Invalid session token.")])
        let service = makeService(script: script) { rejected in
            BackendChatCredential(authorization: "Bearer another", userId: "other", generation: rejected.generation)
        }

        do {
            for try await _ in service.chatStream(Self.chat) {}
            XCTFail("Expected the chat to stop when the signed-in account changes")
        } catch BackendSessionError.accountChanged {
            // Expected.
        }

        XCTAssertEqual(script.authorizations, ["Bearer stale"])
    }

    func testAppleRecoveryExchangesProofForBoundCredential() async throws {
        let installation = UUID()
        let installationID = installation.uuidString.lowercased()
        let user = UUID().uuidString.lowercased()
        let script = Script([
            .init(status: 200, body: """
                {"code":0,"data":{"user_id":"\(user)","installation_id":"\(installationID)",
                "guest_credential":"vgc_owned","guest_credential_bound":true}}
                """)
        ])
        let (url, session) = makeSession(script: script)

        let migration = try await BackendSession.requestGuestCredential(
            installationID: installation, identityToken: "apple-proof", baseURL: url, session: session
        )

        XCTAssertEqual(migration.userID, user)
        XCTAssertEqual(migration.credential, "vgc_owned")
        XCTAssertEqual(script.paths, ["/v1/auth/guest-credential/migrate"])
        XCTAssertEqual(script.authorizations, [nil])
    }

    func testAppleRecoverySurfacesRejectedProof() async throws {
        let script = Script([.init(status: 401, body: """
            {"code":401,"error_code":"GUEST_MIGRATION_PROOF_REQUIRED","message":"Verified proof required."}
            """)])
        let (url, session) = makeSession(script: script)

        do {
            _ = try await BackendSession.requestGuestCredential(
                installationID: UUID(), identityToken: "unmatched-proof", baseURL: url, session: session
            )
            XCTFail("Expected the server to refuse recovery")
        } catch BackendSessionError.identityProofRequired {
            // Expected.
        }

        XCTAssertEqual(script.paths, ["/v1/auth/guest-credential/migrate"])
    }

    func testBoundCredentialSessionRejectsNewlyCreatedGuest() async throws {
        let installation = UUID()
        let installationID = installation.uuidString.lowercased()
        let script = Script([.init(status: 200, body: """
            {"code":0,"data":{"user_id":"\(installationID)","installation_id":"\(installationID)",
            "session_token":"new-guest","tier":"free","energy_balance":0,
            "guest_credential_bound":true,"guest_credential":"vgc_new"}}
            """)])
        let (url, session) = makeSession(script: script)

        do {
            _ = try await BackendSession.requestBoundGuestSession(
                installationID: installation, guestCredential: "vgc_existing", baseURL: url, session: session
            )
            XCTFail("Expected recovery to refuse a fresh guest session")
        } catch BackendSessionError.identityProofRequired {
            // Expected.
        }

        XCTAssertEqual(script.paths, ["/v1/auth/session"])
    }

    private static let chat = ChatStreamRequest(
        conversationId: UUID(),
        messages: [ChatMessageDTO(role: .user, content: "Hello")],
        modelTierLabel: .fast
    )

    private func makeService(
        script: Script,
        refresh: @escaping @Sendable (BackendChatCredential) async throws -> BackendChatCredential
    ) -> BackendLLMService {
        let (baseURL, session) = makeSession(script: script)
        let credential = BackendChatCredential(authorization: "Bearer stale", userId: "owner", generation: UUID())
        return BackendLLMService(
            baseURL: baseURL, session: session,
            cachedCredential: { credential }, refreshCredential: { rejected, _, _ in try await refresh(rejected) }
        )
    }

    private func makeSession(script: Script) -> (URL, URLSession) {
        let host = "\(UUID().uuidString.lowercased()).invalid"
        StubProtocol.registry.add(script, for: host)
        addTeardownBlock { StubProtocol.registry.remove(host) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return (URL(string: "https://\(host)")!, URLSession(configuration: configuration))
    }
}

private enum TestFailure: Error { case unexpectedRequest }

private extension BackendChatCredential {
    func withAuthorization(_ authorization: String) -> Self {
        Self(authorization: authorization, userId: userId, generation: generation)
    }
}

private struct Reply: Sendable {
    let status: Int
    let body: String

    static func unauthorized(_ message: String) -> Self {
        Self(status: 401, body: "{\"code\":401,\"message\":\"\(message)\"}")
    }
}

private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [Reply]
    private var received: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    var authorizations: [String?] { lock.withLock { received.map { $0.value(forHTTPHeaderField: "Authorization") } } }
    var paths: [String] { lock.withLock { received.compactMap { $0.url?.path } } }

    func reply(to request: URLRequest) -> Reply? {
        lock.withLock {
            received.append(request)
            return replies.isEmpty ? nil : replies.removeFirst()
        }
    }
}

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    static let registry = Registry()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host, let reply = Self.registry.script(for: host)?.reply(to: request),
              let response = HTTPURLResponse(
                url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": reply.status == 200 ? "text/event-stream" : "application/json"]
              ) else {
            client?.urlProtocol(self, didFailWithError: TestFailure.unexpectedRequest)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var scripts: [String: Script] = [:]

        func add(_ script: Script, for host: String) { lock.withLock { scripts[host] = script } }
        func remove(_ host: String) { lock.withLock { scripts[host] = nil } }
        func script(for host: String) -> Script? { lock.withLock { scripts[host] } }
    }
}
