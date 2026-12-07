import Foundation

/// In-memory chat message used by the SwiftUI layer. Distinct from
/// `ChatXStorage.ChatMessage` (the SwiftData model) and `ChatXNetworking.ChatMessageDTO`
/// (the wire DTO) — this is the *view* representation, optimized for incremental UI updates.
struct ChatMessage: Identifiable, Equatable {

    let id: UUID
    let role: Role
    var content: String
    var streaming: Bool          // true while we are still appending deltas
    let createdAt: Date

    enum Role: String, Sendable {
        case user
        case assistant
    }

    init(id: UUID = UUID(), role: Role, content: String, streaming: Bool = false, createdAt: Date = .now) {
        self.id = id
        self.role = role
        self.content = content
        self.streaming = streaming
        self.createdAt = createdAt
    }
}
