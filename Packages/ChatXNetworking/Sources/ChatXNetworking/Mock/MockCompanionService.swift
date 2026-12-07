import Foundation
import ChatXCore

/// Companion-flavored Mock LLM. Wraps `MockLLMService` streaming behavior but injects
/// Aria-flavored replies and emits `mood_update` SSE events alongside `delta`s.
public final class MockCompanionService: LLMService {

    public init() {}

    public func chatStream(_ request: ChatStreamRequest) -> AsyncThrowingStream<SSEStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let lastUser = request.messages.last(where: { $0.role == .user })?.content ?? ""

                    // Pick the Aria reply + the mood she should switch to.
                    var mood: Mood = .calm
                    let reply: String
                    if lastUser.isEmpty {
                        reply = AriaReplyCorpus.opening(memoryCount: request.memories?.count ?? 0)
                        mood = .calm
                    } else {
                        reply = AriaReplyCorpus.reply(forUserText: lastUser, mood: &mood)
                    }

                    // First-token latency for the Companion is *slightly* longer than
                    // Smart Assistant — feels more "she's thinking about you".
                    try await Task.sleep(nanoseconds: 800_000_000)

                    // Emit mood update FIRST so the mood-pill flips before the words
                    // start appearing — small detail that makes her feel "alive".
                    continuation.yield(.moodUpdate(mood: mood))
                    try await Task.sleep(nanoseconds: 100_000_000)

                    // Stream tokens 1-2 char chunks at 40-80ms — slower than the
                    // assistant tab so each beat lands.
                    var index = reply.startIndex
                    while index < reply.endIndex {
                        try Task.checkCancellation()
                        let chunkSize = Int.random(in: 1...2)
                        let next = reply.index(index, offsetBy: chunkSize, limitedBy: reply.endIndex) ?? reply.endIndex
                        let chunk = String(reply[index..<next])
                        index = next

                        continuation.yield(.delta(text: chunk))

                        // Slow down when we hit a punctuation pause so the tonal
                        // shift between A 面 and B 面 lands.
                        let isPause = chunk.contains("。") || chunk.contains("？") || chunk.contains("！") || chunk.contains("\n")
                        let delay: UInt64 = isPause
                            ? UInt64.random(in: 250_000_000...350_000_000)
                            : UInt64.random(in: 40_000_000...80_000_000)
                        try await Task.sleep(nanoseconds: delay)
                    }

                    let promptTokens = (lastUser.count) / 2
                    let completionTokens = reply.count / 2

                    continuation.yield(.done(
                        promptTokens: promptTokens,
                        completionTokens: completionTokens,
                        requestId: "companion-\(UUID().uuidString.prefix(8))"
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
        return "Chat with Aria"
    }
}
