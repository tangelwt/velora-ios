import Foundation
import XCTest
@testable import ChatXCore

final class FlagshipStoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testOnlyCanonicalFlagshipsQualify() throws {
        XCTAssertEqual(Set(CompanionProfile.officialDiscover.compactMap(\.flagship)), [.sua, .vivienne])
        XCTAssertEqual(FlagshipRole(catalogID: "pub-" + FlagshipRole.odettePublication), .odette)
        XCTAssertEqual(FlagshipRole(catalogID: FlagshipRole.odettePublication), .odette)
        XCTAssertNil(FlagshipRole(catalogID: "odette"))
        XCTAssertNil(FlagshipRole(catalogID: "pub-ugc-unknown"))
        XCTAssertEqual(FlagshipRole.vivienne.cacheKey, "velora.vivienne.217.v1")
        XCTAssertEqual(FlagshipRole.vivienne.storyID, "vivienne_217")
        XCTAssertEqual(Set(FlagshipRole.allCases.map(\.cacheKey)).count, 3)
        XCTAssertEqual(Set(FlagshipRole.allCases.map(\.storyID)).count, 3)
    }

    func testSixEndingsAndPrivateBoundariesSurviveResume() throws {
        let later = now.addingTimeInterval(48 * 3600)
        for role in FlagshipRole.allCases {
            XCTAssertNotEqual(role.choiceName(.duringService), role.choiceName(.afterClosing))
            for branch in SharedStory.Branch.allCases {
                for boundary in SharedStory.Boundary.allCases {
                    let (state, rows) = try finished(role, branch, boundary)
                    let story = try JSONDecoder().decode(SharedStory.self, from: JSONEncoder().encode(state))
                    XCTAssertEqual(story.branch, branch)
                    XCTAssertEqual(story.echo(for: role.signalName, memories: rows, now: now, localHour: 15, role: role), .knock)
                    XCTAssertEqual(story.echo(for: "I’m tired", memories: rows, now: later, localHour: 15, role: role),
                                   boundary == .shared ? .callback : nil)
                    XCTAssertEqual(story.echo(for: "I’m tired", memories: rows, now: later, localHour: 2, role: role), .callback)
                    for other in FlagshipRole.allCases where other != role {
                        XCTAssertNil(story.echo(for: other.signalName, memories: rows, now: later, localHour: 2, role: role))
                    }
                }
            }
        }
    }

    func testEditedAndErasedMemoriesCannotReplayOldSignals() throws {
        let later = now.addingTimeInterval(48 * 3600)
        for (role, trigger, cue) in [(FlagshipRole.sua, "摸三下发夹", "我有点紧张"), (.odette, "轻碰两下表盘", "今天有点撑不住"), (.vivienne, "敲三下", "想你了")] {
            var (story, rows) = try finished(role, .afterClosing, .shared)
            XCTAssertEqual(story.echo(for: trigger, memories: rows, now: now, localHour: 15, role: role), .knock)
            XCTAssertEqual(story.echo(for: cue, memories: rows, now: later, localHour: 15, role: role), .callback)
            rows[story.signalID] = CompanionMemory(kind: .signal, subject: "Blue star", value: "Breathe")
            XCTAssertNil(story.echo(for: trigger, memories: rows, now: now, localHour: 15, role: role))
            XCTAssertEqual(story.echo(for: "Blue star", memories: rows, now: now, localHour: 15, role: role), .knock)
            for id in story.memoryIDs {
                let deleted = rows.filter { $0.key != id }
                XCTAssertNil(story.echo(for: "Blue star", memories: deleted, now: later, localHour: 15, role: role))
                XCTAssertNil(story.echo(for: cue, memories: deleted, now: later, localHour: 15, role: role))
            }
            story.recordEcho(.callback, at: later)
            XCTAssertNil(story.echo(for: cue, memories: rows, now: later.addingTimeInterval(90000), localHour: 15, role: role))
            XCTAssertTrue(story.recordFollowUp(at: later.addingTimeInterval(1)))
            XCTAssertFalse(story.recordFollowUp(at: later.addingTimeInterval(2)))
        }
    }

    func testPortraitPriorityAndSafeFallback() {
        let photos = ["night": "https://example.org/n", "affectionate": "https://example.org/a",
                      "familiar": "https://example.org/f", "jealous": "file:///bad"]
        XCTAssertNil(FlagshipPortrait.photo(in: [:], emotion: "missing", localHour: 1, hasRelationship: true))
        XCTAssertNil(FlagshipPortrait.photo(in: photos, emotion: "annoyed", localHour: 7, hasRelationship: false))
        XCTAssertEqual(FlagshipPortrait.photo(in: photos, emotion: "annoyed", localHour: 22, hasRelationship: true)?.path, "/n")
        XCTAssertEqual(FlagshipPortrait.photo(in: photos, emotion: "teasing", localHour: 2, hasRelationship: true)?.path, "/a")
        XCTAssertEqual(FlagshipPortrait.photo(in: photos, emotion: nil, localHour: 7, hasRelationship: true)?.path, "/f")
    }

    private func finished(_ role: FlagshipRole, _ branch: SharedStory.Branch, _ boundary: SharedStory.Boundary) throws -> (SharedStory, [UUID: CompanionMemory]) {
        var story = SharedStory()
        story.start(at: now)
        story.chooseSignal(at: now)
        XCTAssertTrue(story.choose(branch))
        XCTAssertTrue(story.finish(at: now))
        let rows = [
            story.signalID: try XCTUnwrap(SharedStory.signal("My meaning", role: role)),
            story.choiceID: try XCTUnwrap(CompanionMemory(kind: .choice, subject: role.choiceName(branch), value: role.boundaryValue(boundary))),
            story.dateID: try XCTUnwrap(CompanionMemory(kind: .date, subject: role.dateName, value: "2026-12-21"))
        ]
        return (story, rows)
    }
}
