import Foundation
import XCTest
@testable import ChatXCore

final class SpaceRelationshipTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_760_000_000)

    func testInvitationIsOptionalAndDoesNotLockProfileOrForceChat() throws {
        XCTAssertNil(SpaceRelationship.Chapter(role: .sua, episodeID: "vivienne-key"))
        XCTAssertNil(SpaceRelationship.Chapter(role: .vivienne, episodeID: "vivienne-scent"))
        var line = SpaceRelationship()
        XCTAssertFalse(line.available(.key, openingComplete: false, chat: false))
        XCTAssertNil(line.didOpen(.monday))
        XCTAssertNil(line.complete(.key, memoryID: nil))
        XCTAssertEqual(line.finishOpening(at: start), .firstFinished)
        XCTAssertNil(line.finishOpening(at: start.addingTimeInterval(60)))
        XCTAssertTrue(line.available(.key, openingComplete: true, chat: true))
        XCTAssertFalse(line.available(.monday, openingComplete: true, chat: false))
        line.decline(.key)
        line = try JSONDecoder().decode(SpaceRelationship.self, from: JSONEncoder().encode(line))
        XCTAssertFalse(line.available(.key, openingComplete: true, chat: true))
        XCTAssertTrue(line.available(.key, openingComplete: true, chat: false))
        XCTAssertEqual(line.didOpen(.key), .keyOpened)
        XCTAssertNil(line.didOpen(.key))
        XCTAssertEqual(line.complete(.key, memoryID: nil), .keyFinished)
        XCTAssertNil(line.complete(.key, memoryID: nil))
        XCTAssertTrue(line.available(.monday, openingComplete: true, chat: true))
        XCTAssertEqual(line.didOpen(.monday), .mondayOpened)
        XCTAssertEqual(line.complete(.monday, memoryID: nil), .mondayFinished)
        XCTAssertFalse(line.available(.monday, openingComplete: true, chat: true))
        XCTAssertTrue(line.available(.monday, openingComplete: true, chat: false))
    }

    func testOlderSaveCanContinueWithoutInflatingCohort() {
        var line = SpaceRelationship()
        XCTAssertTrue(line.available(.key, openingComplete: true, chat: true))
        XCTAssertNil(line.didOpen(.key))
        XCTAssertNil(line.complete(.key, memoryID: nil))
        XCTAssertTrue(line.available(.monday, openingComplete: true, chat: true))
        XCTAssertNil(line.chat(at: start, prompted: false))
    }

    func testD7OnlyOnceAndOnlyForUnpromptedSuccessfulChat() throws {
        var line = SpaceRelationship()
        _ = line.finishOpening(at: start)
        let d7 = start.addingTimeInterval(7 * 86400)
        XCTAssertNil(line.chat(at: d7.addingTimeInterval(-1), prompted: false))
        XCTAssertNil(line.chat(at: d7, prompted: true))
        var late = line
        XCTAssertNil(late.chat(at: d7.addingTimeInterval(86400), prompted: false))
        XCTAssertEqual(line.chat(at: d7, prompted: false), .daySeven)
        var restored = try JSONDecoder().decode(SpaceRelationship.self, from: JSONEncoder().encode(line))
        XCTAssertNil(restored.chat(at: d7.addingTimeInterval(1), prompted: false))
    }

    func testEchoRequiresLiveMemoryAndRespectsLanguageAndIntent() throws {
        for (answer, en, zh) in [
            ("Inside the front door. She made it in.", "front door", "门里侧"),
            ("跟照片放一起。这个故事我想私藏。", "photo", "照片"),
            ("Hang it up high. Touch it for luck at opening.", "luck", "彩头")
        ] {
            var line = SpaceRelationship()
            _ = line.finishOpening(at: start)
            _ = line.didOpen(.key)
            let memory = CompanionMemory(kind: .choice, subject: "Key", value: answer)
            XCTAssertNil(line.echo("旧钥匙呢", memory: memory, at: start))
            _ = line.complete(.key, memoryID: UUID())
            XCTAssertNil(line.echo("旧钥匙呢", memory: nil, at: start))
            XCTAssertNil(line.echo("I lost my key, can you help?", memory: memory, at: start))
            XCTAssertNil(line.echo("I walked past your bar and felt unsafe", memory: memory, at: start))
            let first = try XCTUnwrap(line.echo("Where’s the old key?", memory: memory, at: start))
            XCTAssertEqual(first.0, .keyAsked)
            XCTAssertTrue(first.1.contains(en))
            XCTAssertNil(line.echo("旧钥匙呢", memory: memory, at: start))
            XCTAssertTrue(try XCTUnwrap(line.echo("那把钥匙呢？", memory: memory,
                                                  at: start.addingTimeInterval(61))).1.contains(zh))
            XCTAssertNil(line.echo("刚路过你的酒吧", memory: memory, at: start.addingTimeInterval(3600)))
        }
    }

    func testRelatedChatCallbackIsUsedAtMostOnce() {
        var line = SpaceRelationship()
        _ = line.finishOpening(at: start)
        _ = line.didOpen(.key)
        _ = line.complete(.key, memoryID: UUID())
        let memory = CompanionMemory(kind: .choice, subject: "Key", value: "Inside the front door. She made it in.")
        XCTAssertEqual(line.echo("Just walked past the bar.", memory: memory, at: start)?.0, .keyCallback)
        XCTAssertNil(line.echo("刚路过你的酒吧", memory: memory, at: start.addingTimeInterval(864000)))
        XCTAssertNil(SpaceRelationship.Place(value: "Edited memory"))
    }
}
