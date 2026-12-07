import Foundation
import SwiftData

@Model
public final class ChatMessage {

    @Attribute(.unique) public var id: UUID
    public var role: String                 // "user" | "assistant" | "system"
    public var content: String
    public var createdAt: Date
    public var truncated: Bool              // partial message (Requirement 14.3.2)
    public var imageRef: String?            // gallery item id

    public var conversation: Conversation?

    public init(
        id: UUID = UUID(),
        role: String,
        content: String,
        createdAt: Date = .now,
        truncated: Bool = false,
        imageRef: String? = nil,
        conversation: Conversation? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.truncated = truncated
        self.imageRef = imageRef
        self.conversation = conversation
    }
}
