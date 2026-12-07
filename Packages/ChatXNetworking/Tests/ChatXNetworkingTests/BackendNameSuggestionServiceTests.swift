import XCTest
import ChatXCore
@testable import ChatXNetworking

final class BackendNameSuggestionServiceTests: XCTestCase {

    func test_suggestNames_parses_comma_separated_names_from_the_stream() async throws {
        let fakeLLM = FakeStreamingLLMService(scriptedChunks: ["Seraphine", ", Isolde", ", Vesper"])
        let service = BackendNameSuggestionService(llmService: fakeLLM)

        let names = try await service.suggestNames(for: Self.parameters)

        XCTAssertEqual(names, ["Seraphine", "Isolde", "Vesper"])
    }

    func test_suggestNames_parses_newline_separated_names_from_the_stream() async throws {
        let fakeLLM = FakeStreamingLLMService(scriptedChunks: ["Mira\nLena\nAria\n"])
        let service = BackendNameSuggestionService(llmService: fakeLLM)

        let names = try await service.suggestNames(for: Self.parameters)

        XCTAssertEqual(names, ["Mira", "Lena", "Aria"])
    }

    func test_suggestNames_sends_the_name_prompt_as_a_user_message() async throws {
        let fakeLLM = FakeStreamingLLMService(scriptedChunks: ["Dorian, Lucien, Cassian"])
        let service = BackendNameSuggestionService(llmService: fakeLLM)

        _ = try await service.suggestNames(for: Self.parameters)

        let sent = try XCTUnwrap(fakeLLM.lastRequest)
        XCTAssertEqual(sent.messages.first?.role, .user)
        XCTAssertEqual(sent.messages.first?.content, CharacterPromptBuilder.namePrompt(for: Self.parameters))
        XCTAssertNil(sent.companionContext)
    }

    func test_suggestNames_throws_when_the_stream_yields_no_usable_names() async throws {
        let fakeLLM = FakeStreamingLLMService(scriptedChunks: ["   "])
        let service = BackendNameSuggestionService(llmService: fakeLLM)

        do {
            _ = try await service.suggestNames(for: Self.parameters)
            XCTFail("expected noResults error")
        } catch CompanionGenerationError.noResults {
            // expected
        }
    }

    private static let parameters = CompanionCreationParameters(
        archetype: "Femme Fatale",
        visualStyle: "Photoreal",
        identity: "Female",
        ageRange: "22-27",
        age: 24,
        vibe: "Mysterious Loner",
        dynamic: "Secret Romance",
        spiceLevel: "Flirty",
        voice: "Warm Mature",
        role: "Writer",
        fantasyOrigin: "None",
        visibility: "Private"
    )
}

/// Minimal streaming double so tests control exactly what text the "model" returns
/// without exercising network code.
private final class FakeStreamingLLMService: LLMService, @unchecked Sendable {
    let scriptedChunks: [String]
    private(set) var lastRequest: ChatStreamRequest?

    init(scriptedChunks: [String]) {
        self.scriptedChunks = scriptedChunks
    }

    func chatStream(_ request: ChatStreamRequest) -> AsyncThrowingStream<SSEStreamEvent, Error> {
        lastRequest = request
        return AsyncThrowingStream { continuation in
            for chunk in scriptedChunks {
                continuation.yield(.delta(text: chunk))
            }
            continuation.yield(.done(promptTokens: 0, completionTokens: 0, requestId: "fake"))
            continuation.finish()
        }
    }

    func generateChatTitle(firstUserMessage: String, firstAssistantMessage: String) async throws -> String {
        ""
    }
}
