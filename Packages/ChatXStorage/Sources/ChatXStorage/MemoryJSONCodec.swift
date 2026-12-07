import Foundation
import ChatXCore

/// Stable JSON codec for `MemoryItem` with field names `id`, `text`, `createdAt`,
/// `updatedAt`, `source` (Requirement 16.3, Property 34).
///
/// Dates are encoded as **integer milliseconds since epoch** rather than ISO-8601
/// strings. Reason: ISO-8601 only resolves to whole seconds (or to fractional seconds
/// with implementation-defined precision), and Swift's `Date` is a 64-bit double of
/// seconds since reference date. Round-tripping through ISO-8601 loses sub-second
/// precision, so `original != decoded` for any item created at sub-second granularity.
/// Milliseconds-since-epoch is a stable, lossless wire format.
public enum MemoryJSONCodec {

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        // Encode dates as integer milliseconds since epoch — lossless for any Date
        // produced by `MemoryItem.init` (which truncates to whole ms).
        e.dateEncodingStrategy = .millisecondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }

    public static func encode(_ item: MemoryItem) throws -> Data {
        try encoder().encode(item)
    }

    public static func decode(_ data: Data) throws -> MemoryItem {
        try decoder().decode(MemoryItem.self, from: data)
    }
}
