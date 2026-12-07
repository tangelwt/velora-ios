import XCTest
import ChatXCore
@testable import ChatXNetworking

/// Sanity coverage for the local mock so the SwiftUI layer can rely on its shape.
final class MockLLMServiceTests: XCTestCase {

    func test_stream_emits_deltas_and_terminates_with_done() async throws {
        let service = MockLLMService()
        let request = ChatStreamRequest(
            conversationId: UUID(),
            messages: [ChatMessageDTO(role: .user, content: "你好")],
            modelTierLabel: .fast
        )

        var deltas: [String] = []
        var didFinish = false
        for try await event in service.chatStream(request) {
            switch event {
            case .delta(let text):
                deltas.append(text)
            case .done:
                didFinish = true
            case .toolUse, .moodUpdate, .memoryUpdate, .moderationBlock:
                XCTFail("unexpected event type for the basic mock")
            }
        }

        XCTAssertTrue(didFinish, "stream must emit a .done event")
        XCTAssertGreaterThan(deltas.count, 5, "should emit multiple chunks")
        let reconstructed = deltas.joined()
        XCTAssertFalse(reconstructed.isEmpty, "concatenated deltas must form non-empty text")
    }

    func test_stream_can_be_cancelled() async throws {
        let service = MockLLMService()
        let request = ChatStreamRequest(
            conversationId: UUID(),
            messages: [ChatMessageDTO(role: .user, content: "解释量子纠缠")],
            modelTierLabel: .fast
        )

        let task = Task<Int, Error> {
            var count = 0
            for try await _ in service.chatStream(request) {
                count += 1
                if count == 3 { return count }
            }
            return count
        }

        let result = try await task.value
        XCTAssertEqual(result, 3, "stream early-exit honors the consumer's break")
    }

    func test_title_falls_back_to_first_12_chars_of_user_message() async throws {
        let service = MockLLMService()
        let title = try await service.generateChatTitle(
            firstUserMessage: "请帮我写一封请假邮件，明天想休假",
            firstAssistantMessage: "好的"
        )
        XCTAssertEqual(title.count, 12)
        XCTAssertTrue(title.hasPrefix("请帮我写一封"))
    }
}
