import Foundation

/// Chat history sidebar bucketing (Requirement 3.11.2, Property 15).
public enum HistoryBucket: String, Sendable, CaseIterable {
    case today
    case yesterday
    case thisWeek
    case earlier

    public var displayLabel: String {
        switch self {
        case .today:     return "今天"
        case .yesterday: return "昨天"
        case .thisWeek:  return "本周"
        case .earlier:   return "更早"
        }
    }

    /// Bucket a chat by its `lastMessageAt` relative to `now` in the device-local calendar.
    ///
    /// Semantics (Property 15 — total: every (chat, now) pair maps to exactly one bucket):
    /// - same calendar day → `.today`
    /// - 1 calendar day ago → `.yesterday`
    /// - 2..<7 calendar days ago AND in the same ISO week as `now` → `.thisWeek`
    /// - everything older → `.earlier`
    public static func bucket(
        for lastMessageAt: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> HistoryBucket {
        // Normalize to start-of-day to make day arithmetic exact.
        let startOfNow = calendar.startOfDay(for: now)
        let startOfLast = calendar.startOfDay(for: lastMessageAt)

        let days = calendar.dateComponents([.day], from: startOfLast, to: startOfNow).day ?? Int.max

        if days <= 0 { return .today }
        if days == 1 { return .yesterday }

        // "本周" — within the same ISO week as now (Mon-anchored).
        var weekCal = calendar
        weekCal.firstWeekday = 2 // Monday
        let nowWeek  = weekCal.component(.weekOfYear, from: startOfNow)
        let nowYear  = weekCal.component(.yearForWeekOfYear, from: startOfNow)
        let lastWeek = weekCal.component(.weekOfYear, from: startOfLast)
        let lastYear = weekCal.component(.yearForWeekOfYear, from: startOfLast)
        if nowWeek == lastWeek && nowYear == lastYear { return .thisWeek }

        return .earlier
    }
}
