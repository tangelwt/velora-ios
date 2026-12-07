import XCTest
@testable import ChatXCore

final class QuietHoursTests: XCTestCase {

    func test_disabled_window_excludes_everything() {
        let q = QuietHours.disabled
        XCTAssertTrue(q.isDisabled)
        XCTAssertFalse(q.contains(minuteOfDay: 0))
        XCTAssertFalse(q.contains(minuteOfDay: 720))
        XCTAssertFalse(q.contains(minuteOfDay: 1439))
    }

    func test_simple_window_22_to_06_wraps_midnight() {
        // 22:00 → 06:00 quiet hours
        let q = QuietHours(startMinute: 22*60, endMinute: 6*60)
        XCTAssertTrue (q.contains(minuteOfDay: 22*60))         // start (inclusive)
        XCTAssertTrue (q.contains(minuteOfDay: 23*60 + 30))    // late evening
        XCTAssertTrue (q.contains(minuteOfDay: 0))              // midnight
        XCTAssertTrue (q.contains(minuteOfDay: 5*60 + 59))     // 05:59 inside
        XCTAssertFalse(q.contains(minuteOfDay: 6*60))          // 06:00 exclusive end
        XCTAssertFalse(q.contains(minuteOfDay: 12*60))         // noon outside
        XCTAssertFalse(q.contains(minuteOfDay: 21*60 + 59))    // 21:59 outside
    }

    func test_simple_window_09_to_17_no_wrap() {
        // 09:00 → 17:00 quiet hours during the workday
        let q = QuietHours(startMinute: 9*60, endMinute: 17*60)
        XCTAssertFalse(q.contains(minuteOfDay: 8*60 + 59))
        XCTAssertTrue (q.contains(minuteOfDay: 9*60))
        XCTAssertTrue (q.contains(minuteOfDay: 16*60 + 59))
        XCTAssertFalse(q.contains(minuteOfDay: 17*60))
    }
}
