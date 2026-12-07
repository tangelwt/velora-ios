import Foundation

/// Streaming sentence boundary detector for TTS dispatch (Requirement 5.10.1).
///
/// Splits a continuously-arriving text stream into sentences using the punctuation
/// set `[".", "?", "!", "。", "？", "！"]` (Requirement 5.10.1). The detector emits a
/// sentence the moment a terminator is observed.
///
/// Property 10 contract:
/// "For all streamed text `t`, the sequence of sentences emitted by the sentence
/// detector concatenated with the residual buffer SHALL equal `t` exactly,
/// character-for-character. Each emitted sentence SHALL terminate with a character
/// from the punctuation set, OR be the final flushed residual."
///
/// Usage:
/// ```swift
/// var detector = SentenceDetector()
/// var sentences: [String] = []
/// for chunk in tokenStream {
///     sentences.append(contentsOf: detector.feed(chunk))
/// }
/// if let last = detector.flush() { sentences.append(last) }
/// ```
public struct SentenceDetector: Sendable {

    public static let terminators: Set<Character> = [".", "?", "!", "。", "？", "！"]

    private var buffer: String = ""

    public init() {}

    public var residual: String { buffer }

    public mutating func feed(_ chunk: String) -> [String] {
        var emitted: [String] = []
        for ch in chunk {
            buffer.append(ch)
            if Self.terminators.contains(ch) {
                emitted.append(buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        return emitted
    }

    /// Hard-flush at end of stream (`done` event). Returns the residual if any.
    public mutating func flush() -> String? {
        guard !buffer.isEmpty else { return nil }
        let r = buffer
        buffer.removeAll(keepingCapacity: true)
        return r
    }
}
