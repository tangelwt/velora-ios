import XCTest
@testable import ChatXCore

final class GreetingTests: XCTestCase {

    // MARK: Property 1 — exhaustive minute boundaries

    func test_band_morning_05_00_to_11_59() {
        for minute in (5*60)...(11*60 + 59) {
            XCTAssertEqual(Greeting.band(forMinuteOfDay: minute), .morning, "minute=\(minute)")
        }
    }

    func test_band_afternoon_12_00_to_17_59() {
        for minute in (12*60)...(17*60 + 59) {
            XCTAssertEqual(Greeting.band(forMinuteOfDay: minute), .afternoon, "minute=\(minute)")
        }
    }

    func test_band_evening_18_00_to_23_59_and_00_00_to_04_59() {
        for minute in (18*60)...(23*60 + 59) {
            XCTAssertEqual(Greeting.band(forMinuteOfDay: minute), .evening, "minute=\(minute)")
        }
        for minute in 0...(4*60 + 59) {
            XCTAssertEqual(Greeting.band(forMinuteOfDay: minute), .evening, "minute=\(minute)")
        }
    }

    // MARK: Locale strings

    func test_chinese_default() {
        XCTAssertEqual(Greeting.prefix(for: .morning,   languageCode: "zh-Hans"), "早上好")
        XCTAssertEqual(Greeting.prefix(for: .afternoon, languageCode: "zh-Hans"), "下午好")
        XCTAssertEqual(Greeting.prefix(for: .evening,   languageCode: "zh-Hans"), "晚上好")
    }

    func test_english() {
        XCTAssertEqual(Greeting.prefix(for: .morning,   languageCode: "en"), "Good morning")
        XCTAssertEqual(Greeting.prefix(for: .afternoon, languageCode: "en"), "Good afternoon")
        XCTAssertEqual(Greeting.prefix(for: .evening,   languageCode: "en"), "Good evening")
    }

    func test_unknown_language_falls_back_to_chinese() {
        XCTAssertEqual(Greeting.prefix(for: .morning, languageCode: "fr"), "早上好")
    }

    // MARK: Total coverage of [0, 1440) — Property 1 strong form

    func test_every_minute_in_day_maps_to_exactly_one_band() {
        for minute in 0..<1440 {
            // Just calling without crashing is the totality requirement;
            // band semantics are covered above.
            _ = Greeting.band(forMinuteOfDay: minute)
        }
    }
}
