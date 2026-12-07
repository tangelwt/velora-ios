import Foundation
import SwiftData

/// All `@Model` types in ChatXStorage. Used to construct the `ModelContainer`.
public enum ChatXSchema {
    public static let allModels: [any PersistentModel.Type] = [
        Conversation.self,
        ChatMessage.self,
        StoredMemoryItem.self,
        QuotaRecord.self,
        ConsumablePackBalance.self,
        ImageGenerationRecord.self,
        VideoGenerationRecord.self,
        GuestSession.self
    ]
}
