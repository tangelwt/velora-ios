import Foundation

/// In-process mock that fakes a video-generation backend (Phase 1 — no real
/// 可灵/Pika endpoint is wired yet).
///
/// Honors the same `VideoService` contract as the future real adapter. Behavior:
/// - `submit(_:)` returns a fake `jobId` after a short network delay (~600ms).
/// - `subscribeProgress(jobId:)` yields a few status updates `queued → processing
///   25% → 50% → 75%`, then `done` with a deterministic mock URL ~6-8s total.
/// - Cancellation propagates so a UI "stop" gesture works.
///
/// The result `URL` is a `mock://` scheme that the App side never actually
/// loads — `VideoMessageBubble` synthesizes a placeholder using the same
/// gradient renderer the Draw tab uses, so the visual rhythm is consistent.
public final actor MockVideoService: VideoService {

    private var jobs: [String: Job] = [:]

    private struct Job {
        let prompt: String
        let durationSeconds: Int
        let quality: VideoSubmitRequest.Quality
        let createdAt: Date
    }

    public init() {}

    public func submit(_ request: VideoSubmitRequest) async throws -> String {
        try await Task.sleep(nanoseconds: 600_000_000)
        try Task.checkCancellation()
        let jobId = "mock-\(UUID().uuidString.prefix(8))"
        jobs[jobId] = Job(
            prompt: request.prompt,
            durationSeconds: request.durationSeconds,
            quality: request.quality,
            createdAt: .now
        )
        return jobId
    }

    public func status(jobId: String) async throws -> VideoStatus {
        // Mock: immediate "done" — used only for one-shot pollers. The
        // primary lifecycle path is `subscribeProgress` below.
        return VideoStatus(
            jobId: jobId,
            status: .done,
            progressPct: 100,
            resultURL: mockURL(for: jobId)
        )
    }

    public nonisolated func subscribeProgress(jobId: String) -> AsyncThrowingStream<VideoStatus, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    // Queued
                    continuation.yield(VideoStatus(jobId: jobId, status: .queued, progressPct: 0))
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    try Task.checkCancellation()

                    // Processing 25 / 50 / 75
                    for pct in [25, 50, 75] {
                        continuation.yield(VideoStatus(
                            jobId: jobId, status: .processing, progressPct: pct
                        ))
                        let delay = UInt64.random(in: 1_500_000_000...2_000_000_000)
                        try await Task.sleep(nanoseconds: delay)
                        try Task.checkCancellation()
                    }

                    // Done
                    continuation.yield(VideoStatus(
                        jobId: jobId,
                        status: .done,
                        progressPct: 100,
                        resultURL: mockURL(for: jobId)
                    ))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    private nonisolated func mockURL(for jobId: String) -> URL {
        URL(string: "mock://velora.app/video/\(jobId).mp4")!
    }
}
