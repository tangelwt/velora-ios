import Foundation

/// A single dispatched event from a `text/event-stream` byte stream.
///
/// Per the WHATWG HTML spec (Server-Sent Events), an event is dispatched whenever
/// an empty line is encountered, and consists of:
///   - `event` field (defaults to "message")
///   - `data` field (multi-line `data:` lines are joined with "\n")
///   - `id`    field (last received event ID)
///   - `retry` field (the reconnection time, in ms)
///
/// Field semantics: only the latest value for `event`, `id`, and `retry` is kept;
/// `data` accumulates across multiple lines.
public struct SSEEvent: Sendable, Equatable, Hashable {
    public let event: String
    public let data:  String
    public let id:    String?
    public let retry: Int?

    public init(event: String = "message", data: String = "", id: String? = nil, retry: Int? = nil) {
        self.event = event
        self.data  = data
        self.id    = id
        self.retry = retry
    }
}
