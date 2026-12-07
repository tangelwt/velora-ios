import Foundation
import SwiftData

@Model
public final class Conversation {

    @Attribute(.unique) public var id: UUID
    public var title: String                // ≤20 chars (Requirement 3.12)
    public var manualTitle: Bool
    public var lastMessageAt: Date
    public var archived: Bool
    public var modelTierLabel: String       // raw value of ModelTierLabel
    public var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \ChatMessage.conversation)
    public var messages: [ChatMessage] = []

    public init(
        id: UUID = UUID(),
        title: String = "",
        manualTitle: Bool = false,
        modelTierLabel: String = "fast",
        createdAt: Date = .now,
        lastMessageAt: Date? = nil,
        archived: Bool = false
    ) {
        self.id = id
        self.title = title
        self.manualTitle = manualTitle
        self.modelTierLabel = modelTierLabel
        self.createdAt = createdAt
        self.lastMessageAt = lastMessageAt ?? createdAt
        self.archived = archived
    }
}
