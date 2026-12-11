import Foundation
import ChatXCore
import ChatXNetworking
import ChatXStorage
import SwiftData

@MainActor
final class MemoryExtractor {

    private let llm: any LLMService
    private let modelContext: ModelContext
    private let namespace: String
    private let companionId: String
    /// Account that owned the conversation when extraction started. The
    /// namespace is already account-scoped, but the server sync rides the
    /// current session — after a switch it would upload this account's
    /// memories under the next identity, so late results are discarded.
    private let expectedAccount: String?

    init(llm: any LLMService = DependencyContainer.live.llmService,
         modelContext: ModelContext,
         companionId: String,
         namespace: String = StoredMemoryItem.defaultNamespace,
         expectedAccount: String? = nil) {
        self.llm = llm
        self.modelContext = modelContext
        self.companionId = companionId
        self.namespace = namespace
        self.expectedAccount = expectedAccount
    }

    func extractMemories(userMessage: String, companionResponse: String) {
        let trimmed = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 5 else { return }

        Task {
            do {
                let memories = try await callLLMForExtraction(userMessage: trimmed, companionResponse: companionResponse)
                guard BackendAuth.sessionUserID == expectedAccount else { return }
                for memory in memories {
                    await saveMemory(memory)
                }
            } catch {
                print("[MemoryExtractor] Failed: \(error)")
            }
        }
    }

    // MARK: - Private

    private func callLLMForExtraction(userMessage: String, companionResponse: String) async throws -> [String] {
        let prompt = """
        你是一个记忆提取助手。分析以下对话，提取出关于用户的重要个人信息（如姓名、生日、喜好、工作、人际关系、习惯、计划等）。

        规则：
        1. 只提取关于用户本人的事实性信息
        2. 每条记忆用一句简短的陈述句表达（如"用户喜欢猫"、"用户下周三要考试"）
        3. 不要提取情绪、闲聊、问候等非事实内容
        4. 如果没有值得记住的信息，返回空数组
        5. 返回 JSON 数组格式：["记忆1", "记忆2"]

        用户说：\(userMessage)
        AI回复：\(companionResponse)

        请返回 JSON 数组（只返回 JSON，不要其他文字）：
        """

        var fullResponse = ""
        let request = ChatStreamRequest(
            conversationId: UUID(),
            messages: [ChatMessageDTO(role: .user, content: prompt)],
            modelTierLabel: .smart,
            companionContext: nil
        )

        for try await event in llm.chatStream(request) {
            switch event {
            case .delta(let text):
                fullResponse += text
            case .done:
                break
            default:
                break
            }
        }

        return parseMemories(from: fullResponse)
    }

    private func parseMemories(from response: String) -> [String] {
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let startIdx = trimmed.firstIndex(of: "["),
              let endIdx = trimmed.lastIndex(of: "]") else {
            return []
        }

        let jsonStr = String(trimmed[startIdx...endIdx])
        guard let data = jsonStr.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }

        return array
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count > 3 }
    }

    private func saveMemory(_ text: String) async {
        let memoryNamespace = namespace
        let descriptor = FetchDescriptor<StoredMemoryItem>(
            predicate: #Predicate { $0.namespace == memoryNamespace },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        let existing = (try? modelContext.fetch(descriptor)) ?? []

        let isDuplicate = existing.contains { item in
            item.text.contains(text) || text.contains(item.text) ||
            characterOverlap(item.text, text) > 0.7
        }

        guard !isDuplicate else { return }

        let item = StoredMemoryItem(text: text, namespace: memoryNamespace, source: "auto")
        modelContext.insert(item)
        try? modelContext.save()
        print("[MemoryExtractor] Saved: \(text)")

        let syncPayload: [[String: String]] = [[
            "id": item.id.uuidString,
            "text": item.text,
            "source": item.source,
            "created_at": ISO8601DateFormatter().string(from: item.createdAt),
            "updated_at": ISO8601DateFormatter().string(from: item.updatedAt)
        ]]
        let cid = companionId
        let account = expectedAccount
        Task.detached {
            await PushNotificationManager.shared.syncMemories(companionId: cid, memories: syncPayload, expectedAccount: account)
        }
    }

    private func characterOverlap(_ a: String, _ b: String) -> Double {
        let aChars = Set(a)
        let bChars = Set(b)
        let intersection = aChars.intersection(bChars)
        let union = aChars.union(bChars)
        guard !union.isEmpty else { return 0 }
        return Double(intersection.count) / Double(union.count)
    }
}
