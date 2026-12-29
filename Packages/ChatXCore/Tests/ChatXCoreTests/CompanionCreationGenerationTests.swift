import XCTest
@testable import ChatXCore

final class CompanionCreationGenerationTests: XCTestCase {

    func test_prompt_builder_uses_creation_parameters_for_avatar_prompt() {
        let parameters = CompanionCreationParameters(
            archetype: "Femme Fatale",
            visualStyle: "Photoreal",
            identity: "Female",
            ageRange: "22-27",
            age: 24,
            vibe: "Mysterious Loner",
            dynamic: "Secret Romance",
            spiceLevel: "Flirty",
            voice: "Warm Mature",
            role: "Writer",
            fantasyOrigin: "None",
            visibility: "Private"
        )

        let prompt = CharacterPromptBuilder.avatarPrompt(for: parameters)

        XCTAssertTrue(prompt.contains("Photoreal portrait"))
        XCTAssertTrue(prompt.contains("a 24-year-old adult Female"))
        XCTAssertTrue(prompt.contains("Femme Fatale personality"))
        XCTAssertTrue(prompt.contains("Writer styling"))
        XCTAssertTrue(prompt.contains("bright neutral daylight"))
    }

    func test_prompt_builder_adds_safety_negative_prompt_for_flirty() {
        let parameters = CompanionCreationParameters(
            archetype: "Girl Next Door",
            visualStyle: "Photoreal",
            identity: "Female",
            ageRange: "22-27",
            age: 24,
            vibe: "Mysterious Loner",
            dynamic: "Secret Romance",
            spiceLevel: "Flirty",
            voice: "Warm Mature",
            role: "Writer",
            fantasyOrigin: "None",
            visibility: "Private"
        )

        let negativePrompt = CharacterPromptBuilder.avatarNegativePrompt(for: parameters)

        XCTAssertTrue(negativePrompt.contains("fully clothed"))
        XCTAssertTrue(negativePrompt.contains("tasteful"))
        XCTAssertTrue(negativePrompt.contains("no explicit content"))
    }

    func test_mock_avatar_generation_returns_url_shaped_candidates_with_regenerate_count() async throws {
        let parameters = CompanionCreationParameters(
            archetype: "Ice Queen",
            visualStyle: "Anime",
            identity: "Female",
            ageRange: "28-35",
            age: 30,
            vibe: "Cold but Caring",
            dynamic: "Slow Burn",
            spiceLevel: "Sweet",
            voice: "Cold & Commanding",
            role: "CEO",
            fantasyOrigin: "None",
            visibility: "Public"
        )

        let candidates = try await MockAvatarGenerationService().generateAvatars(
            for: parameters,
            regenerateCount: 2
        )

        XCTAssertEqual(candidates.count, 1)
        XCTAssertTrue(candidates.allSatisfy { $0.urlString.hasPrefix("mock://velora/avatar/") })
        XCTAssertTrue(candidates.allSatisfy { $0.urlString.contains("regen=2") })
        XCTAssertTrue(candidates.allSatisfy { !$0.prompt.isEmpty })
        XCTAssertTrue(candidates.allSatisfy { $0.negativePrompt.contains("no explicit content") })
    }

    func test_mock_name_generation_returns_three_candidates() async throws {
        let parameters = CompanionCreationParameters(
            archetype: "Elegant Stranger",
            visualStyle: "3D Cinematic",
            identity: "Female",
            ageRange: "22-27",
            age: 24,
            vibe: "Mysterious Loner",
            dynamic: "Secret Romance",
            spiceLevel: "Flirty",
            voice: "Warm Mature",
            role: "Writer",
            fantasyOrigin: "None",
            visibility: "Private"
        )

        let names = try await MockNameSuggestionService().suggestNames(for: parameters)

        XCTAssertEqual(names.count, 3)
        // "Seraphine" was dropped from the suggestion pool (2026-07-28) —
        // BFL's image moderation refuses any prompt containing it, so a
        // character given that name could never generate a photo.
        XCTAssertTrue(names.contains("Séverine"))
        XCTAssertFalse(names.contains("Seraphine"))
    }

    func test_name_prompt_omits_none_fantasy_origin_as_noise() {
        let parameters = CompanionCreationParameters(
            archetype: "Femme Fatale",
            visualStyle: "Photoreal",
            identity: "Female",
            ageRange: "22-27",
            age: 24,
            vibe: "Mysterious Loner",
            dynamic: "Secret Romance",
            spiceLevel: "Flirty",
            voice: "Warm Mature",
            role: "Writer",
            fantasyOrigin: "None",
            visibility: "Private"
        )

        let prompt = CharacterPromptBuilder.namePrompt(for: parameters)

        XCTAssertFalse(prompt.contains("None"), "\"None\" fantasy origin must not leak into the prompt text")
        XCTAssertTrue(prompt.contains("Female character"))
    }

    func test_name_prompt_includes_a_real_fantasy_origin() {
        let parameters = CompanionCreationParameters(
            archetype: "Femme Fatale",
            visualStyle: "Photoreal",
            identity: "Female",
            ageRange: "22-27",
            age: 24,
            vibe: "Mysterious Loner",
            dynamic: "Secret Romance",
            spiceLevel: "Flirty",
            voice: "Warm Mature",
            role: "Writer",
            fantasyOrigin: "Vampire",
            visibility: "Private"
        )

        let prompt = CharacterPromptBuilder.namePrompt(for: parameters)

        XCTAssertTrue(prompt.contains("Vampire Female character"))
    }

    func test_name_prompt_explicitly_requires_first_names_only() {
        let parameters = CompanionCreationParameters(
            archetype: "Femme Fatale",
            visualStyle: "Photoreal",
            identity: "Female",
            ageRange: "22-27",
            age: 24,
            vibe: "Mysterious Loner",
            dynamic: "Secret Romance",
            spiceLevel: "Flirty",
            voice: "Warm Mature",
            role: "Writer",
            fantasyOrigin: "None",
            visibility: "Private"
        )

        let prompt = CharacterPromptBuilder.namePrompt(for: parameters)

        // Without this the model sometimes returns a full name (e.g. "Julia Sawyer"),
        // which doesn't match any existing official companion (all single first names).
        XCTAssertTrue(
            prompt.localizedCaseInsensitiveContains("first name only")
                || prompt.localizedCaseInsensitiveContains("no surname")
                || prompt.localizedCaseInsensitiveContains("no last name"),
            "prompt must explicitly forbid surnames/full names"
        )
    }
}
