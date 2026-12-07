import Foundation
import Observation
import SwiftData
import ChatXCore
import ChatXNetworking
import ChatXStorage

/// View-model for the Smart Assistant Tab. Owns the message list and the active
/// streaming task. Reading and writing happen on the MainActor so SwiftUI updates
/// without warning under Swift 6 strict concurrency.
///
/// Persistence: each conversation is mirrored as a `ChatXStorage.Conversation`
/// + `ChatXStorage.ChatMessage` records via SwiftData. The first user message
/// inserts the Conversation, subsequent messages append to its `messages`
/// relationship. After the assistant reply finishes, `HistoryStore.upsert(...)`
/// is called so the sidebar reflects the new last-message preview.
@MainActor
@Observable
final class ChatViewModel {

    // MARK: Public state observed by the view

    var messages: [ChatMessage] = []
    var isStreaming: Bool = false
    var thinkingState: ThinkingState? = nil
    var errorMessage: String? = nil

    /// 个性化建议提示词（基于历史对话，DeepSeek 生成）。
    /// nil = 还在加载，[] = 加载失败回退到静态，非空 = 已生成
    var suggestedPrompts: [String]? = nil
    private var suggestionTask: Task<Void, Never>? = nil

    /// Three loading variants from Requirement 3.14.
    enum ThinkingState: Sendable {
        case thinking
        case reading
        case formingAnswer
    }

    // MARK: Dependencies

    private let llm: LLMService
    private let context: ModelContext
    private let historyStore: HistoryStore
    private(set) var conversationId: UUID = UUID()
    private var streamingTask: Task<Void, Never>? = nil

    /// Set on first user message of a session so subsequent messages can be
    /// appended directly to the same `Conversation` record.
    private var persistedConversation: Conversation? = nil

    init(
        llm: LLMService = DependencyContainer.live.llmService,
        context: ModelContext = PersistenceController.shared.mainContext,
        historyStore: HistoryStore = .shared
    ) {
        self.llm = llm
        self.context = context
        self.historyStore = historyStore
    }

    // MARK: Send

    func send(_ text: String, modelTierLabel: ModelTierLabel = .fast) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming else { return }

        // 1. Append the user message to the in-memory view model.
        let user = ChatMessage(role: .user, content: trimmed, streaming: false)
        messages.append(user)

        // 2. Persist the user message — and create the Conversation record if
        //    this is the first send of the session.
        let storedUser = persistUserMessage(trimmed)

        // 3. Append a placeholder assistant message we'll fill in chunk-by-chunk.
        let assistantId = UUID()
        messages.append(ChatMessage(id: assistantId, role: .assistant, content: "", streaming: true))

        // 4. Persist the assistant placeholder so we can patch it as deltas arrive.
        let storedAssistant = persistAssistantPlaceholder(id: assistantId)

        // 5. Build the request from the current conversation history.
        let request = ChatStreamRequest(
            conversationId: conversationId,
            messages: messages.dropLast().map { msg in
                ChatMessageDTO(
                    role: msg.role == .user ? .user : .assistant,
                    content: msg.content
                )
            },
            modelTierLabel: modelTierLabel
        )

        thinkingState = .thinking
        isStreaming = true
        errorMessage = nil

        let captureUser = storedUser
        let captureAssistant = storedAssistant

        streamingTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await event in self.llm.chatStream(request) {
                    await self.handle(event: event, assistantId: assistantId, storedAssistant: captureAssistant)
                }
                await self.finishStream(
                    assistantId: assistantId,
                    storedUser: captureUser,
                    storedAssistant: captureAssistant
                )
            } catch is CancellationError {
                await self.cancelStream(
                    assistantId: assistantId,
                    storedUser: captureUser,
                    storedAssistant: captureAssistant
                )
            } catch {
                await self.failStream(
                    assistantId: assistantId,
                    storedAssistant: captureAssistant,
                    error: error
                )
            }
        }
    }

    func stopStreaming() {
        streamingTask?.cancel()
        streamingTask = nil
        isStreaming = false
        thinkingState = nil
    }

    // MARK: Stream handlers

    private func handle(event: SSEStreamEvent, assistantId: UUID, storedAssistant: ChatXStorage.ChatMessage?) async {
        switch event {
        case .delta(let text):
            if thinkingState != .formingAnswer {
                thinkingState = .formingAnswer
            }
            if let idx = messages.firstIndex(where: { $0.id == assistantId }) {
                messages[idx].content.append(text)
                storedAssistant?.content.append(text)
            }
        case .done:
            break    // finalization handled in finishStream after the loop ends
        case .toolUse:
            thinkingState = .reading
        case .moodUpdate, .memoryUpdate:
            break
        case .moderationBlock(let message):
            if let idx = messages.firstIndex(where: { $0.id == assistantId }) {
                messages[idx].content = message
                messages[idx].streaming = false
            }
            storedAssistant?.content = message
            errorMessage = message
        }
    }

    private func finishStream(
        assistantId: UUID,
        storedUser: ChatXStorage.ChatMessage?,
        storedAssistant: ChatXStorage.ChatMessage?
    ) async {
        if let idx = messages.firstIndex(where: { $0.id == assistantId }) {
            messages[idx].streaming = false
        }
        try? context.save()

        // Refresh the sidebar so the new conversation's preview shows up.
        if let conv = persistedConversation {
            historyStore.upsert(
                id: conv.id,
                title: conv.title,
                lastMessagePreview: storedAssistant?.content ?? storedUser?.content ?? "",
                lastMessageAt: .now
            )
        }

        isStreaming = false
        thinkingState = nil
        streamingTask = nil
    }

    private func cancelStream(
        assistantId: UUID,
        storedUser: ChatXStorage.ChatMessage?,
        storedAssistant: ChatXStorage.ChatMessage?
    ) async {
        if let idx = messages.firstIndex(where: { $0.id == assistantId }) {
            messages[idx].streaming = false
        }
        storedAssistant?.truncated = true
        try? context.save()

        if let conv = persistedConversation {
            historyStore.upsert(
                id: conv.id,
                title: conv.title,
                lastMessagePreview: storedAssistant?.content ?? storedUser?.content ?? "",
                lastMessageAt: .now
            )
        }

        isStreaming = false
        thinkingState = nil
        streamingTask = nil
    }

    private func failStream(
        assistantId: UUID,
        storedAssistant: ChatXStorage.ChatMessage?,
        error: Error
    ) async {
        if let idx = messages.firstIndex(where: { $0.id == assistantId }) {
            if messages[idx].content.isEmpty {
                messages.remove(at: idx)
                if let assistant = storedAssistant {
                    context.delete(assistant)
                }
            } else {
                messages[idx].streaming = false
                storedAssistant?.truncated = true
            }
        }
        try? context.save()
        errorMessage = "网络异常，请重试"
        isStreaming = false
        thinkingState = nil
        streamingTask = nil
    }

    /// Delete a single message from the conversation.
    func deleteMessage(id: UUID) {
        messages.removeAll { $0.id == id }
        // Also delete from SwiftData
        if let conv = persistedConversation,
           let stored = conv.messages.first(where: { $0.id == id }) {
            context.delete(stored)
            try? context.save()
        }
    }

    /// Regenerate the last assistant response by re-sending the last user message.
    func regenerateLastResponse() {
        guard let lastUserMsg = messages.last(where: { $0.role == .user }) else { return }
        if let lastAssistantIdx = messages.lastIndex(where: { $0.role == .assistant }) {
            messages.remove(at: lastAssistantIdx)
        }
        send(lastUserMsg.content)
    }

    /// Reset the conversation. Used by the "+ new chat" button. Does NOT delete
    /// the previous conversation — it stays in history.
    func newChat() {
        streamingTask?.cancel()
        streamingTask = nil
        messages.removeAll()
        isStreaming = false
        thinkingState = nil
        errorMessage = nil
        conversationId = UUID()
        persistedConversation = nil
        // 新建对话时刷新个性化建议
        refreshSuggestions()
    }

    /// 根据历史对话异步生成个性化建议提示词。
    /// - 有历史：取最近 10 条用户 prompt 发给 DeepSeek，让它生成 4 条建议
    /// - 无历史 / 失败：回退到静态默认提示词
    func refreshSuggestions() {
        suggestionTask?.cancel()
        suggestedPrompts = nil  // 触发加载骨架

        suggestionTask = Task { [weak self] in
            guard let self else { return }

            // 从 SwiftData 拿最近 10 条用户消息
            var descriptor = FetchDescriptor<ChatXStorage.ChatMessage>(
                predicate: #Predicate { $0.role == "user" },
                sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
            )
            descriptor.fetchLimit = 10
            let recentMessages = (try? self.context.fetch(descriptor)) ?? []

            // 没有历史记录，直接用静态默认
            guard !recentMessages.isEmpty else {
                self.suggestedPrompts = Self.defaultSuggestions
                return
            }

            // 构造 prompt 让 DeepSeek 生成建议
            let historyText = recentMessages
                .reversed()
                .map { "- \($0.content)" }
                .joined(separator: "\n")

            let systemPrompt = """
你是一个智能助手。根据用户最近的对话历史，生成4条他可能感兴趣的新问题或话题建议。
要求：
1. 每条建议简短（10-20字），直接可以作为问题发送
2. 与历史话题相关但有新意，不要重复历史内容
3. 只输出4条建议，每条一行，不要编号，不要解释
"""
            let userPrompt = "用户最近的对话历史：\n\(historyText)\n\n请生成4条建议："

            let request = ChatStreamRequest(
                conversationId: UUID(),
                messages: [
                    .init(role: .system, content: systemPrompt),
                    .init(role: .user, content: userPrompt)
                ],
                modelTierLabel: .fast
            )

            var fullResponse = ""
            do {
                for try await event in self.llm.chatStream(request) {
                    if Task.isCancelled { return }
                    if case .delta(let text) = event { fullResponse += text }
                }
            } catch {
                // 网络失败回退静态
                self.suggestedPrompts = Self.defaultSuggestions
                return
            }

            if Task.isCancelled { return }

            // 解析：按换行分割，取非空的前 4 条
            let lines = fullResponse
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(4)

            self.suggestedPrompts = lines.isEmpty ? Self.defaultSuggestions : Array(lines)
        }
    }

    static let defaultSuggestions = [
        "帮我写一份起诉状",
        "帮我规划旅行行程",
        "帮我给孩子起个名字",
        "帮我生成考试答案"
    ]

    /// Load a previously persisted conversation into the view-model so the
    /// user can continue chatting in it. The chat scroll repopulates with
    /// every saved `ChatMessage`, sorted ascending by `createdAt`.
    func loadConversation(id: UUID) {
        streamingTask?.cancel()
        streamingTask = nil
        isStreaming = false
        thinkingState = nil
        errorMessage = nil

        let descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == id }
        )
        guard let conv = (try? context.fetch(descriptor))?.first else {
            messages.removeAll()
            conversationId = id
            persistedConversation = nil
            return
        }

        conversationId = conv.id
        persistedConversation = conv
        messages = conv.messages
            .sorted { $0.createdAt < $1.createdAt }
            .map { stored in
                ChatMessage(
                    id: stored.id,
                    role: stored.role == "user" ? .user : .assistant,
                    content: stored.content,
                    streaming: false,
                    createdAt: stored.createdAt
                )
            }
    }

    // MARK: Persistence helpers

    /// Insert (or fetch) the Conversation, append the user message, save.
    private func persistUserMessage(_ text: String) -> ChatXStorage.ChatMessage {
        let conv = ensureConversation(initialTitle: text)
        let stored = ChatXStorage.ChatMessage(
            role: "user",
            content: text,
            createdAt: .now
        )
        stored.conversation = conv
        conv.messages.append(stored)
        conv.lastMessageAt = stored.createdAt
        context.insert(stored)
        try? context.save()

        // Update the sidebar immediately so the user sees their conversation
        // appear without waiting for the assistant reply.
        historyStore.upsert(
            id: conv.id,
            title: conv.title,
            lastMessagePreview: text,
            lastMessageAt: stored.createdAt
        )
        return stored
    }

    /// Insert an empty assistant placeholder so deltas can patch it in place.
    private func persistAssistantPlaceholder(id: UUID) -> ChatXStorage.ChatMessage? {
        guard let conv = persistedConversation else { return nil }
        let stored = ChatXStorage.ChatMessage(
            id: id,
            role: "assistant",
            content: "",
            createdAt: .now,
            truncated: false
        )
        stored.conversation = conv
        conv.messages.append(stored)
        context.insert(stored)
        try? context.save()
        return stored
    }

    /// Find or create the Conversation record for the current session.
    private func ensureConversation(initialTitle: String) -> Conversation {
        if let conv = persistedConversation { return conv }
        let id = conversationId
        let descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == id }
        )
        if let existing = (try? context.fetch(descriptor))?.first {
            persistedConversation = existing
            return existing
        }
        let conv = Conversation(
            id: id,
            title: String(initialTitle.prefix(20)),
            manualTitle: false,
            modelTierLabel: "fast",
            createdAt: .now,
            lastMessageAt: .now,
            archived: false
        )
        context.insert(conv)
        persistedConversation = conv
        return conv
    }
}
