import Foundation

/// In-process mock that fakes an image-generation backend (Phase 1 — no real
/// 即梦/Flux endpoint is wired yet).
///
/// Honors the same `ImageService` contract as the future real adapter so the UI
/// layer changes nothing when we swap in a real Vapor + 即梦 pipeline. Behavior:
/// - Sleeps 1.5–2.5 s to simulate generation latency (matches the design spec
///   for the Ink-Spread reveal animation).
/// - Returns a deterministic-looking mock URL (never actually fetched by the
///   App — `DrawResultView` synthesizes a placeholder gradient locally).
/// - `watermarked` reflects the `userIsFree` flag passed at init, mirroring
///   Requirement 4.4.1: Free-tier images carry a watermark.
/// - Cost in cents is 20 (CN ¥0.20 per 即梦 Seedream 4.5 image).
public final actor MockImageService: ImageService {

    private let userIsFree: Bool

    public init(userIsFree: Bool = true) {
        self.userIsFree = userIsFree
    }

    public func generate(_ request: ImageGenerateRequest) async throws -> ImageGenerateResponse {
        // Simulate 1.5–2.5 s of generation latency. Cancellation propagates so
        // a UI "stop" gesture works correctly.
        let delayNanos = UInt64.random(in: 1_500_000_000...2_500_000_000)
        try await Task.sleep(nanoseconds: delayNanos)
        try Task.checkCancellation()

        let imageId = UUID()
        // Deterministic-shaped URL — never network-loaded; the App view
        // synthesizes a placeholder gradient from the prompt + metadata.
        let url = URL(string: "https://mock.chatx.app/img/\(imageId.uuidString.lowercased()).png")!

        return ImageGenerateResponse(
            imageId: imageId,
            url: url,
            watermarked: userIsFree,
            costCents: 20
        )
    }
}
