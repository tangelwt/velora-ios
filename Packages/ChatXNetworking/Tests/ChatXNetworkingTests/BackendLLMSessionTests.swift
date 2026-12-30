import Foundation
import XCTest
import ChatXCore
@testable import ChatXNetworking

final class BackendLLMSessionTests: XCTestCase {
    func testLegacyClearDropsAnOrphanedBearerAndRotatesEvenWithoutAUserID() {
        let session = BackendSession.shared
        session.clearCredentials()
        BackendSession.clearPendingLegacyMigration()
        defer { session.clearCredentials() }
        let installation = UUID().uuidString
        let generation = session.credentialGeneration
        XCTAssertTrue(BackendCredentialStore.save(
            token: "orphan", userID: "", installationID: installation,
            sessionInstallationID: installation, generation: generation
        ))
        XCTAssertEqual(BackendAuth.authorizationHeader, "Bearer orphan")
        XCTAssertTrue(BackendCredentialStore.clear(expected: generation, recordLegacy: true))
        XCTAssertNil(BackendAuth.authorizationHeader)
        XCTAssertNil(BackendAuth.sessionUserID)
        XCTAssertNil(BackendSession.pendingLegacyMigrationUserID)
        XCTAssertNotEqual(session.credentialGeneration, generation)
        XCTAssertFalse(BackendCredentialStore.clear(expected: generation, recordLegacy: true))
    }

    func testLegacyClearRotatesWhenKeychainHasNoUserEntry() {
        let session = BackendSession.shared
        session.clearCredentials()
        let generation = session.credentialGeneration
        XCTAssertTrue(BackendCredentialStore.clear(expected: generation, recordLegacy: true))
        XCTAssertNotEqual(session.credentialGeneration, generation)
    }

    func testLateAppleLinkCannotReinstallSessionAfterSignOut() {
        let session = BackendSession.shared
        let generation = session.credentialGeneration
        session.clearCredentials()
        XCTAssertFalse(session.adoptLinkedSession(token: "obsolete", userId: UUID().uuidString,
                                                  installationId: UUID().uuidString, expectedGeneration: generation))
        XCTAssertNil(BackendAuth.sessionUserID)
    }

    func testFreeChatResetHeaderPreservesServerInstant() async throws {
        let script = Script([.init(status: 429, body: #"{"code":42910}"#,
                                   extraHeaders: ["X-Velora-Chat-Reset": "1798675200"])])
        let service = makeService(script: script) { _ in throw BackendSessionError.invalidResponse }
        do {
            for try await _ in service.chatStream(Self.chat) {}
            XCTFail("Expected reset time")
        } catch BackendSessionError.freeChatResets(let reset) {
            XCTAssertEqual(reset.timeIntervalSince1970, 1798675200)
        }
    }

    func testQuotaCodeIsDistinctFromRateLimit() async throws {
        let script = Script([.init(status: 429, body: #"{"code":42910,"message":"Daily limit"}"#)])
        let service = makeService(script: script) { _ in throw BackendSessionError.invalidResponse }
        do {
            for try await _ in service.chatStream(Self.chat) {}
            XCTFail("Expected quota exhaustion")
        } catch BackendSessionError.freeChatLimitReached {}
        XCTAssertFalse(GatewayErrorPayload.decode(Data(#"{"code":42920}"#.utf8))?.isFreeChatLimit ?? true)
    }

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

    func testBootstrapGuestLocalStoresNoSession() async throws {
        BackendSession.shared.clearCredentials()
        BackendSession.clearPendingLegacyMigration()
        let script = Script([.init(status: 200, body: """
            {"code":0,"data":{"mode":"guest_local"}}
            """)])
        let (url, session) = makeSession(script: script)

        let result = try await BackendSession.shared.bootstrap(
            installationID: UUID(), signedAppTransaction: "jws",
            appTransactionID: "app-txn", baseURL: url, session: session
        )

        XCTAssertEqual(result, .guestLocal(previousUserID: nil))
        XCTAssertNil(BackendAuth.sessionUserID)
        XCTAssertEqual(script.paths, ["/v1/auth/session"])
    }

    func testBootstrapLegacyGuestRefusalEntersGuestLocal() async throws {
        BackendSession.shared.clearCredentials()
        BackendSession.clearPendingLegacyMigration()
        let script = Script([.init(status: 401, body: """
            {"code":401,"error_code":"guest_not_supported","message":"Guest sessions are no longer supported."}
            """)])
        let (url, session) = makeSession(script: script)

        let result = try await BackendSession.shared.bootstrap(
            installationID: UUID(), signedAppTransaction: "jws",
            appTransactionID: "app-txn", baseURL: url, session: session
        )

        XCTAssertEqual(result, .guestLocal(previousUserID: nil))
        XCTAssertNil(BackendAuth.sessionUserID)
    }

    func testBootstrapRealAccountStoresSession() async throws {
        BackendSession.shared.clearCredentials()
        let installation = UUID()
        let user = UUID().uuidString.lowercased()
        let script = Script([.init(status: 200, body: """
            {"code":0,"data":{"mode":"account","user_id":"\(user)",
            "installation_id":"\(installation.uuidString.lowercased())",
            "session_token":"real-token","tier":"pro","energy_balance":42}}
            """)])
        let (url, session) = makeSession(script: script)

        let result = try await BackendSession.shared.bootstrap(
            installationID: installation, signedAppTransaction: "jws",
            appTransactionID: "app-txn", baseURL: url, session: session
        )

        guard case .account(let snapshot) = result else {
            XCTFail("Expected a real account snapshot")
            return
        }
        XCTAssertEqual(snapshot.userId, user)
        XCTAssertEqual(snapshot.energyBalance, 42)
        XCTAssertEqual(BackendAuth.sessionUserID, user)
        BackendSession.shared.clearCredentials()
    }

    func testBootstrapGuestLocalDowngradePreservesStoredSession() async throws {
        // 2026-12-30: link succeeded, then a bootstrap answered
        // guest_local and silently cleared the real session.
        BackendSession.shared.clearCredentials()
        BackendSession.clearPendingLegacyMigration()
        let installation = UUID()
        let user = UUID().uuidString.lowercased()
        XCTAssertTrue(BackendCredentialStore.save(
            token: "real-token", userID: user,
            installationID: installation.uuidString.lowercased(),
            sessionInstallationID: installation.uuidString.lowercased(),
            generation: BackendSession.shared.credentialGeneration))
        defer { BackendSession.shared.clearCredentials() }
        let script = Script([.init(status: 200, body: \"\"\"
            {"code":0,"data":{"mode":"guest_local","guest_local":true}}
            \"\"\")])
        let (url, session) = makeSession(script: script)
        do {
            _ = try await BackendSession.shared.bootstrap(
                installationID: installation, signedAppTransaction: "jws",
                appTransactionID: "app-txn", baseURL: url, session: session)
            XCTFail("Expected identityProofRequired")
        } catch BackendSessionError.identityProofRequired {
            // Expected: session preserved, recovery surfaced.
        }
        XCTAssertEqual(BackendAuth.sessionUserID, user)
        XCTAssertEqual(BackendAuth.authorizationHeader, "Bearer real-token")
        let body = try XCTUnwrap(script.bodies.first)
        XCTAssertTrue(body.contains("\"guest_credential_supported\":true"), body)
        XCTAssertTrue(body.contains("\"resume_session\":true"), body)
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
    var extraHeaders: [String: String] = [:]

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
    var bodies: [String] {
        lock.withLock {
            received.map { request in
                if let data = request.httpBody { return String(data: data, encoding: .utf8) ?? "" }
                guard let stream = request.httpBodyStream else { return "" }
                stream.open()
                defer { stream.close() }
                var data = Data()
                let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                defer { buffer.deallocate() }
                while stream.hasBytesAvailable {
                    let count = stream.read(buffer, maxLength: 4096)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                return String(data: data, encoding: .utf8) ?? ""
            }
        }
    }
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
                headerFields: ["Content-Type": reply.status == 200 ? "text/event-stream" : "application/json"].merging(reply.extraHeaders) { _, new in new }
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
