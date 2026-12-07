import Foundation
import ChatXNetworking

/// In-memory record of a generated video. Owned by `VideoViewModel` until
/// SwiftData persistence is wired (Requirement 6.4.4 / 6.6).
///
/// `mockColorSeed` deterministically picks a hue for the local placeholder
/// gradient so the gallery has visual variety even though no real network
/// video is fetched in Phase 1.
struct GeneratedVideo: Identifiable, Hashable, Sendable {
    let id: UUID
    let jobId: String
    let prompt: String
    let mode: VideoSubmitRequest.Mode
    let durationSeconds: Int
    let quality: VideoSubmitRequest.Quality
    let createdAt: Date
    let mockColorSeed: UInt32
    let resultURL: URL?

    init(
        id: UUID = UUID(),
        jobId: String,
        prompt: String,
        mode: VideoSubmitRequest.Mode = .textToVideo,
        durationSeconds: Int = 5,
        quality: VideoSubmitRequest.Quality = .standard,
        createdAt: Date = .now,
        mockColorSeed: UInt32 = UInt32.random(in: 0...UInt32.max),
        resultURL: URL? = nil
    ) {
        self.id = id
        self.jobId = jobId
        self.prompt = prompt
        self.mode = mode
        self.durationSeconds = durationSeconds
        self.quality = quality
        self.createdAt = createdAt
        self.mockColorSeed = mockColorSeed
        self.resultURL = resultURL
    }

    /// Video gallery thumbnails are 16:9 by convention — no aspect-ratio chooser
    /// is exposed in the UI.
    var aspectSize: (CGFloat, CGFloat) { (16, 9) }
}
