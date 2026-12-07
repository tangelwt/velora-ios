import XCTest
@testable import ChatXCore

final class CompanionProfileTests: XCTestCase {

    func test_discover_grid_mixes_official_and_user_roles_in_their_existing_order() {
        let official = Array(CompanionProfile.officialDiscover.prefix(3))
        let userCreated = (1...5).map(discoverUserProfile)

        XCTAssertEqual(
            CompanionProfile.discoverGridOrder(official + userCreated).map(\.id),
            [official[0].id, userCreated[0].id, userCreated[1].id, official[1].id,
             userCreated[2].id, userCreated[3].id, official[2].id, userCreated[4].id]
        )
    }

    func test_discover_grid_keeps_the_first_page_prefix_when_more_user_roles_load() {
        let official = Array(CompanionProfile.officialDiscover.prefix(2))
        let userCreated = (1...7).map(discoverUserProfile)
        let firstPage = CompanionProfile.discoverGridOrder(official + Array(userCreated.prefix(4)))
        let nextPage = CompanionProfile.discoverGridOrder(official + userCreated)

        XCTAssertEqual(Array(nextPage.prefix(firstPage.count)).map(\.id), firstPage.map(\.id))
        XCTAssertEqual(nextPage.suffix(3).map(\.id), userCreated.suffix(3).map(\.id))
    }

    func test_discover_grid_shows_every_role_when_one_source_runs_out() {
        let official = Array(CompanionProfile.officialDiscover.prefix(3))
        let userCreated = discoverUserProfile(1)

        XCTAssertEqual(CompanionProfile.discoverGridOrder([]), [])
        XCTAssertEqual(CompanionProfile.discoverGridOrder(official), official)
        XCTAssertEqual(CompanionProfile.discoverGridOrder([userCreated]), [userCreated])
        XCTAssertEqual(
            CompanionProfile.discoverGridOrder(official + [userCreated]).map(\.id),
            [official[0].id, userCreated.id, official[1].id, official[2].id]
        )
    }

    private func discoverUserProfile(_ index: Int) -> CompanionProfile {
        CompanionProfile.privateCreated(
            from: CompanionProfileDraft(
                displayName: "Creator role \(index)",
                age: 25,
                relationshipStyle: "Friend",
                personalityTags: [],
                visualDirection: "",
                voicePreference: "Leda"
            ),
            id: "user-\(index)"
        )
    }

    func test_private_created_profile_is_user_created_and_not_official() {
        let draft = CompanionProfileDraft(
            displayName: "Mira",
            age: 24,
            relationshipStyle: "Flirty best friend",
            personalityTags: ["Playful", "Warm"],
            visualDirection: "soft neon portrait",
            voicePreference: "Leda",
            avatarSource: .localImage(fileName: "mira.jpg")
        )

        let profile = CompanionProfile.privateCreated(from: draft, id: "custom-mira")

        XCTAssertEqual(profile.id, "custom-mira")
        XCTAssertEqual(profile.displayName, "Mira")
        XCTAssertEqual(profile.age, 24)
        XCTAssertEqual(profile.subtitle, "Flirty best friend")
        XCTAssertEqual(profile.relationshipStyle, "Flirty best friend")
        XCTAssertEqual(profile.personalityTags, ["Playful", "Warm"])
        XCTAssertEqual(profile.voiceId, "Leda")
        XCTAssertEqual(profile.avatarSource, .localImage(fileName: "mira.jpg"))
        XCTAssertFalse(profile.isOfficial)
        XCTAssertTrue(profile.isUserCreated)
    }

    func test_private_created_profile_builds_prompt_from_draft() {
        let draft = CompanionProfileDraft(
            displayName: "Elise",
            age: 29,
            relationshipStyle: "Slow romantic mentor",
            personalityTags: ["Artistic", "Calm"],
            visualDirection: "gallery evening portrait",
            voicePreference: "Pulcherrima"
        )

        let profile = CompanionProfile.privateCreated(from: draft, id: "custom-elise")

        XCTAssertTrue(profile.systemPromptProfile.contains("Elise"))
        XCTAssertTrue(profile.systemPromptProfile.contains("Slow romantic mentor"))
        XCTAssertTrue(profile.systemPromptProfile.contains("Artistic, Calm"))
        XCTAssertTrue(profile.systemPromptProfile.contains("gallery evening portrait"))
    }

    func test_private_created_profile_includes_advanced_profile_fields_in_prompt() {
        let draft = CompanionProfileDraft(
            displayName: "Seraphine",
            age: 24,
            relationshipStyle: "Secret Romance",
            personalityTags: ["Femme Fatale", "Cold but Caring"],
            visualDirection: "photoreal cinematic portrait",
            voicePreference: "Kore",
            backstory: "Former gallery curator who now writes at midnight.",
            greeting: "你来了……我还以为你不会赴约。",
            exampleLine: "Don't keep me waiting too long."
        )

        let profile = CompanionProfile.privateCreated(from: draft, id: "custom-seraphine")

        XCTAssertTrue(profile.systemPromptProfile.contains("Backstory: Former gallery curator who now writes at midnight."))
        XCTAssertTrue(profile.systemPromptProfile.contains("Opening greeting: 你来了……我还以为你不会赴约。"))
        XCTAssertTrue(profile.systemPromptProfile.contains("Example line: Don't keep me waiting too long."))
    }

    func test_possessive_partner_prompt_has_romantic_boundary_guardrails() {
        let draft = CompanionProfileDraft(
            displayName: "Rhea",
            age: 28,
            relationshipStyle: "Possessive Partner",
            personalityTags: ["Clingy", "Cold but Caring"],
            visualDirection: "cinematic night portrait",
            voicePreference: "Kore"
        )

        let profile = CompanionProfile.privateCreated(from: draft, id: "custom-rhea")

        XCTAssertTrue(profile.systemPromptProfile.contains("jealousy, clinginess, and wanting to feel prioritized"))
        XCTAssertTrue(profile.systemPromptProfile.contains("never control, threaten, degrade, isolate, or restrict"))
    }

    func test_memory_namespace_is_stable_and_companion_scoped() {
        let seraphine = CompanionProfile.officialDiscover.first { $0.id == "seraphine" }!
        let dorian = CompanionProfile.officialDiscover.first { $0.id == "dorian" }!

        XCTAssertEqual(seraphine.memoryNamespace, "velora.companion.seraphine")
        XCTAssertEqual(dorian.memoryNamespace, "velora.companion.dorian")
        XCTAssertNotEqual(seraphine.memoryNamespace, dorian.memoryNamespace)
    }

    func test_private_created_profile_memory_namespace_is_derived_from_id() {
        let draft = CompanionProfileDraft(
            displayName: "Mira",
            age: 24,
            relationshipStyle: "Flirty best friend",
            personalityTags: ["Playful", "Warm"],
            visualDirection: "soft neon portrait",
            voicePreference: "Leda"
        )

        let profile = CompanionProfile.privateCreated(from: draft, id: "Custom-Mira")

        XCTAssertEqual(profile.memoryNamespace, "velora.companion.custom-mira")
    }

    func test_user_created_profile_starts_private_and_can_be_submitted_for_publication() {
        let draft = CompanionProfileDraft(
            displayName: "Elise",
            age: 29,
            relationshipStyle: "Slow-burn romance",
            personalityTags: ["Calm", "Artistic"],
            visualDirection: "gallery evening portrait",
            voicePreference: "Pulcherrima"
        )

        let profile = CompanionProfile.privateCreated(from: draft, id: "custom-elise")

        XCTAssertEqual(profile.publishState, .privateOnly)
        XCTAssertTrue(profile.canSubmitForPublication)
        XCTAssertFalse(profile.isPubliclyVisible)
    }

    func test_public_draft_starts_pending_review() {
        let draft = CompanionProfileDraft(
            displayName: "Luna",
            age: 25,
            relationshipStyle: "Soft romance",
            personalityTags: ["Warm"],
            visualDirection: "soft portrait",
            voicePreference: "Kore",
            visibility: "Public"
        )

        let profile = CompanionProfile.privateCreated(from: draft, id: "custom-luna")

        guard case .pendingReview = profile.publishState else {
            return XCTFail("Public drafts must wait for moderation")
        }
        XCTAssertFalse(profile.isPubliclyVisible)
        XCTAssertFalse(profile.canSubmitForPublication)
    }

    func test_published_profile_is_publicly_visible() {
        let profile = CompanionProfile(
            id: "creator-luna",
            displayName: "Luna",
            age: 25,
            subtitle: "Soft-spoken night muse",
            relationshipStyle: "Gentle romance",
            personalityTags: ["Gentle"],
            hobbies: ["poetry"],
            systemPromptProfile: "Gentle and reflective.",
            imageName: "avatar_placeholder",
            roomScene: "moonlit_balcony",
            voiceId: "luna_soft",
            isOfficial: false,
            isUserCreated: true,
            isPremium: false,
            publishState: .published(creatorDisplayName: "Ava", publicSlug: "luna", publishedAt: Date(timeIntervalSince1970: 100))
        )

        XCTAssertTrue(profile.isPubliclyVisible)
        XCTAssertFalse(profile.canSubmitForPublication)
    }
}
