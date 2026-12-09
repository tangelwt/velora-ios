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

    private static let chat = ChatStreamRequest(
        conversationId: UUID(),
        messages: [ChatMessageDTO(role: .user, content: "Hello")],
        modelTierLabel: .fast
    )

    private func makeService(
        script: Script,
        refresh: @escaping @Sendable (BackendChatCredential) async throws -> BackendChatCredential
    ) -> BackendLLMService {
        let host = "\(UUID().uuidString.lowercased()).invalid"
        StubProtocol.registry.add(script, for: host)
        addTeardownBlock { StubProtocol.registry.remove(host) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: configuration)
        let credential = BackendChatCredential(authorization: "Bearer stale", userId: "owner", generation: UUID())
        return BackendLLMService(
            baseURL: URL(string: "https://\(host)")!, session: session,
            cachedCredential: { credential }, refreshCredential: { rejected, _, _ in try await refresh(rejected) }
        )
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
    private var received: [String?] = []

    init(_ replies: [Reply]) { self.replies = replies }

    var authorizations: [String?] { lock.withLock { received } }

    func reply(to request: URLRequest) -> Reply? {
        lock.withLock {
            received.append(request.value(forHTTPHeaderField: "Authorization"))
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
