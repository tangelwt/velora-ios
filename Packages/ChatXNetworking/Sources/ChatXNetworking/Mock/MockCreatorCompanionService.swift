import Foundation

public final actor MockCreatorCompanionService: CreatorCompanionService {
    private var companions: [PublicCompanionDTO]

    public init(companions: [PublicCompanionDTO] = MockCreatorCompanionService.seed) {
        self.companions = companions
    }

    public func publicCompanions(limit: Int) async throws -> [PublicCompanionDTO] {
        Array(companions.filter { $0.status == "published" }.prefix(limit))
    }

    public func ranking(limit: Int) async throws -> [PublicCompanionDTO] {
        Array(companions
            .filter { $0.status == "published" }
            .sorted { $0.usageCount > $1.usageCount }
            .prefix(limit))
    }

    public func submit(_ request: CompanionSubmitRequest) async throws -> PublicCompanionDTO {
        let dto = PublicCompanionDTO(
            id: "mock-ugc-\(UUID().uuidString)",
            name: request.name,
            age: request.age,
            subtitle: request.subtitle,
            tags: request.tags,
            relationshipStyle: request.relationshipStyle,
            promptProfile: request.promptProfile,
            avatarURL: request.avatarURL,
            roomScene: request.roomScene,
            voiceId: request.voiceId,
            creatorId: "mock-user",
            creatorDisplayName: request.creatorDisplayName,
            status: "pending_review",
            isOfficial: false,
            isUserCreated: true,
            likeCount: 0,
            usageCount: 0,
            reportCount: 0
        )
        companions.append(dto)
        return dto
    }

    public func unpublish(_ request: CompanionUnpublishRequest) async throws {
        companions.removeAll { $0.id == request.sourceId }
    }

    public func adoptedCompanions(userId: String) async throws -> AdoptedCompanions {
        AdoptedCompanions(companions: [])
    }

    public func report(_ request: CompanionReportRequest) async throws {
        if let index = companions.firstIndex(where: { $0.id == request.companionId }) {
            let item = companions[index]
            companions[index] = PublicCompanionDTO(
                id: item.id,
                name: item.name,
                age: item.age,
                subtitle: item.subtitle,
                tags: item.tags,
                relationshipStyle: item.relationshipStyle,
                promptProfile: item.promptProfile,
                avatarURL: item.avatarURL,
                roomScene: item.roomScene,
                voiceId: item.voiceId,
                creatorId: item.creatorId,
                creatorDisplayName: item.creatorDisplayName,
                status: item.status,
                isOfficial: item.isOfficial,
                isUserCreated: item.isUserCreated,
                likeCount: item.likeCount,
                usageCount: item.usageCount,
                reportCount: item.reportCount + 1
            )
        }
    }

    public func blockCreator(creatorId: String, blocked: Bool = true) async throws {
        guard blocked else { return }
        companions.removeAll { $0.creatorId == creatorId }
    }

    public func moderate(companionId: String, status: String, reason: String) async throws {
        guard ["hidden", "rejected"].contains(status) else { return }
        companions.removeAll { $0.id == companionId }
    }

    public static let seed: [PublicCompanionDTO] = [
        PublicCompanionDTO(
            id: "official-aria",
            name: "Aria",
            age: 24,
            subtitle: "Your midnight muse",
            tags: ["Intellectual", "Playful", "Empathetic"],
            relationshipStyle: "Midnight muse romance",
            promptProfile: "Warm, emotionally intelligent romantic companion.",
            avatarURL: "asset://velora_aria",
            roomScene: "midnight_room",
            voiceId: "Leda",
            creatorId: "velora",
            creatorDisplayName: "Velora Official",
            status: "published",
            isOfficial: true,
            isUserCreated: false,
            likeCount: 2400,
            usageCount: 9100,
            reportCount: 0
        )
    ]
}
