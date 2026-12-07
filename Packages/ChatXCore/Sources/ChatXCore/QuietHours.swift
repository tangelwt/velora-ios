import Foundation

/// User-configured Do-Not-Disturb window for non-critical notifications (Requirement 7.7).
///
/// Both `start` and `end` are minute-of-day in [0, 1440). The window is **inclusive of
/// `start`, exclusive of `end`**. When `end < start`, the window wraps midnight
/// (e.g. 22:00 → 06:00).
///
/// Property 31 contract: `isInside(now, start, end)` matches the documented semantics
/// across day-rollover.
public struct QuietHours: Sendable, Codable, Equatable {

    public var startMinute: Int
    public var endMinute: Int

    public init(startMinute: Int, endMinute: Int) {
        precondition((0..<1440).contains(startMinute))
        precondition((0..<1440).contains(endMinute))
        self.startMinute = startMinute
        self.endMinute   = endMinute
    }

    /// Disabled window: same start and end means "no quiet hours configured".
    public static let disabled = QuietHours(startMinute: 0, endMinute: 0)

    public var isDisabled: Bool { startMinute == endMinute }

    public func contains(minuteOfDay m: Int) -> Bool {
        precondition((0..<1440).contains(m))
        if isDisabled { return false }
        if startMinute < endMinute {
            return m >= startMinute && m < endMinute
        } else {
            // wraps midnight
            return m >= startMinute || m < endMinute
        }
    }
}
