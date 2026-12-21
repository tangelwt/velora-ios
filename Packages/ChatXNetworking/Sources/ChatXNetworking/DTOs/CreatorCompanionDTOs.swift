import Foundation

public struct PublicCompanionDTO: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let age: Int
    public let subtitle: String
    public let tags: [String]
    public let relationshipStyle: String
    public let promptProfile: String
    public let avatarURL: String
    public let roomScene: String
    public let voiceId: String
    public let creatorId: String
    public let creatorDisplayName: String
    public let status: String
    public let isOfficial: Bool
    public let isUserCreated: Bool
    public let likeCount: Int
    public let usageCount: Int
    public let reportCount: Int
    /// Optional catalog extension. Older manifests continue to use the main portrait.
    public var emotionPhotos: [String: String]? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case age
        case subtitle
        case tags
        case relationshipStyle = "relationship_style"
        case promptProfile = "prompt_profile"
        case avatarURL = "avatar_url"
        case roomScene = "room_scene"
        case voiceId = "voice_id"
        case creatorId = "creator_id"
        case creatorDisplayName = "creator_display_name"
        case status
        case isOfficial = "is_official"
        case isUserCreated = "is_user_created"
        case likeCount = "like_count"
        case usageCount = "usage_count"
        case reportCount = "report_count"
        case emotionPhotos = "emotion_photos"
    }
}

public struct CompanionSubmitRequest: Codable, Sendable, Equatable {
    public let name: String
    public let age: Int
    public let subtitle: String
    public let tags: [String]
    public let relationshipStyle: String
    public let promptProfile: String
    public let avatarURL: String
    public let roomScene: String
    public let voiceId: String
    public let creatorDisplayName: String
    /// The character's id in the creator's app — lets the server dedupe
    /// resubmissions and verify ownership for creator-side delisting.
    public let sourceId: String
    public let userId: String
    /// Explicit publish intent (batch 3 default-private): the server only
    /// runs public review/publish for "public"; anything else (including
    /// a missing field from old clients) stays private.
    public let visibility: String
    public let licenseAcceptedAt: String

    enum CodingKeys: String, CodingKey {
        case name
        case age
        case subtitle
        case tags
        case relationshipStyle = "relationship_style"
        case promptProfile = "prompt_profile"
        case avatarURL = "avatar_url"
        case roomScene = "room_scene"
        case voiceId = "voice_id"
        case creatorDisplayName = "creator_display_name"
        case sourceId = "source_id"
        case userId = "user_id"
        case visibility
        case licenseAcceptedAt = "license_accepted_at"
    }

    public init(
        name: String,
        age: Int,
        subtitle: String,
        tags: [String],
        relationshipStyle: String,
        promptProfile: String,
        avatarURL: String,
        roomScene: String,
        voiceId: String,
        creatorDisplayName: String,
        sourceId: String = "",
        userId: String = "",
        licenseAcceptedAt: Date
    ) {
        self.name = name
        self.age = age
        self.subtitle = subtitle
        self.tags = tags
        self.relationshipStyle = relationshipStyle
        self.promptProfile = promptProfile
        self.avatarURL = avatarURL
        self.roomScene = roomScene
        self.voiceId = voiceId
        self.creatorDisplayName = creatorDisplayName
        self.sourceId = sourceId
        self.userId = userId
        self.visibility = "public"
        self.licenseAcceptedAt = licenseAcceptedAt.formatted(.iso8601)
    }
}

public struct CompanionUnpublishRequest: Codable, Sendable, Equatable {
    public let sourceId: String
    public let userId: String
    /// Explicit private intent, mirroring the submit contract.
    public let visibility: String

    enum CodingKeys: String, CodingKey {
        case sourceId = "source_id"
        case userId = "user_id"
        case visibility
    }

    public init(sourceId: String, userId: String, visibility: String = "private") {
        self.sourceId = sourceId
        self.userId = userId
        self.visibility = visibility
    }
}

public struct CompanionModerateRequest: Codable, Sendable, Equatable {
    public let companionId: String
    public let status: String
    public let appleId: String
    public let reason: String

    enum CodingKeys: String, CodingKey {
        case companionId = "companion_id"
        case status
        case appleId = "apple_id"
        case reason
    }

    public init(companionId: String, status: String, appleId: String, reason: String = "") {
        self.companionId = companionId
        self.status = status
        self.appleId = appleId
        self.reason = reason
    }
}

public struct CompanionReportRequest: Codable, Sendable, Equatable {
    public let companionId: String
    public let reason: String

    enum CodingKeys: String, CodingKey {
        case companionId = "companion_id"
        case reason
    }

    public init(companionId: String, reason: String) {
        self.companionId = companionId
        self.reason = reason
    }
}
