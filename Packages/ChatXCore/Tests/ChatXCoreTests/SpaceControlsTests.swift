import Foundation
import XCTest
import ChatXCore

final class SpaceControlsTests: XCTestCase {
    private func envelope(_ overrides: [String: Any] = [:], schema: Int = 1) throws -> Data {
        var config: [String: Any] = [
            "rollout": 10, "order": ["sua","odette","vivienne"], "paused": ["invitations"],
            "featured": ["sua": ["episodeId": "sua-concert", "coverNodeId": "signal"]],
            "notice": ["en": "New", "zh-Hans": "新篇", "zh-Hant": "新篇章", "pt-BR": "Nova"],
            "promotion": ["en": "Early access"]
        ]
        config.merge(overrides) { _, new in new }
        return try JSONSerialization.data(withJSONObject: [
            "code": 0, "data": ["schema": schema, "revision": 4, "config": config] as [String: Any]
        ])
    }

    func testRolloutBoundaryAndGlobalPauses() throws {
        let value = try XCTUnwrap(SpaceControls.decode(envelope()))
        let inside = value.effective(bucket: 9), outside = value.effective(bucket: 10)
        XCTAssertEqual(inside.roles, [.sua, .odette, .vivienne])
        XCTAssertEqual(inside.pick(.sua)?.coverNodeId, "signal")
        XCTAssertEqual(outside.roles, FlagshipRole.allCases)
        XCTAssertTrue(outside.notice.isEmpty)
        XCTAssertNil(outside.pick(.sua))
        XCTAssertFalse(outside.invitationsEnabled)
        XCTAssertTrue(inside.downloadsEnabled)
        let stop = try XCTUnwrap(SpaceControls.decode(envelope(["paused": ["episodes"], "rollout": 0])))
        XCTAssertFalse(stop.effective(bucket: 0).episodesEnabled)
        XCTAssertFalse(stop.effective(bucket: 99).downloadsEnabled)
        let downloads = try XCTUnwrap(SpaceControls.decode(envelope(["paused": ["downloads"]])))
        XCTAssertTrue(downloads.config.episodesEnabled)
        XCTAssertFalse(downloads.config.downloadsEnabled)
    }

    func testCacheCannotRegressOrAcceptMalformedConfig() throws {
        XCTAssertNil(SpaceControls.decode(try envelope(), minimumRevision: 5))
        XCTAssertNil(SpaceControls.decode(try envelope(schema: 2)))
        XCTAssertNil(SpaceControls.decode(Data("invalid".utf8)))
        for bad in [["rollout": 101], ["order": ["sua","sua","odette"]], ["paused": ["payments"]],
                    ["notice": ["en": "https://example.invalid"]], ["featured": ["sua":
                        ["episodeId": "../other", "coverNodeId": "signal"]]]] as [[String: Any]] {
            XCTAssertNil(SpaceControls.decode(try envelope(bad)))
        }
    }

    func testCopyFollowsAppLanguageAndFallsBackToEnglish() throws {
        let value = try XCTUnwrap(SpaceControls.decode(envelope())).config
        for (locale, copy) in [("zh-Hans", "新篇"), ("zh-Hant", "新篇章"), ("pt-BR", "Nova"), ("es", "New")] {
            XCTAssertEqual(value.localized(value.notice, locale: Locale(identifier: locale)), copy)
        }
        XCTAssertNil(value.localized([:], locale: Locale(identifier: "fr")))
    }

    func testEditorialPickRespectsProgressAccessAndNarrative() throws {
        func item(_ id: String, _ day: Int, pro: Bool = false) throws -> SpaceEpisodeSummary {
            let text = """
            {"schema":"velora.space.episode/v1","episodeId":"\(id)","role":"vivienne",
            "version":1,"status":"published","publishedAt":"2026-12-0\(day)T00:00:00Z",
            "title":{"en":"Story"},"invitation":{"en":"Come"},"entryNodeId":"arrival",
            "spaceAccess":\(pro ? "{\"proOnly\":true}" : "null")}
            """
            return try JSONDecoder().decode(SpaceEpisodeSummary.self, from: Data(text.utf8))
        }
        let items = try [item("first", 4), item("wanted", 1), item("special", 2, pro: true)]
        var line = SpaceRelationship()
        _ = line.finishOpening(at: .now)
        func shelf(_ list: [SpaceEpisodeSummary], _ states: [String: SpaceSeries.Status] = [:]) -> SpaceSeries {
            SpaceSeries(role: .vivienne, openingFinished: true, line: line, published: list) {
                states[$0.episodeId] ?? .unread
            }
        }
        let s = shelf(items)
        XCTAssertEqual(s.next(preferredID: "wanted")?.summary.episodeId, "wanted")
        XCTAssertEqual(s.next(hasPro: false, preferredID: "special")?.summary.episodeId, "first")
        XCTAssertEqual(s.next(hasPro: true, preferredID: "special")?.summary.episodeId, "special")
        XCTAssertEqual(shelf(items, ["first": .reading(.now)]).next(preferredID: "wanted")?.summary.episodeId, "first")
        XCTAssertEqual(shelf(items, ["wanted": .finished]).next(preferredID: "wanted")?.summary.episodeId, "first")
        let series = try shelf(items + [item("vivienne-key", 3)])
        XCTAssertEqual(series.next(preferredID: "wanted")?.summary.episodeId, "vivienne-key")
    }
}
