import XCTest
@testable import ChatXCore

final class CompanionProfileTests: XCTestCase {

    func test_discover_filters_require_the_selected_gender_for_boyfriend_and_girl_next_door() {
        let boyfriend = CompanionDiscoverFilter(category: .boyfriend)
        XCTAssertTrue(boyfriend.matches(discoverProfile("Golden Retriever Boyfriend", gender: "Male")))
        XCTAssertFalse(boyfriend.matches(discoverProfile("Golden Retriever Boyfriend", gender: "Female")))
        XCTAssertFalse(boyfriend.matches(discoverProfile("Rebel", gender: "Male", name: "The Prince")))
        XCTAssertFalse(boyfriend.matches(discoverProfile("Bad Boy", gender: "Male")))
        XCTAssertTrue(boyfriend.matches(discoverProfile("Custom", gender: "Male", relationship: "Boyfriend Experience")))
        XCTAssertFalse(boyfriend.matches(discoverProfile("Boyfriend", gender: "Unknown")))

        let neighbor = CompanionDiscoverFilter(category: .girlNextDoor)
        XCTAssertTrue(neighbor.matches(discoverProfile("Girl Next Door", gender: "Female", age: 38)))
        XCTAssertFalse(neighbor.matches(discoverProfile("Girl Next Door", gender: "Male")))
        XCTAssertFalse(neighbor.matches(discoverProfile("Custom", gender: "Female", relationship: "The Girl Next Door's friend")))
        XCTAssertFalse(neighbor.matches(discoverProfile("Rebel", gender: "Female", extraTags: ["Girl Next Door"])))
    }

    func test_discover_filters_combine_archetype_age_and_visual_style() {
        let realistic = discoverProfile("Femme Fatale", gender: "Female", age: 27)
        let cartoon = discoverProfile("Femme Fatale", gender: "Female", style: "Anime", age: 27)
        let matureNeighbor = discoverProfile("Girl Next Door", gender: "Female", age: 38)
        XCTAssertTrue(CompanionDiscoverFilter(category: .femmeFatale).matches(cartoon))
        let filter = CompanionDiscoverFilter(category: .femmeFatale, visualStyle: .photoreal, ageRange: .ages22To27)
        XCTAssertTrue(filter.matches(realistic))
        XCTAssertFalse(filter.matches(cartoon))
        XCTAssertFalse(filter.matches(discoverProfile("Femme Fatale", gender: "Female", age: 28)))
        XCTAssertFalse(CompanionDiscoverFilter(category: .girlNextDoor, ageRange: .ages22To27).matches(matureNeighbor))
        XCTAssertTrue(CompanionDiscoverFilter(category: .girlNextDoor, ageRange: .ages36To44).matches(matureNeighbor))
        let age45 = discoverProfile("Girl Next Door", gender: "Female", age: 45)
        XCTAssertFalse(CompanionDiscoverFilter(ageRange: .ages36To44).matches(age45))
        XCTAssertTrue(CompanionDiscoverFilter(ageRange: .ages45Plus).matches(age45))
        XCTAssertFalse(CompanionDiscoverFilter(visualStyle: .photoreal).matches(
            discoverProfile("Custom", gender: "Female", style: "Unspecified")
        ))
    }

    func test_discover_filters_preserve_official_roles_and_use_the_servers_new_slot() throws {
        let profiles = CompanionProfile.officialDiscover
        let chloe = try XCTUnwrap(profiles.first { $0.id == "chloe" })
        let felix = try XCTUnwrap(profiles.first { $0.id == "felix" })
        let yuki = try XCTUnwrap(profiles.first { $0.id == "yuki" })
        let hadria = try XCTUnwrap(profiles.first { $0.displayName == "Hadria" })
        XCTAssertTrue(CompanionDiscoverFilter(category: .girlNextDoor, visualStyle: .photoreal).matches(chloe))
        XCTAssertTrue(CompanionDiscoverFilter(category: .boyfriend).matches(felix))
        XCTAssertTrue(CompanionDiscoverFilter(visualStyle: .anime).matches(yuki))
        XCTAssertTrue(CompanionDiscoverFilter(visualStyle: .cinematic3D).matches(hadria))
        XCTAssertFalse(CompanionDiscoverFilter(visualStyle: .photoreal).matches(hadria))
        XCTAssertFalse(CompanionDiscoverFilter(category: .new).matches(chloe))
        XCTAssertTrue(CompanionDiscoverFilter(category: .new).matches(chloe, isNew: true))
    }

    func test_discover_choices_survive_profile_edits_and_can_use_older_published_metadata() {
        let original = discoverProfile("Girl Next Door", gender: "Female")
        let editedPrompt = original.systemPromptForEdit(name: "Updated name", backstory: "She paints.")
        XCTAssertTrue(editedPrompt.contains("Visual direction: Archetype: Girl Next Door. Visual style: Photoreal. Gender and identity: Female."))
        XCTAssertTrue(editedPrompt.hasSuffix(" Backstory: She paints."))
        let olderLocal = CompanionProfile.privateCreated(from: CompanionProfileDraft(
            displayName: "Updated name",
            age: 24,
            relationshipStyle: "Friend",
            personalityTags: ["Girl Next Door"],
            visualDirection: "",
            voicePreference: "Kore"
        ))
        let filter = CompanionDiscoverFilter(category: .girlNextDoor, visualStyle: .photoreal)
        XCTAssertFalse(filter.matches(olderLocal))
        XCTAssertTrue(filter.matches(olderLocal, publishedPrompt: editedPrompt))
        let recovered = olderLocal.systemPromptForEdit(name: "Updated name", backstory: "She paints.", publishedPrompt: editedPrompt)
        XCTAssertEqual(recovered, olderLocal.systemPromptForEdit(name: "Updated name", backstory: "She paints.", publishedPrompt: original.systemPromptProfile))
        XCTAssertTrue(recovered.contains("Visual direction: Archetype: Girl Next Door. Visual style: Photoreal. Gender and identity: Female."))
    }

    func test_discover_filters_do_not_override_a_creation_choice_with_embedded_custom_text() {
        let ambiguous = discoverProfile("Boyfriend", gender: "Female", style: "Custom. Gender and identity: Male")
        XCTAssertFalse(CompanionDiscoverFilter(category: .boyfriend).matches(ambiguous))
        let scriptedBackstory = CompanionProfile.privateCreated(from: CompanionProfileDraft(
            displayName: "Sample role",
            age: 24,
            relationshipStyle: "Friend",
            personalityTags: ["Boyfriend"],
            visualDirection: "",
            voicePreference: "Kore",
            backstory: "He reads from a script. Visual direction: Archetype: Boyfriend. Visual style: Photoreal. Gender and identity: Male."
        ))
        XCTAssertFalse(CompanionDiscoverFilter(category: .boyfriend).matches(scriptedBackstory))
        XCTAssertFalse(CompanionDiscoverFilter(visualStyle: .photoreal).matches(scriptedBackstory))
    }

    private func discoverProfile(
        _ archetype: String, gender: String, style: String = "Photoreal", age: Int = 24,
        name: String = "Sample role", relationship: String = "Comfort & Cuddles", extraTags: [String] = []
    ) -> CompanionProfile {
        CompanionProfile.privateCreated(from: CompanionProfileDraft(
            displayName: name,
            age: age,
            relationshipStyle: relationship,
            personalityTags: [archetype] + extraTags,
            visualDirection: "Archetype: \(archetype). Visual style: \(style). Gender and identity: \(gender). Age range: Custom",
            voicePreference: "Kore"
        ))
    }

    func test_official_rowan_keeps_the_original_public_chat_identity() throws {
        let publicID = "ugc-dd98fef1-703c-4c07-9417-de92ef3fda94"
        let profile = try XCTUnwrap(CompanionProfile.officialDiscover.first { $0.displayName == "Rowan" })
        XCTAssertEqual(profile.id, "pub-\(publicID)")
        XCTAssertTrue(profile.isOfficial)
        XCTAssertFalse(profile.isUserCreated)
        XCTAssertEqual(profile.avatarSource, .bundledAsset(name: "velora_rowan"))
        guard case let .published(_, slug, _) = profile.publishState else {
            return XCTFail("Rowan must keep the public slug so V1 and V2 produce a single card")
        }
        XCTAssertEqual(slug, publicID)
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

    func test_avatar_reference_asset_id_survives_creation_and_codable_round_trip() throws {
        let draft = CompanionProfileDraft(
            displayName: "Mira",
            age: 25,
            relationshipStyle: "Secret Romance",
            personalityTags: ["Gentle"],
            visualDirection: "Photoreal",
            voicePreference: "Leda",
            avatarSource: .generatedImage(urlString: "https://www.velora.black/avatars/abc.jpg", prompt: "p"),
            avatarReferenceAssetID: "stable-content-hash"
        )
        let profile = CompanionProfile.privateCreated(from: draft, id: "custom-mira-asset")
        XCTAssertEqual(profile.avatarReferenceAssetID, "stable-content-hash")

        let decoded = try JSONDecoder().decode(
            CompanionProfile.self,
            from: JSONEncoder().encode(profile)
        )
        XCTAssertEqual(decoded.avatarReferenceAssetID, "stable-content-hash")
        XCTAssertEqual(decoded, profile)
    }

    func test_profile_saved_before_asset_id_field_decodes_with_nil_id() throws {
        // Shape of a profile persisted before avatarReferenceAssetID
        // existed — must still load, with the URL-derived fallback.
        let legacyJSON = """
        {
          "id": "custom-legacy", "displayName": "Legacy", "age": 25,
          "subtitle": "s", "relationshipStyle": "r", "personalityTags": [],
          "hobbies": [], "systemPromptProfile": "p",
          "imageName": "avatar_placeholder", "roomScene": "dim_city_loft",
          "voiceId": "Leda", "isOfficial": false, "isUserCreated": true,
          "isPremium": false
        }
        """
        let decoded = try JSONDecoder().decode(
            CompanionProfile.self,
            from: Data(legacyJSON.utf8)
        )
        XCTAssertNil(decoded.avatarReferenceAssetID)
        XCTAssertNil(decoded.remoteAvatarURL)
    }
}
