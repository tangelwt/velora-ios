import XCTest
@testable import ChatXCore

final class MoodTests: XCTestCase {

    func test_known_raw_values() {
        XCTAssertEqual(Mood.parse("平静"), .calm)
        XCTAssertEqual(Mood.parse("开心"), .happy)
        XCTAssertEqual(Mood.parse("思考"), .thinking)
        XCTAssertEqual(Mood.parse("想念"), .missing)
    }

    func test_unknown_raw_value_returns_nil() {
        // Property 9: unknown moods leave the prior mood unchanged. The parser returns
        // nil so the caller can implement that.
        XCTAssertNil(Mood.parse(""))
        XCTAssertNil(Mood.parse("happy"))
        XCTAssertNil(Mood.parse("快乐"))
        XCTAssertNil(Mood.parse("平 静"))
    }

    func test_all_cases_are_in_closed_set() {
        let expected: Set<String> = ["平静", "开心", "思考", "想念"]
        let actual = Set(Mood.allCases.map { $0.rawValue })
        XCTAssertEqual(actual, expected)
    }
}
