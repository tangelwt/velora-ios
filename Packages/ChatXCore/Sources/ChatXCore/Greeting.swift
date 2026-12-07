import Foundation

/// Time-of-day greeting computation (Requirement 1.3).
///
/// Pure function — no `Date.now`, no environment access. The caller passes the
/// `minuteOfDay` (0..<1440) and the locale, and receives the greeting prefix.
/// This is deliberately small and isolated so Property 1 can exhaustively check
/// every minute boundary.
public enum Greeting {

    public enum Band: Sendable, Hashable {
        case morning   // 05:00 – 11:59
        case afternoon // 12:00 – 17:59
        case evening   // 18:00 – 04:59 (wraps midnight)
    }

    /// Bucket a minute-of-day to a band per Requirement 1.3.2/1.3.3/1.3.4.
    ///
    /// Boundaries are explicit:
    /// - 05:00 .. 11:59  → morning
    /// - 12:00 .. 17:59  → afternoon
    /// - 18:00 .. 23:59  → evening
    /// - 00:00 .. 04:59  → evening (wraps midnight)
    public static func band(forMinuteOfDay minute: Int) -> Band {
        precondition((0..<1440).contains(minute), "minute must be 0..<1440")
        let hour = minute / 60
        switch hour {
        case 5...11:  return .morning
        case 12...17: return .afternoon
        case 18...23, 0...4: return .evening
        default:
            preconditionFailure("unreachable; hour \(hour) outside 0..<24")
        }
    }

    /// Localized greeting prefix (Requirement 1.3.6 for English).
    public static func prefix(for band: Band, languageCode: String) -> String {
        switch (band, languageCode.lowercased()) {
        case (.morning,   "en"): return "Good morning"
        case (.afternoon, "en"): return "Good afternoon"
        case (.evening,   "en"): return "Good evening"
        case (.morning,   _):    return "早上好"
        case (.afternoon, _):    return "下午好"
        case (.evening,   _):    return "晚上好"
        }
    }
}
