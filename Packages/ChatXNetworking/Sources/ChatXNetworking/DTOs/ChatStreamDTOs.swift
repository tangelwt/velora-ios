import Foundation
import ChatXCore

/// Chat streaming request payload sent to `POST /v1/chat/stream` (Design §5.3).
public struct ChatStreamRequest: Codable, Sendable, Equatable {
    public let conversationId: UUID
    public let messages: [ChatMessageDTO]
    public let modelTierLabel: ModelTierLabel
    public let webSearch: Bool
    public let companionContext: CompanionContext?
    public let memories: [MemoryItem]?
    /// A one-off director's note for this turn (e.g. "speak first, the user
    /// hasn't said anything yet" for Call/Live auto-greetings, or "react to
    /// this gift"). Merged into the single system message server-side —
    /// NOT sent as its own `role: "system"` entry, because the Gateway
    /// rejects any request with more than one system message (anti prompt-
    /// injection guard) and Call/Live sending a second one made every
    /// auto-greeting and gift reaction fail with a 422 (owner report
    /// 2026-07-24, affected every companion, not just one).
    public let sceneInstruction: String?

    public init(
        conversationId: UUID,
        messages: [ChatMessageDTO],
        modelTierLabel: ModelTierLabel,
        webSearch: Bool = false,
        companionContext: CompanionContext? = nil,
        memories: [MemoryItem]? = nil,
        sceneInstruction: String? = nil
    ) {
        self.conversationId = conversationId
        self.messages = messages
        self.modelTierLabel = modelTierLabel
        self.webSearch = webSearch
        self.companionContext = companionContext
        self.memories = memories
        self.sceneInstruction = sceneInstruction
    }
}

/// One turn in a conversation as transmitted on the wire.
public struct ChatMessageDTO: Codable, Sendable, Equatable, Hashable {
    public let role: Role
    public let content: String
    /// Base64-encoded JPEG (no `data:` prefix), set only on the current
    /// turn's user message when a photo is attached. Not carried on
    /// historical messages to avoid re-sending every past photo on every
    /// subsequent turn.
    public let imageBase64: String?

    public enum Role: String, Codable, Sendable {
        case user
        case assistant
        case system
    }

    public init(role: Role, content: String, imageBase64: String? = nil) {
        self.role = role
        self.content = content
        self.imageBase64 = imageBase64
    }
}

/// Optional context for Companion conversations.
public struct CompanionContext: Codable, Sendable, Equatable {
    public let characterId: String
    public let displayName: String?
    public let relationshipStyle: String?
    public let promptProfile: String?
    public let outfitId: String?
    public let sceneId: String?
    public let roomScene: String?
    public let voiceId: String?
    public let memoryNamespace: String?

    public init(
        characterId: String = "aria",
        displayName: String? = nil,
        relationshipStyle: String? = nil,
        promptProfile: String? = nil,
        outfitId: String? = nil,
        sceneId: String? = nil,
        roomScene: String? = nil,
        voiceId: String? = nil,
        memoryNamespace: String? = nil
    ) {
        self.characterId = characterId
        self.displayName = displayName
        self.relationshipStyle = relationshipStyle
        self.promptProfile = promptProfile
        self.outfitId = outfitId
        self.sceneId = sceneId
        self.roomScene = roomScene
        self.voiceId = voiceId
        self.memoryNamespace = memoryNamespace
    }

    public init(companion: CompanionProfile) {
        self.init(
            characterId: companion.id,
            displayName: companion.displayName,
            relationshipStyle: companion.relationshipStyle,
            promptProfile: companion.systemPromptProfile,
            sceneId: companion.roomScene,
            roomScene: companion.roomScene,
            voiceId: companion.voiceId,
            memoryNamespace: companion.memoryNamespace
        )
    }
}

/// SSE event union as decoded by the App (Design §5.3).
///
/// Mapped from `event:` field values returned by the Gateway.
public enum SSEStreamEvent: Sendable, Equatable {
    case delta(text: String)
    case toolUse(name: String, input: Data)
    case moodUpdate(mood: Mood)
    case memoryUpdate(items: [MemoryItem])
    case moderationBlock(message: String)   // strict only
    case done(promptTokens: Int, completionTokens: Int, requestId: String)
}
