import Foundation

/// VideoService implementation that sends video jobs through the Velora Gateway.
/// Backend 负责 Google/Veo API 鉴权，App 端不持有 provider key。
public final class BackendVideoService: VideoService, @unchecked Sendable {

    private let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = GatewayBaseURL.current) {
        self.baseURL = baseURL
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        self.session = URLSession(configuration: config)
    }

    public func submit(_ request: VideoSubmitRequest) async throws -> String {
        throw VideoError.submitFailed("Video generation is temporarily unavailable.")
    }

    public func status(jobId: String) async throws -> VideoStatus {
        let reqBody: [String: Any] = [
            "provider": VeloraAIProvider.google.rawValue,
            "task_id": jobId
        ]
        let result = try await call(path: "v1/video/status", body: reqBody)
        return parseStatus(jobId: jobId, from: result)
    }

    public func subscribeProgress(jobId: String) -> AsyncThrowingStream<VideoStatus, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    let startedAt = Date()
                    let maxDuration: TimeInterval = 8 * 60
                    var pollCount = 0
                    while true {
                        try Task.checkCancellation()
                        let elapsed = Date().timeIntervalSince(startedAt)
                        if elapsed > maxDuration {
                            continuation.yield(VideoStatus(
                                jobId: jobId, status: .failed, progressPct: 0,
                                rawStatusText: "timeout"
                            ))
                            continuation.finish()
                            return
                        }
                        var current = try await self.status(jobId: jobId)
                        if current.status == .queued || current.status == .processing {
                            let synthetic: Int
                            switch elapsed {
                            case ..<30: synthetic = 5 + Int(elapsed / 30 * 20)
                            case 30..<120: synthetic = 25 + Int((elapsed - 30) / 90 * 45)
                            default: synthetic = min(95, 70 + Int((elapsed - 120) / 180 * 25))
                            }
                            let pct = max(current.progressPct, synthetic)
                            current = VideoStatus(
                                jobId: current.jobId, status: current.status,
                                progressPct: pct, resultURL: current.resultURL,
                                rawStatusText: current.rawStatusText
                            )
                        }
                        continuation.yield(current)
                        if current.status == .done || current.status == .failed {
                            continuation.finish()
                            return
                        }
                        pollCount += 1
                        let interval: UInt64 = pollCount < 10 ? 3_000_000_000 : 6_000_000_000
                        try await Task.sleep(nanoseconds: interval)
                    }
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    // MARK: - Helpers

    private func call(path: String, body: [String: Any]) async throws -> [String: Any] {
        let url = baseURL.appendingPathComponent(path)
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        BackendAuth.attach(to: &urlRequest)

        let (data, response) = try await session.data(for: urlRequest)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else { throw VideoError.httpError(statusCode) }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VideoError.invalidResponse
        }
        if let code = json["code"] as? Int, code != 10000 {
            let msg = json["message"] as? String ?? "code=\(code)"
            throw VideoError.submitFailed("[\(code)] \(msg)")
        }
        return (json["data"] as? [String: Any]) ?? json
    }

    private func parseStatus(jobId: String, from data: [String: Any]) -> VideoStatus {
        let statusStr = (data["status"] as? String ?? "").lowercased()
        let videoURL: URL? = {
            if let s = data["video_url"] as? String, let u = URL(string: s) { return u }
            if let arr = data["video_urls"] as? [String], let first = arr.first, let u = URL(string: first) { return u }
            return nil
        }()
        let status: VideoStatus.Status
        let progress: Int
        switch statusStr {
        case "done", "succeed", "success":
            status = .done; progress = 100
        case "failed", "error", "not_found", "expired":
            status = .failed; progress = 0
        case "generating", "processing", "running":
            status = .processing; progress = max((data["progress"] as? Int) ?? 0, 50)
        case "in_queue", "queued", "submitted", "pending", "":
            status = .queued; progress = max((data["progress"] as? Int) ?? 0, 5)
        default:
            status = .queued; progress = (data["progress"] as? Int) ?? 5
        }
        return VideoStatus(
            jobId: jobId, status: status, progressPct: progress,
            resultURL: videoURL, rawStatusText: statusStr
        )
    }
}
