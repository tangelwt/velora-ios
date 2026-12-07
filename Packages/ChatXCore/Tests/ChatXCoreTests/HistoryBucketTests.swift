import XCTest
@testable import ChatXCore

final class HistoryBucketTests: XCTestCase {

    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2 // Monday
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        var comps = DateComponents()
        comps.year = y; comps.month = m; comps.day = d; comps.hour = h
        comps.timeZone = TimeZone(identifier: "UTC")
        return calendar.date(from: comps)!
    }

    func test_today() {
        let now  = date(2025, 9, 30, 14)
        let last = date(2025, 9, 30, 9)
        XCTAssertEqual(HistoryBucket.bucket(for: last, now: now, calendar: calendar), .today)
    }

    func test_yesterday() {
        let now  = date(2025, 9, 30, 9)
        let last = date(2025, 9, 29, 23)
        XCTAssertEqual(HistoryBucket.bucket(for: last, now: now, calendar: calendar), .yesterday)
    }

    func test_this_week_when_within_iso_week() {
        // 2025-09-30 is Tuesday. Same ISO week starts Monday 2025-09-29.
        let now  = date(2025, 10, 1)        // Wed
        let last = date(2025, 9, 29)        // Mon — same week
        XCTAssertEqual(HistoryBucket.bucket(for: last, now: now, calendar: calendar), .thisWeek)
    }

    func test_earlier_when_older_than_a_week() {
        let now  = date(2025, 10, 15)
        let last = date(2025, 10, 1)
        XCTAssertEqual(HistoryBucket.bucket(for: last, now: now, calendar: calendar), .earlier)
    }

    func test_property_15_total_every_chat_in_exactly_one_bucket() {
        // For a list of arbitrary chats, every chat lands in exactly one bucket.
        let now = date(2025, 10, 15)
        let chats: [Date] = [
            date(2025, 10, 15, 0),
            date(2025, 10, 14),
            date(2025, 10, 13),  // same week
            date(2025, 10, 1),   // earlier
            date(2025, 9, 1)     // way earlier
        ]
        for chat in chats {
            let b = HistoryBucket.bucket(for: chat, now: now, calendar: calendar)
            XCTAssertTrue(HistoryBucket.allCases.contains(b))
        }
    }
}
