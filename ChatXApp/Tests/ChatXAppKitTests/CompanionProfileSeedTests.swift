import XCTest
import ChatXCore
@testable import ChatXAppKit

final class CompanionProfileSeedTests: XCTestCase {

    func test_official_discover_profiles_match_initial_romantic_set() {
        let profiles = CompanionProfile.officialDiscover

        // Batch 1 (idols + ice queen + CEO) and Batch 2 (3 anime + 2 fantasy)
        // added 2026-07-16. Nyx and Celeste retired same day.
        XCTAssertEqual(profiles.map(\.displayName), [
            // "Seraphine" → "Vesper" (2026-07-28): BFL's image moderation
            // blocklists the name (a League of Legends champion), so photos
            // for that character were refused 100% of the time.
            "Aria", "Nina", "Vesper", "Dorian", "Ruby", "Chloe",
            "Sua", "Haru", "Minjun", "Elise", "Valentina",
            "Yuki", "Mei", "Ren", "Lyra", "Dante",
            "Vivienne", "Carmen", "Felix", "Kael", "Morgana"
        ])
        XCTAssertEqual(profiles.map(\.age), [24, 22, 27, 30, 23, 21, 23, 21, 24, 27, 32, 20, 22, 23, 25, 26, 34, 36, 25, 27, 24])
        XCTAssertTrue(profiles.allSatisfy(\.isOfficial))
        XCTAssertTrue(profiles.allSatisfy { !$0.isUserCreated })
    }

    func test_aria_profile_matches_figma_hero_companion() throws {
        let aria = try XCTUnwrap(CompanionProfile.officialDiscover.first)

        XCTAssertEqual(aria.id, "aria")
        XCTAssertEqual(aria.subtitle, "Your midnight muse")
        XCTAssertTrue(aria.personalityTags.contains("Intellectual"))
        XCTAssertEqual(aria.relationshipStyle, "Midnight muse romance")
    }

    func test_seraphine_profile_carries_mature_romantic_traits() throws {
        let seraphine = try XCTUnwrap(CompanionProfile.officialDiscover.first { $0.id == "seraphine" })

        XCTAssertEqual(seraphine.subtitle, "Mystery wrapped in silk")
        XCTAssertEqual(seraphine.personalityTags, ["Femme Fatale", "Mysterious Loner", "Cold but Caring", "Touch-Starved"])
        XCTAssertTrue(seraphine.hobbies.contains("perfume notes"))
        XCTAssertEqual(seraphine.relationshipStyle, "Secret Romance")
        XCTAssertTrue(seraphine.systemPromptProfile.contains("quietly touch-starved"))
    }

    func test_official_profiles_match_figma_make_companion_tags() {
        let tagsById = Dictionary(uniqueKeysWithValues: CompanionProfile.officialDiscover.map { ($0.id, $0.personalityTags) })

        XCTAssertEqual(tagsById["aria"], ["Intellectual", "Playful", "Empathetic"])
        XCTAssertEqual(tagsById["nina"], ["Nurturing", "Clingy", "Shy & Sweet"])
        XCTAssertEqual(tagsById["seraphine"], ["Femme Fatale", "Mysterious Loner", "Cold but Caring", "Touch-Starved"])
        XCTAssertEqual(tagsById["dorian"], ["Gentleman", "Confident", "Romantic", "Deep"])
        XCTAssertEqual(tagsById["ruby"], ["Bratty", "Hot-and-Cold Tease", "Touch-Starved", "Chaotic Wild Card"])
        XCTAssertEqual(tagsById["chloe"], ["Girl Next Door", "Shy & Sweet", "Nurturing"])
        XCTAssertEqual(tagsById["sua"], ["K-pop Idol", "Confident & Bossy", "Touch-Starved"])
        XCTAssertEqual(tagsById["haru"], ["K-pop Idol", "Clingy", "Chaotic Wild Card"])
        XCTAssertEqual(tagsById["minjun"], ["K-pop Idol", "Cold but Caring", "Mysterious Loner"])
        XCTAssertEqual(tagsById["elise"], ["Ice Queen", "Cold but Caring", "Touch-Starved"])
        XCTAssertEqual(tagsById["valentina"], ["Boss / CEO", "Dominant", "Confident & Bossy"])
        XCTAssertEqual(tagsById["yuki"], ["Anime", "Cold but Caring", "Bratty", "Touch-Starved"])
        XCTAssertEqual(tagsById["mei"], ["Anime", "Clingy", "Chaotic Wild Card", "Shy & Sweet"])
        XCTAssertEqual(tagsById["ren"], ["Anime", "Mysterious Loner", "Sarcastic", "Switch"])
        XCTAssertEqual(tagsById["lyra"], ["Elf", "Mysterious Loner", "Touch-Starved", "Cold but Caring"])
        XCTAssertEqual(tagsById["dante"], ["Vampire", "Dominant", "Sarcastic", "Cold but Caring"])
        XCTAssertEqual(tagsById["vivienne"], ["Femme Fatale", "Confident & Bossy", "Touch-Starved"])
        XCTAssertEqual(tagsById["carmen"], ["Confident & Bossy", "Nurturing", "Switch"])
        XCTAssertEqual(tagsById["felix"], ["Golden Retriever Boyfriend", "Nurturing", "Clingy"])
        XCTAssertEqual(tagsById["kael"], ["Bad Boy", "Sarcastic", "Dominant"])
        XCTAssertEqual(tagsById["morgana"], ["Goth", "Mysterious Loner", "Sarcastic", "Touch-Starved"])
    }

    func test_official_profiles_voice_ids() {
        let voiceIds = CompanionProfile.officialDiscover.map(\.voiceId)

        // Aria ("Paula") and Ruby ("Megan") use explicit Fish reference IDs;
        // Seraphine and Dorian still carry legacy names resolved via
        // resolveVoiceId.
        XCTAssertEqual(voiceIds, [
            "c2623f0c075b4492ac367989aee1576f",
            "98655a12fa944e26b274c535e5e03842",
            "Pulcherrima",
            "Charon",
            "fb43143e46f44cc6ad7d06230215bab6",
            "933563129e564b19a115bedd57b7406a",
            "87e2073002bf449fb8f7ea46129b72c6",
            "516c1f161c564c08a62dbd2d262560ca",
            "44d9a9dda3964dfda7ea64efac91f7b9",
            "32e344f53f114cfcbb7ed086f10f2403",
            "9a9cf47702da476aa4629e2506d4a857",
            "0089dce5fefb4c6ba9b9f2f0debe1ddc",
            "46745543e52548238593a3962be77e3a",
            "45c5d3723c9c42f598e4776dcfd5f02d",
            "b347db033a6549378b48d00acb0d06cd",
            "a5971a1fd805441aaf3b0bbe8c9f1ab6",
            "f7fe817b4b634c2cb763d240d95b1c2c",
            "e296306da5d449999f6e35c2b9f60aea",
            "0b74ead073f2474a904f69033535b98e",
            "f8dfe9c83081432386f143e2fe9767ef",
            "1ca7bc02099d47f1ae06b31f26875523"
        ])
    }
}
