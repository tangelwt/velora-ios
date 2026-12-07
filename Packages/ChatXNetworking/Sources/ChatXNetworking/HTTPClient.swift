import Foundation

/// Shared `URLSession` configured for both REST and SSE (Design §11).
///
/// - HTTP/2 multiplex is enabled by default by `URLSession`.
/// - `httpMaximumConnectionsPerHost = 6` to allow parallel TTS dispatch + ongoing chat.
/// - Long timeout for SSE (10 min); REST callers override via per-request timeout.
public actor HTTPClient {

    public static let shared = HTTPClient()

    public let session: URLSession

    public init() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 600   // SSE-friendly
        config.timeoutIntervalForResource = 600
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        // Pre-warm DNS / TLS by setting `httpShouldUsePipelining = false` (we want H/2).
        config.httpShouldUsePipelining = false
        self.session = URLSession(configuration: config)
    }
}
