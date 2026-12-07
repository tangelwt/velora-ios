import XCTest
import ChatXCore
@testable import ChatXStorage

final class CompanionProfileStoreTests: XCTestCase {

    func test_load_returns_empty_array_when_file_is_missing() throws {
        let store = CompanionProfileStore(fileURL: uniqueStoreURL())

        let profiles = try store.loadUserCreatedProfiles()

        XCTAssertEqual(profiles, [])
    }

    func test_saved_user_created_profiles_round_trip_through_disk() throws {
        let url = uniqueStoreURL()
        let store = CompanionProfileStore(fileURL: url)
        let mira = CompanionProfile.privateCreated(
            from: CompanionProfileDraft(
                displayName: "Mira",
                age: 24,
                relationshipStyle: "Flirty best friend",
                personalityTags: ["Playful", "Warm"],
                visualDirection: "soft neon portrait",
                voicePreference: "mira_soft_bright"
            ),
            id: "custom-mira"
        )
        let elise = CompanionProfile.privateCreated(
            from: CompanionProfileDraft(
                displayName: "Elise",
                age: 29,
                relationshipStyle: "Slow-burn romance",
                personalityTags: ["Calm", "Artistic"],
                visualDirection: "gallery evening portrait",
                voicePreference: "elise_low_calm"
            ),
            id: "custom-elise"
        )

        try store.saveUserCreatedProfiles([mira, elise])

        let reloaded = try CompanionProfileStore(fileURL: url).loadUserCreatedProfiles()
        XCTAssertEqual(reloaded, [mira, elise])
    }

    private func uniqueStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("json")
    }
}
