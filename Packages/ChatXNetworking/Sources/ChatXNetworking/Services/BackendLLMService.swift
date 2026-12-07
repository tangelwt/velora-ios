import Foundation
import ChatXCore

/// LLMService implementation that sends streaming chat requests to the Velora Gateway.
///
/// Backend maps the Google-first Velora payload to Gemini API calls; App 端不持有 provider key。
public final class BackendLLMService: LLMService, @unchecked Sendable {

    private let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = GatewayBaseURL.current) {
        self.baseURL = baseURL
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: config)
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
                    BackendAuth.attach(to: &urlRequest)

                    var systemContent = LLMSystemPrompts.systemPrompt(for: request)
                    if let sceneInstruction = request.sceneInstruction, !sceneInstruction.isEmpty {
                        systemContent += "\n\n" + sceneInstruction
                    }
                    var messages: [[String: Any]] = [
                        ["role": "system", "content": systemContent]
                    ]
                    for msg in request.messages {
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

                    let body: [String: Any] = [
                        "provider": VeloraAIProvider.google.rawValue,
                        "model": LLMSystemPrompts.model(for: request.modelTierLabel),
                        "messages": messages,
                        "stream": true,
                        "max_tokens": 2048,
                        "temperature": 0.7
                    ]
                    urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, response) = try await self.session.bytes(for: urlRequest)
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw LLMError.invalidResponse(detail: "no HTTP response")
                    }
                    guard httpResponse.statusCode == 200 else {
                        throw LLMError.httpError(httpResponse.statusCode)
                    }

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
        BackendAuth.attach(to: &urlRequest)

        let prompt = "请用不超过10个字总结以下对话的主题，只输出标题，不要标点符号：\n用户：\(firstUserMessage)\n助手：\(firstAssistantMessage)"
        let body: [String: Any] = [
            "provider": VeloraAIProvider.google.rawValue,
            "model": GoogleAIModel.gemini31FlashLite.rawValue,
            "messages": [["role": "user", "content": prompt]],
            "stream": false,
            "max_tokens": 20,
            "temperature": 0.3
        ]
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw LLMError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20).description
        }
        throw LLMError.invalidResponse(detail: "unexpected JSON shape")
    }

    // MARK: - Helpers shared via LLMSystemPrompts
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
