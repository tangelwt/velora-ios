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
    private let layered: Bool
    /// Account that owned the conversation when extraction started. The
    /// namespace is already account-scoped, but the server sync rides the
    /// current session — after a switch it would upload this account's
    /// memories under the next identity, so late results are discarded.
    private let expectedAccount: String?

    init(llm: any LLMService = DependencyContainer.live.llmService,
         modelContext: ModelContext,
         companionId: String,
         namespace: String = StoredMemoryItem.defaultNamespace,
         expectedAccount: String? = nil,
         layered: Bool = false) {
        self.llm = llm
        self.modelContext = modelContext
        self.companionId = companionId
        self.namespace = namespace
        self.expectedAccount = expectedAccount
        self.layered = layered
    }

    func extractMemories(userMessage: String, companionResponse: String) {
        guard AccountLocalCache.memoryNamespace(companionID: companionId) == namespace else { return }
        let segment = CompanionMemorySync.shared.completeTurn(namespace)
        let trimmed = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 5 else { return }

        let revision = CompanionMemorySync.shared.revision(namespace)
        Task {
            do {
                if layered {
                    let memories = try await callLLMForLayeredExtraction(userMessage: trimmed, companionResponse: companionResponse)
                    guard BackendAuth.sessionUserID == expectedAccount,
                          revision == CompanionMemorySync.shared.revision(namespace) else { return }
                    for memory in memories {
                        try saveLayeredMemory(memory, segment: segment)
                    }
                } else {
                    let memories = try await callLLMForExtraction(userMessage: trimmed, companionResponse: companionResponse)
                    guard BackendAuth.sessionUserID == expectedAccount,
                          revision == CompanionMemorySync.shared.revision(namespace) else { return }
                    for memory in memories {
                        try saveMemory(memory, segment: segment)
                    }
                }
            } catch {
                print("[MemoryExtractor] Could not save memory")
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

    private func callLLMForLayeredExtraction(userMessage: String, companionResponse: String) async throws -> [MemoryLayer.Extracted] {
        let prompt = """
        你是记忆分层助手。根据这一轮对话，判断要记下的内容属于哪一层。

        层只有三种：
        - fact：稳定事实，如姓名、生日、工作、家人、他明确说过的边界
        - preference：偏好，如喜欢什么、怎么称呼、节奏
        - shared_event：你们之间发生的事、答应过的事、还没做完的事。subject 用 open 表示还没结束，done 表示已经做完

        规则：
        1. 共同事件不能记成 fact
        2. 不要记关系阶段，阶段由系统计算
        3. 不要记问候、情绪或没有新信息的闲聊
        4. 没有值得记的内容就返回空数组
        5. 只返回 JSON 数组，例如 [{"layer":"fact","subject":"","text":"用户生日是3月2日"}]

        用户说：\(userMessage)
        AI回复：\(companionResponse)
        """

        var fullResponse = ""
        let request = ChatStreamRequest(
            conversationId: UUID(),
            messages: [ChatMessageDTO(role: .user, content: prompt)],
            modelTierLabel: .smart,
            companionContext: nil
        )
        for try await event in llm.chatStream(request) {
            if case .delta(let text) = event { fullResponse += text }
        }
        return parseLayeredMemories(from: fullResponse)
    }

    private func parseLayeredMemories(from response: String) -> [MemoryLayer.Extracted] {
        guard let startIdx = response.firstIndex(of: "["),
              let endIdx = response.lastIndex(of: "]"),
              let data = String(response[startIdx...endIdx]).data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return array.compactMap { row in
            MemoryLayer.classify(
                layer: row["layer"] as? String,
                subject: row["subject"] as? String,
                text: row["text"] as? String ?? ""
            )
        }
    }

    private func saveLayeredMemory(_ extracted: MemoryLayer.Extracted, segment: Int) throws {
        guard !CompanionMemorySync.shared.isForgotten(extracted.text, scope: namespace) else { return }
        let memoryNamespace = namespace
        let descriptor = FetchDescriptor<StoredMemoryItem>(
            predicate: #Predicate { $0.namespace == memoryNamespace && !$0.pendingDeletion }
        )
        let existing = (try? modelContext.fetch(descriptor)) ?? []
        let plan = MemoryLayer.planWrite(
            existing: existing.map { $0.toValue() },
            extracted: extracted,
            forgotten: MemoryLayer.forgottenTexts(namespace: memoryNamespace)
        )
        switch plan.action {
        case .skip:
            return
        case .insert:
            let item = StoredMemoryItem(text: plan.text, namespace: memoryNamespace, source: "auto")
            modelContext.insert(item)
            try CompanionMemorySync.shared.stage([item], for: companionId)
            CompanionMemorySync.shared.index(item.id, segment: segment, scope: namespace)
        case .update:
            guard let id = plan.id, let item = existing.first(where: { $0.id == id }) else { return }
            item.text = plan.text
            item.updatedAt = .now
            try CompanionMemorySync.shared.stage([item], for: companionId)
            CompanionMemorySync.shared.index(item.id, segment: segment, scope: namespace)
        }
    }

    private func saveMemory(_ text: String, segment: Int) throws {
        guard !CompanionMemorySync.shared.isForgotten(text, scope: namespace) else { return }
        let memoryNamespace = namespace
        let descriptor = FetchDescriptor<StoredMemoryItem>(
            predicate: #Predicate { $0.namespace == memoryNamespace && !$0.pendingDeletion },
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
        try CompanionMemorySync.shared.stage([item], for: companionId)
        CompanionMemorySync.shared.index(item.id, segment: segment, scope: namespace)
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
