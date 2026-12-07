import Foundation

public protocol VideoService: Sendable {
    func submit(_ request: VideoSubmitRequest) async throws -> String       // jobId
    func status(jobId: String) async throws -> VideoStatus
    func subscribeProgress(jobId: String) -> AsyncThrowingStream<VideoStatus, Error>
}
