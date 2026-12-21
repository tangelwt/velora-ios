import XCTest
@testable import ChatXCore

final class VivienneStoryTests: XCTestCase {
    private let night = Date(timeIntervalSince1970: 1_800_000_000)

    func testBothBranchesSurviveResumeAndCannotChangeAfterEnding() throws {
        for branch in VivienneStory.Branch.allCases {
            var story = VivienneStory()
            XCTAssertFalse(story.choose(branch))
            story.start(at: night)
            XCTAssertFalse(story.choose(branch))
            story.chooseSignal(at: night.addingTimeInterval(10))
            XCTAssertTrue(story.choose(branch))
            let partial = try JSONDecoder().decode(VivienneStory.self, from: JSONEncoder().encode(story))
            XCTAssertEqual(partial, story)
            story = partial
            XCTAssertTrue(story.finish(at: night.addingTimeInterval(100)))
            XCTAssertFalse(story.choose(branch == .duringService ? .afterClosing : .duringService))
            XCTAssertFalse(story.finish(at: night.addingTimeInterval(101)))
            XCTAssertEqual(story.branch, branch)
            XCTAssertEqual(story.memoryIDs.count, 3)
        }
    }

    func testSignalsCanBeEditedAndDeletingAnyMemoryStopsTheEcho() throws {
        let story = completedStory()
        var rows = try memories(story, boundary: .shared)
        let now = night.addingTimeInterval(4 * 86_400)
        XCTAssertEqual(story.echo(for: "Knock. Knock. Knock.", memories: rows, now: now, localHour: 10), .knock)
        XCTAssertEqual(story.echo(for: "敲三下", memories: rows, now: now, localHour: 10), .knock)
        rows[story.signalID] = try XCTUnwrap(CompanionMemory(kind: .signal, subject: "Paper star", value: "Stay"))
        XCTAssertNil(story.echo(for: "Three knocks", memories: rows, now: now, localHour: 10))
        XCTAssertEqual(story.echo(for: "Paper star", memories: rows, now: now, localHour: 10), .knock)
        for id in story.memoryIDs {
            var removed = rows
            removed.removeValue(forKey: id)
            XCTAssertNil(story.echo(for: "Paper star", memories: removed, now: now, localHour: 10))
            XCTAssertNil(story.echo(for: "I’m tired", memories: removed, now: now, localHour: 10))
        }
    }

    func testNaturalEchoWaitsAndHonorsThePrivateEnding() throws {
        var story = completedStory()
        let afterTwoDays = night.addingTimeInterval(48 * 3_600)
        let shared = try memories(story, boundary: .shared)
        let privateOnly = try memories(story, boundary: .afterClosing)
        XCTAssertNil(story.echo(for: "I’m tired", memories: shared, now: afterTwoDays.addingTimeInterval(-1), localHour: 23))
        XCTAssertNil(story.echo(for: "I’m tired of everything", memories: shared, now: afterTwoDays, localHour: 23))
        XCTAssertNil(story.echo(for: "Send me a photo, I’m tired", memories: shared, now: afterTwoDays, localHour: 23))
        XCTAssertNil(story.echo(for: "I’m tired", memories: privateOnly, now: afterTwoDays, localHour: 18))
        XCTAssertEqual(story.echo(for: "I’m tired", memories: privateOnly, now: afterTwoDays, localHour: 2), .callback)
        story.recordEcho(.callback, at: afterTwoDays)
        let nextDay = afterTwoDays.addingTimeInterval(86_400)
        XCTAssertNil(story.echo(for: "想你了", memories: shared, now: nextDay, localHour: 2))
        XCTAssertEqual(story.echo(for: "Three knocks", memories: shared, now: nextDay, localHour: 2), .knock)
        XCTAssertTrue(story.recordFollowUp(at: nextDay))
        XCTAssertFalse(story.recordFollowUp(at: nextDay))
    }

    func testReturnWindowIsAnchoredOnFirstExposureAndRecordedOnce() {
        var visit = VivienneStoryVisit(exposedAt: night)
        XCTAssertFalse(visit.recordReturn(at: night.addingTimeInterval(86_399)))
        XCTAssertTrue(visit.recordReturn(at: night.addingTimeInterval(86_400)))
        XCTAssertFalse(visit.recordReturn(at: night.addingTimeInterval(2 * 86_400)))
        var absent = VivienneStoryVisit(exposedAt: night)
        XCTAssertFalse(absent.recordReturn(at: night.addingTimeInterval(7 * 86_400 + 1)))
    }

    func testCustomSignalCannotBeEmptyMultilineOrUnbounded() {
        XCTAssertNil(VivienneStory.signal("  "))
        XCTAssertNil(VivienneStory.signal("hello\nworld"))
        XCTAssertNil(VivienneStory.signal(String(repeating: "暗", count: 81)))
        XCTAssertEqual(VivienneStory.signal("  想你了  ")?.value, "想你了")
    }

    private func completedStory() -> VivienneStory {
        var story = VivienneStory()
        story.start(at: night)
        story.chooseSignal(at: night)
        story.choose(.duringService)
        story.finish(at: night)
        return story
    }

    private func memories(_ story: VivienneStory, boundary: VivienneStory.Boundary) throws -> [UUID: CompanionMemory] {
        [
            story.signalID: try XCTUnwrap(VivienneStory.signal("I miss you")),
            story.choiceID: try XCTUnwrap(CompanionMemory(kind: .choice, subject: "Piano", value: boundary.memoryValue)),
            story.dateID: try XCTUnwrap(CompanionMemory(kind: .date, subject: "Second glass", value: "2026-12-21"))
        ]
    }
}
