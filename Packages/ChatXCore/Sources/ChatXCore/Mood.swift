import Foundation

/// Companion mood pill state. Closed set per Requirement 5.5.1.
///
/// The Gateway emits a `mood_update` SSE event with one of the four `rawValue` strings
/// (Requirement 5.5.2). Unknown raw strings leave the prior valid mood unchanged
/// (Property 9: "Mood-pill label well-formedness").
public enum Mood: String, Sendable, Codable, CaseIterable {
    case calm     = "平静"
    case happy    = "开心"
    case thinking = "思考"
    case missing  = "想念"

    /// Parse a server-emitted mood string. Returns `nil` for unknown values so the
    /// caller can preserve the prior mood (Property 9).
    public static func parse(_ raw: String) -> Mood? {
        Mood(rawValue: raw)
    }
}
