import Foundation
import ChatXCore

/// NameSuggestionService implementation backed by the existing chat LLM pipeline.
/// Reuses `LLMService.chatStream` (already routed through the Velora Gateway),
/// so no new backend endpoint is required.
public final class BackendNameSuggestionService: NameSuggestionService, @unchecked Sendable {

    private let llmService: any LLMService

    public init(llmService: any LLMService) {
        self.llmService = llmService
    }

    public func suggestNames(for parameters: CompanionCreationParameters) async throws -> [String] {
        let request = ChatStreamRequest(
            conversationId: UUID(),
            messages: [ChatMessageDTO(role: .user, content: CharacterPromptBuilder.namePrompt(for: parameters))],
            modelTierLabel: .fast
        )

        var text = ""
        for try await event in llmService.chatStream(request) {
            if case .delta(let chunk) = event {
                text += chunk
            }
        }

        let names = text
            .split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !names.isEmpty else { throw CompanionGenerationError.noResults }
        return Array(names.prefix(3))
    }
}
