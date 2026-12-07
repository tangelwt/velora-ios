import Foundation
import ChatXCore

/// Streaming chat orchestration (Design §6.1).
///
/// All region-specific routing is hidden by the Gateway; the App always sends a
/// `ModelTierLabel` and the Gateway maps it to a concrete provider model.
/// SSE chunks are surfaced as `SSEStreamEvent` values via `AsyncThrowingStream`.
public protocol LLMService: Sendable {

    /// Open a streaming chat. Cancellation propagates through the underlying URLSession
    /// stream; SSE reconnect-once is handled by the implementation per Requirement 11.9.
    func chatStream(_ request: ChatStreamRequest) -> AsyncThrowingStream<SSEStreamEvent, Error>

    /// Generate a ≤20-character title from the first user/assistant exchange (Requirement 3.12).
    func generateChatTitle(firstUserMessage: String, firstAssistantMessage: String) async throws -> String
}
