import Foundation
import ChatXCore

/// In-process mock that fakes a streaming LLM response (Phase 1 — no real backend yet).
///
/// Honors the same `LLMService` contract as the future real adapter, so the UI layer
/// has zero changes when we swap to a real Vapor + DeepSeek pipeline. Streaming is
/// **simulated locally**:
/// - First token arrives after ~600ms (matches Requirement 11.1 first-token target)
/// - Subsequent tokens arrive every 30-60ms (matches a typical streaming rate)
/// - Splits the canned response into roughly 1-3 char chunks like a real provider does
/// - Honors `Task.cancel()` so user "stop generating" works
public final class MockLLMService: LLMService {

    public init() {}

    public func chatStream(_ request: ChatStreamRequest) -> AsyncThrowingStream<SSEStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let reply = MockReplyCorpus.reply(for: request)

                    // First-token latency — simulate provider "thinking" time.
                    try await Task.sleep(nanoseconds: 600_000_000)

                    // Stream tokens in 1-3 char chunks at 30-60ms each.
                    var index = reply.startIndex
                    while index < reply.endIndex {
                        try Task.checkCancellation()
                        let chunkSize = Int.random(in: 1...3)
                        let next = reply.index(index, offsetBy: chunkSize, limitedBy: reply.endIndex) ?? reply.endIndex
                        let chunk = String(reply[index..<next])
                        index = next

                        continuation.yield(.delta(text: chunk))

                        let delay = UInt64.random(in: 30_000_000...60_000_000)
                        try await Task.sleep(nanoseconds: delay)
                    }

                    // Token counting (mock — assume 1 token ≈ 2 chars).
                    let promptTokens = (request.messages.last?.content.count ?? 0) / 2
                    let completionTokens = reply.count / 2

                    continuation.yield(.done(
                        promptTokens: promptTokens,
                        completionTokens: completionTokens,
                        requestId: "mock-\(UUID().uuidString.prefix(8))"
                    ))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    public func generateChatTitle(firstUserMessage: String, firstAssistantMessage: String) async throws -> String {
        // Mock: take first 12 chars of the user message as the title (matches the
        // fallback rule from Requirement 3.12.3).
        let trimmed = firstUserMessage
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        return String(trimmed.prefix(12))
    }
}
