import XCTest
import ChatXCore
@testable import ChatXNetworking

final class BackendAvatarGenerationServiceTests: XCTestCase {

    func test_generateAvatars_returns_a_single_candidate_from_the_underlying_image_service() async throws {
        let fakeImages = FakeImageService()
        let service = BackendAvatarGenerationService(imageService: fakeImages)

        let candidates = try await service.generateAvatars(for: Self.parameters, regenerateCount: 0)

        XCTAssertEqual(candidates.count, 1)
        let requestCount = await fakeImages.receivedRequests.count
        XCTAssertEqual(requestCount, 1)
    }

    func test_generateAvatars_sends_the_avatar_prompt_but_not_the_negative_prompt() async throws {
        let fakeImages = FakeImageService()
        let service = BackendAvatarGenerationService(imageService: fakeImages)

        let candidates = try await service.generateAvatars(for: Self.parameters, regenerateCount: 0)

        let requests = await fakeImages.receivedRequests
        let avatarPrompt = CharacterPromptBuilder.avatarPrompt(for: Self.parameters)
        let negativePrompt = CharacterPromptBuilder.avatarNegativePrompt(for: Self.parameters)
        XCTAssertTrue(requests.allSatisfy { $0.prompt.contains(avatarPrompt) })
        // The negative prompt lists explicit/sensitive terms (e.g. "explicit nudity") to avoid,
        // but providers like BFL/Flux have no dedicated negative-prompt field — sending this text
        // as part of the visible prompt trips their own content moderation instead of guiding it.
        XCTAssertFalse(
            requests.contains { $0.prompt.contains(negativePrompt) },
            "the negative prompt must not be sent to the image provider"
        )
        XCTAssertTrue(requests.allSatisfy { $0.style == Self.parameters.visualStyle })
        // The negative prompt is still surfaced on the returned candidate for callers that want it.
        XCTAssertTrue(candidates.allSatisfy { $0.negativePrompt == negativePrompt })
    }

    func test_generateAvatars_requests_a_9_16_aspect_ratio() async throws {
        // 9:16 matches the full-screen chat background this image is reused as, far
        // better than a squarer 3:4 crop would (see BackendAvatarGenerationService docs).
        let fakeImages = FakeImageService()
        let service = BackendAvatarGenerationService(imageService: fakeImages)

        _ = try await service.generateAvatars(for: Self.parameters, regenerateCount: 0)

        let requests = await fakeImages.receivedRequests
        XCTAssertTrue(requests.allSatisfy { $0.aspectRatio == .nineToSixteen })
    }

    func test_generateAvatars_propagates_the_underlying_image_service_error() async throws {
        let fakeImages = FakeImageService(failure: ImageError.generationFailed("moderated"))
        let service = BackendAvatarGenerationService(imageService: fakeImages)

        do {
            _ = try await service.generateAvatars(for: Self.parameters, regenerateCount: 0)
            XCTFail("expected the image service failure to propagate")
        } catch ImageError.generationFailed(let message) {
            XCTAssertEqual(message, "moderated")
        }
    }

    private static let parameters = CompanionCreationParameters(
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
}

/// Test double tracking every request it receives; concurrency-safe since the
/// service under test fires generate() calls concurrently.
private actor FakeImageService: ImageService {
    private(set) var receivedRequests: [ImageGenerateRequest] = []
    private var counter = 0
    private let failure: Error?

    init(failure: Error? = nil) {
        self.failure = failure
    }

    func generate(_ request: ImageGenerateRequest) async throws -> ImageGenerateResponse {
        receivedRequests.append(request)
        if let failure { throw failure }
        counter += 1
        let url = URL(string: "https://fake.velora/avatar/\(counter)")!
        return ImageGenerateResponse(imageId: UUID(), url: url, watermarked: false, costCents: 0)
    }
}
