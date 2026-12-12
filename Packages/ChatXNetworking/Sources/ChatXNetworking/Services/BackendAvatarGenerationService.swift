import Foundation
import ChatXCore

/// AvatarGenerationService implementation backed by the existing image pipeline.
/// Reuses `ImageService.generate` (already routed through the Velora Gateway).
/// The negative prompt is NOT sent to the provider: image providers we use (Gemini,
/// BFL/Flux) have no dedicated negative-prompt field, so folding it into the visible
/// prompt as an "Avoid: ..." clause puts explicit/sensitive words directly in the text
/// the provider's own content moderation scans — which trips it regardless of the
/// "Avoid" framing. The negative prompt is still computed and returned on the
/// candidate for callers that want to display or reuse it.
public final class BackendAvatarGenerationService: AvatarGenerationService, @unchecked Sendable {

    private let imageService: any ImageService

    public init(imageService: any ImageService) {
        self.imageService = imageService
    }

    public func generateAvatars(
        for parameters: CompanionCreationParameters,
        regenerateCount: Int,
        referenceImageB64: String?,
        faceLockAuthorized: Bool
    ) async throws -> [CompanionAvatarCandidate] {
        let basePrompt = CharacterPromptBuilder.avatarPrompt(for: parameters)
        let negativePrompt = CharacterPromptBuilder.avatarNegativePrompt(for: parameters)

        // Face-lock (same mechanism as chat photos): the uploaded photo rides
        // as the FLUX reference image and the prompt pins identity to it.
        let prompt = referenceImageB64 == nil
            ? basePrompt
            : "Use ONLY the facial identity, bone structure, and hair color/style from the reference image — this is a brand-new portrait of the SAME person. Keep the reference image's art style. " + basePrompt

        // 9:16, not a squarer 3:4 — this same image is reused as the full-screen chat
        // background elsewhere in the app, and 9:16 crops far less on the sides there
        // while still comfortably center-cropping to a square/circle avatar thumbnail.
        let request = ImageGenerateRequest(
            prompt: prompt,
            style: parameters.visualStyle,
            aspectRatio: .nineToSixteen,
            quality: .standard,
            inputImageB64: referenceImageB64,
            faceLockAuthorized: referenceImageB64 != nil && faceLockAuthorized ? true : nil
        )
        let response = try await imageService.generate(request)
        let candidate = CompanionAvatarCandidate(
            id: "\(response.imageId.uuidString)-\(regenerateCount)",
            urlString: response.url.absoluteString,
            prompt: prompt,
            negativePrompt: negativePrompt,
            referenceAssetID: response.referenceAssetID
        )
        return [candidate]
    }
}
