import Foundation
import XCTest
import ChatXCore

final class SpaceSeriesTests: XCTestCase {
    private func item(_ id: String, _ day: Int = 1, role: String = "vivienne", status: String = "published") throws -> SpaceEpisodeSummary {
        let json = """
        {"schema":"velora.space.episode/v1","episodeId":"\(id)","role":"\(role)",
        "version":1,"status":"\(status)","publishedAt":"2026-12-0\(day)T00:00:00Z",
        "title":{"en":"\(id)"},"invitation":{"en":"Come"},"entryNodeId":"arrival"}
        """
        return try JSONDecoder().decode(SpaceEpisodeSummary.self, from: Data(json.utf8))
    }

    func testOpeningThenKeyThenMondayThenCatchUp() throws {
        let items = try [item("vivienne-monday", 3), item("vivienne-key")]
        var line = SpaceRelationship()
        func shelf() -> SpaceSeries {
            SpaceSeries(role: .vivienne, openingFinished: line.firstFinished != nil,
                        line: line, published: items) { _ in .unread }
        }
        XCTAssertTrue(shelf().episodes.isEmpty)
        XCTAssertNil(shelf().next())
        _ = line.finishOpening(at: .now)
        _ = line.decline(.key)
        XCTAssertEqual(shelf().next()?.summary.episodeId, "vivienne-key")
        XCTAssertNil(shelf().next(excluding: "vivienne-key"))
        _ = line.didOpen(.key)
        _ = line.complete(.key, memoryID: nil)
        XCTAssertEqual(shelf().next()?.summary.episodeId, "vivienne-monday")
        _ = line.didOpen(.monday)
        _ = line.complete(.monday, memoryID: nil)
        XCTAssertNil(shelf().next())
        XCTAssertEqual(shelf().episodes.count, 2)
    }

    func testPublishedOnlyAndLatestAliasWithoutBypassingTheKey() throws {
        let items = try [item("vivienne-key"), item("vivienne-the-useless-key", 2),
                         item("other", 3, role: "sua"), item("draft", 4, status: "draft"),
                         item("vivienne-monday", 5), item("standalone", 6)]
        let shelf = SpaceSeries(role: .vivienne, openingFinished: true, line: .init(),
                                published: items) { _ in .unread }
        XCTAssertEqual(shelf.episodes.map { $0.summary.episodeId }, ["vivienne-the-useless-key","standalone"])
        XCTAssertEqual(shelf.next()?.summary.episodeId, "vivienne-the-useless-key")
    }

    func testAfterCatchUpNewPublicationsSurfaceOnBothOtherRoles() throws {
        for role in [FlagshipRole.sua, .odette] {
            let old = try item("older", role: role.rawValue)
            let new = try item("latest", 2, role: role.rawValue)
            func next(_ list: [SpaceEpisodeSummary], _ finished: Bool) -> String? {
                SpaceSeries(role: role, openingFinished: finished, line: .init(), published: list) {
                    $0.episodeId == "older" ? .finished : .unread
                }.next()?.summary.episodeId
            }
            XCTAssertNil(next([old], true))
            XCTAssertNil(next([old,new], false))
            XCTAssertEqual(next([old,new], true), "latest")
            XCTAssertNil(next([], true))
        }
    }

    func testHomeBannerDoesNotReintroduceTheOpeningDuringLaunchOrRefresh() throws {
        let items = try [item("vivienne-blackout", 3), item("vivienne-scent", 2), item("vivienne-train")]
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func shelf(opened: Bool = true, completed: Set<String> = ["vivienne-blackout"]) -> SpaceSeries {
            SpaceSeries(role: .vivienne, openingFinished: opened, line: .init(), published: items) {
                completed.contains($0.episodeId) ? .finished : .unread
            }
        }
        func art(_ series: SpaceSeries?, finished: Bool = true, failed: Bool = false) -> String {
            switch SpaceSeries.HomeBanner(openingFinished: finished, shelf: series,
                                          failed: failed, hasPro: false, now: now) {
            case .portrait: return "portrait"
            case .resolving: return "pending"
            case .episode(let episode): return episode.summary.episodeId
            }
        }

        XCTAssertEqual(art(nil, finished: false), "portrait")
        XCTAssertEqual(art(nil), "pending")
        XCTAssertEqual(art(shelf(opened: false)), "pending")
        let cached = shelf()
        XCTAssertEqual(art(cached), "vivienne-scent")
        XCTAssertEqual(art(cached, failed: true), "vivienne-scent")
        XCTAssertEqual(art(shelf()), "vivienne-scent")
        XCTAssertEqual(art(shelf(completed: ["vivienne-blackout", "vivienne-scent"])), "vivienne-train")
        XCTAssertEqual(art(shelf(completed: Set(items.map(\.episodeId)))), "portrait")
        XCTAssertEqual(art(nil, failed: true), "portrait")
    }

    func testCarouselFollowsEachRoleThroughSixPublishedStoriesWithoutLooping() throws {
        let paths: [(FlagshipRole, [String])] = [
            (.vivienne, ["key", "monday", "vinyl", "blackout", "scent", "train"]),
            (.sua, ["bunny", "row-seven", "jellies", "fourth", "laundry", "radio"]),
            (.odette, ["clay", "skates", "mitts", "dance", "fog", "pancakes"])
        ]
        for (role, names) in paths {
            let ids = names.map { role.rawValue + "-" + $0 }
            let list = try ids.enumerated().map { try item($1, 6 - $0, role: role.rawValue) }
            var line = SpaceRelationship()
            var done = Set<String>()
            func recommended() -> String? {
                SpaceSeries(role: role, openingFinished: line.firstFinished != nil,
                            line: line, published: list.reversed()) {
                    done.contains($0.episodeId) ? .finished : .unread
                }.next()?.summary.episodeId
            }
            XCTAssertNil(recommended())
            _ = line.finishOpening(at: .now)
            for id in ids {
                XCTAssertEqual(recommended(), id)
                XCTAssertEqual(recommended(), id, "Viewing a banner cannot consume it")
                if let chapter = SpaceRelationship.Chapter(role: role, episodeID: id) {
                    _ = line.didOpen(chapter)
                    _ = line.complete(chapter, memoryID: nil)
                }
                done.insert(id)
            }
            XCTAssertNil(recommended())
        }
    }

    func testResumeLatestInProgressAndIgnoreCurrentEpisode() throws {
        let items = try [item("a"), item("b", 2), item("c", 3)]
        let shelf = SpaceSeries(role: .vivienne, openingFinished: true, line: .init(), published: items) {
            switch $0.episodeId {
            case "a": .reading(Date(timeIntervalSince1970: 300))
            case "b": .reading(Date(timeIntervalSince1970: 200))
            default: .unread
            }
        }
        XCTAssertEqual(shelf.next()?.summary.episodeId, "a")
        XCTAssertEqual(shelf.next(excluding: "a")?.summary.episodeId, "b")
    }
}
