import XCTest
@testable import ChatXCore

final class StoryShotTests: XCTestCase {
    func testParseKeepsTheSpokenLineAndLastShot() {
        let parsed = StoryShot.parse("靠近一点。听。 [shot:near]")
        XCTAssertEqual(parsed.text, "靠近一点。听。")
        XCTAssertEqual(parsed.shot, "near")
        XCTAssertEqual(StoryShot.parse("我在听。").shot, nil)
    }

    func testEarlyScenesCannotJumpToTheBoudoir() {
        let early = StoryShot.allowed(role: .vivienne, stage: .moment, stayed: false)
        XCTAssertNil(StoryShot.accepted("boudoir", allowed: early))
        XCTAssertEqual(StoryShot.accepted("near", allowed: early), "near")
        let stay = StoryShot.allowed(role: .vivienne, stage: .ending, stayed: true)
        XCTAssertEqual(StoryShot.accepted("boudoir", allowed: stay), "boudoir")
        XCTAssertEqual(StoryShot.fallback(role: .vivienne, nodeID: "tomorrow", stayed: true), "boudoir")
        XCTAssertEqual(StoryShot.reference(role: .vivienne, shot: "door"), "bundle:vivienne-door.jpg")
        XCTAssertTrue(StoryShot.allowed(role: .sua, stage: .ending, stayed: true).isEmpty)
        let odetteEarly = StoryShot.allowed(role: .odette, stage: .moment, stayed: false)
        XCTAssertEqual(StoryShot.accepted("close", allowed: odetteEarly), "close")
        XCTAssertNil(StoryShot.accepted("tomorrow", allowed: odetteEarly))
        XCTAssertEqual(StoryShot.fallback(role: .odette, nodeID: "tomorrow", stayed: true), "tomorrow")
        XCTAssertEqual(StoryShot.reference(role: .odette, shot: "close"),
                       "https://www.velora.black/portraits/story/odette-close.jpg")
    }
}
