import XCTest
@testable import ChatXCore

final class MemoryItemTests: XCTestCase {

    func test_property_13_edit_changes_text_and_promotes_to_user() {
        let original = MemoryItem(
            text: "用户喜欢拿铁",
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0),
            source: .auto
        )
        var m = original
        let now = Date(timeIntervalSince1970: 1000)
        m.edit(text: "用户喜欢卡布奇诺", now: now)

        XCTAssertEqual(m.id, original.id, "id must be preserved")
        XCTAssertEqual(m.text, "用户喜欢卡布奇诺")
        XCTAssertEqual(m.updatedAt, now)
        XCTAssertEqual(m.source, .user, "source promotes to .user when text changed")
        XCTAssertEqual(m.createdAt, original.createdAt, "createdAt is immutable")
    }

    func test_property_13_no_change_preserves_source() {
        var m = MemoryItem(text: "x", source: .auto)
        let originalSource = m.source
        let originalText   = m.text
        let originalId     = m.id
        let now = Date(timeIntervalSince1970: 5000)

        m.edit(text: originalText, now: now) // same text

        XCTAssertEqual(m.id, originalId)
        XCTAssertEqual(m.text, originalText)
        XCTAssertEqual(m.source, originalSource, "source must be preserved when text unchanged")
        XCTAssertEqual(m.updatedAt, now)
    }

    func test_user_edit_stays_user_after_subsequent_edit() {
        var m = MemoryItem(text: "a", source: .user)
        m.edit(text: "b", now: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(m.source, .user)
    }
}
