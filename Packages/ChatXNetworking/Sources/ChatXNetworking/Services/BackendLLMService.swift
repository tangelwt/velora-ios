import Foundation
import ChatXCore

/// LLMService implementation that sends streaming chat requests to the Velora Gateway.
///
/// Backend maps the Google-first Velora payload to Gemini API calls; App 端不持有 provider key。
public final class BackendLLMService: LLMService, @unchecked Sendable {

    private let baseURL: URL
    private let session: URLSession
    private let cachedCredential: @Sendable () -> BackendChatCredential
    private let refreshCredential: @Sendable (BackendChatCredential, URL, URLSession) async throws -> BackendChatCredential

    public convenience init(baseURL: URL = GatewayBaseURL.current) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        self.init(baseURL: baseURL, session: URLSession(configuration: config))
    }

    init(
        baseURL: URL, session: URLSession,
        cachedCredential: @escaping @Sendable () -> BackendChatCredential = { BackendCredentialStore.chatCredential },
        refreshCredential: @escaping @Sendable (BackendChatCredential, URL, URLSession) async throws -> BackendChatCredential = {
            try await BackendSession.shared.recoverChatCredential($0, baseURL: $1, session: $2)
        }
    ) {
        self.baseURL = baseURL
        self.session = session
        self.cachedCredential = cachedCredential
        self.refreshCredential = refreshCredential
    }

    // MARK: - chatStream

    public func chatStream(_ request: ChatStreamRequest) -> AsyncThrowingStream<SSEStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let url = self.baseURL.appendingPathComponent("v1/chat/stream")
                    var urlRequest = URLRequest(url: url)
                    urlRequest.httpMethod = "POST"
                    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                    var systemContent = LLMSystemPrompts.systemPrompt(for: request)
                    if let sceneInstruction = request.sceneInstruction, !sceneInstruction.isEmpty {
                        systemContent += "\n\n" + sceneInstruction
                    }
                    var messages: [[String: Any]] = [
                        ["role": "system", "content": systemContent]
                    ]
                    for msg in try ChatContextWindow.select(request.messages, system: systemContent) {
                        if let imageBase64 = msg.imageBase64, !imageBase64.isEmpty {
                            messages.append([
                                "role": msg.role.rawValue,
                                "content": [
                                    ["type": "text", "text": msg.content],
                                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(imageBase64)"]]
                                ]
                            ])
                        } else {
                            messages.append(["role": msg.role.rawValue, "content": msg.content])
                        }
                    }

                    var body: [String: Any] = [
                        "provider": VeloraAIProvider.google.rawValue,
                        "model": LLMSystemPrompts.model(for: request.modelTierLabel),
                        "messages": messages,
                        "stream": true,
                        "max_tokens": 2048,
                        "temperature": 0.7
                    ]
                    // Signed out, the backend counts the free daily
                    // allowance against the Apple transaction identity
                    // instead of a guest account row.
                    if !BackendAuth.isSignedIn,
                       let identity = await AppleTransactionIdentity.current() {
                        body["app_transaction_id"] = identity.appTransactionID
                        body["signed_app_transaction"] = identity.signedAppTransaction
                    }
                    urlRequest.httpBody = try ChatContextWindow.encode(body, messages: messages)

                    let bytes = try await self.responseBytes(for: urlRequest)

                    var promptTokens = 0
                    var completionTokens = 0

                    var sawAnyContent = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        if line.hasPrefix("data: ") {
                            let data = String(line.dropFirst(6))
                            if data == "[DONE]" {
                                // A stream that closes cleanly having emitted
                                // nothing is a failure, not a success — the
                                // provider returns 200 with empty content often
                                // enough that the companion just went mute with
                                // no error to show (owner report 2026-07-28).
                                if !sawAnyContent {
                                    throw LLMError.invalidResponse(detail: "empty reply from model")
                                }
                                continuation.yield(.done(
                                    promptTokens: promptTokens,
                                    completionTokens: completionTokens,
                                    requestId: UUID().uuidString
                                ))
                                continuation.finish()
                                return
                            }
                            if let jsonData = data.data(using: .utf8),
                               let chunk = try? JSONDecoder().decode(BackendChunk.self, from: jsonData) {
                                if let text = chunk.choices.first?.delta.content, !text.isEmpty {
                                    sawAnyContent = true
                                    continuation.yield(.delta(text: text))
                                    completionTokens += 1
                                }
                                if let usage = chunk.usage {
                                    promptTokens = usage.prompt_tokens
                                    completionTokens = usage.completion_tokens
                                }
                            }
                        }
                    }
                    if !sawAnyContent {
                        throw LLMError.invalidResponse(detail: "empty reply from model")
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    // MARK: - generateChatTitle

    public func generateChatTitle(firstUserMessage: String, firstAssistantMessage: String) async throws -> String {
        let url = baseURL.appendingPathComponent("v1/chat/stream")
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let prompt = "请用不超过10个字总结以下对话的主题，只输出标题，不要标点符号：\n用户：\(firstUserMessage)\n助手：\(firstAssistantMessage)"
        var body: [String: Any] = [
            "provider": VeloraAIProvider.google.rawValue,
            "model": GoogleAIModel.gemini31FlashLite.rawValue,
            "messages": [["role": "user", "content": prompt]],
            "stream": false,
            "max_tokens": 20,
            "temperature": 0.3
        ]
        if !BackendAuth.isSignedIn,
           let identity = await AppleTransactionIdentity.current() {
            body["app_transaction_id"] = identity.appTransactionID
            body["signed_app_transaction"] = identity.signedAppTransaction
        }
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes = try await responseBytes(for: urlRequest)
        var data = Data()
        for try await byte in bytes { data.append(byte) }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20).description
        }
        throw LLMError.invalidResponse(detail: "unexpected JSON shape")
    }

    private func responseBytes(for request: URLRequest) async throws -> URLSession.AsyncBytes {
        let rejected = cachedCredential()
        var authorization = rejected.authorization
        var request = request
        var canRetry = true
        while true {
            try Task.checkCancellation()
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            if authorization == nil,
               let appTransactionID = await AppleTransactionIdentity.appTransactionID() {
                // A retry that dropped an expired session needs the signed
                // App Transaction in the body, not just the display id.
                if let data = request.httpBody,
                   var payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   payload["signed_app_transaction"] == nil,
                   let proof = await AppleTransactionIdentity.current() {
                    payload["app_transaction_id"] = proof.appTransactionID
                    payload["signed_app_transaction"] = proof.signedAppTransaction
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)
                }
                request.setValue(appTransactionID, forHTTPHeaderField: "X-Velora-App-Transaction-Id")
            }
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse else {
                throw LLMError.invalidResponse(detail: "no HTTP response")
            }
            if response.statusCode == 200 { return bytes }

            var data = Data()
            for try await byte in bytes.prefix(4_096) { data.append(byte) }
            let error = GatewayErrorPayload.decode(data)
            // An upstream 401 has already used the chat allowance. Only the
            // Gateway's own authentication rejection is safe to replay.
            if canRetry, response.statusCode == 401, error?.isGuestNotSupported == true {
                // A legacy guest token reached the chat endpoint before
                // bootstrap cleaned it up. Drop it and retry once as a
                // signed-out guest; the turn itself was refused, so
                // replaying cannot double-charge the allowance.
                guard BackendCredentialStore.clear(expected: rejected.generation, recordLegacy: true) else {
                    throw BackendSessionError.accountChanged
                }
                authorization = nil
                canRetry = false
                continue
            }
            if canRetry, response.statusCode == 401, error?.isSessionRejection == true {
                do {
                    let refreshed = try await refreshCredential(rejected, baseURL, session)
                    guard rejected.mayReplay(with: refreshed) else { throw BackendSessionError.accountChanged }
                    guard let bearer = refreshed.authorization else { throw BackendSessionError.invalidResponse }
                    authorization = bearer
                } catch BackendSessionError.guestNotSupported {
                    // Refresh resolved to guest-local: the rejected
                    // session was a legacy guest row. Retry signed out.
                    authorization = nil
                }
                canRetry = false
                continue
            }
            if error?.isFreeChatLimit == true {
                if let raw = response.value(forHTTPHeaderField: "X-Velora-Chat-Reset"),
                   let seconds = Int64(raw), seconds > 0, seconds < 4102444800 {
                    throw BackendSessionError.freeChatResets(Date(timeIntervalSince1970: Double(seconds)))
                }
                throw BackendSessionError.freeChatLimitReached
            }
            if error?.isGuestNotSupported == true {
                throw BackendSessionError.guestNotSupported
            }
            if let message = error?.message, !message.isEmpty {
                throw BackendSessionError.server(status: response.statusCode, message: message)
            }
            throw LLMError.httpError(response.statusCode)
        }
    }
}

// MARK: - Response decoding

private struct BackendChunk: Decodable {
    let choices: [Choice]
    let usage: Usage?

    struct Choice: Decodable {
        let delta: Delta
    }
    struct Delta: Decodable {
        let content: String?
    }
    struct Usage: Decodable {
        let prompt_tokens: Int
        let completion_tokens: Int
    }
}
