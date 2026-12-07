import Foundation

/// A single piece of companion context remembered about the user (Requirement 5.11).
///
/// Memory Items are persisted in SwiftData and synced via CloudKit when sync is enabled
/// (Requirement 5.11.7). The top-50 most-recent items by `updatedAt` are injected into
/// every Companion request (Requirement 5.11.3, Property 12).
public struct MemoryItem: Sendable, Codable, Identifiable, Hashable {
    public let id: UUID
    public var text: String
    public let createdAt: Date
    public var updatedAt: Date
    public var source: Source

    public enum Source: String, Sendable, Codable, CaseIterable {
        case auto   // extracted by the Gateway from a turn
        case user   // user-edited or user-added
    }

    public init(
        id: UUID = UUID(),
        text: String,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        source: Source = .auto
    ) {
        self.id = id
        self.text = text
        // Normalize to whole-millisecond precision so JSON round-trip via integer
        // milliseconds (or any human-readable wire format) is bit-exact. See
        // MemoryJSONCodec doc for rationale.
        let normalizedCreated = MemoryItem.truncateToMs(createdAt)
        self.createdAt = normalizedCreated
        self.updatedAt = (updatedAt.map { MemoryItem.truncateToMs($0) }) ?? normalizedCreated
        self.source = source
    }

    private static func truncateToMs(_ d: Date) -> Date {
        // Round to whole milliseconds since epoch.
        let ms = (d.timeIntervalSince1970 * 1000.0).rounded()
        return Date(timeIntervalSince1970: ms / 1000.0)
    }

    /// Apply a text edit. Required semantics (Requirement 5.11.5, Property 13):
    /// - `id` unchanged
    /// - `text` updated
    /// - `updatedAt` set to `now` (truncated to whole milliseconds for round-trip stability)
    /// - `source` becomes `.user` if and only if the text actually changed; otherwise
    ///   `source` is preserved.
    public mutating func edit(text newText: String, now: Date = Date()) {
        let changed = newText != self.text
        self.text = newText
        self.updatedAt = MemoryItem.truncateToMs(now)
        if changed {
            self.source = .user
        }
    }
}
