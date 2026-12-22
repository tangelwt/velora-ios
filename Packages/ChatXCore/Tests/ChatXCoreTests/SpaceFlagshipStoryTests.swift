import Foundation
import XCTest
@testable import ChatXCore

final class SpaceFlagshipStoryTests: XCTestCase {
    func testEveryRouteAndResumeWithoutMedia() throws {
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            XCTAssertEqual(act.storyID, role.storyID)
            XCTAssertNil(act.mix?.bgm)
            XCTAssertEqual(act.nodes.count, 7)
            var version = try JSONSerialization.jsonObject(with: JSONEncoder().encode(act)) as! [String: Any]
            var bare = version["nodes"] as! [[String: Any]]
            for i in bare.indices {
                for key in ["background", "fallbackAsset", "layers", "voice", "video", "camera"] { bare[i][key] = nil }
            }
            version["mix"] = nil
            version["nodes"] = bare
            let minimal = try StorySpaceAct.decode(JSONSerialization.data(withJSONObject: version), for: role)
            for source in [act, minimal] {
                for chinese in [false, true] {
                    var start = SharedStory()
                    start.start(at: .now)
                    let first = try XCTUnwrap(source.resume(start, position: nil))
                    for line in first.options {
                        let signal = try XCTUnwrap(source.resume(start, position: line.next))
                        XCTAssertTrue(signal.isSignal)
                        XCTAssertEqual(signal.id, line.next)
                        for meaning in signal.options {
                            let value = meaning.text.text(chinese: chinese)
                            XCTAssertEqual(StorySpaceAct.shortSignal(value), value)
                            XCTAssertEqual(SharedStory.signal(value, role: role)?.value, value)
                            var chosen = start
                            chosen.chooseSignal(at: .now)
                            let route = try restored(source, chosen, meaning.next)
                            let lines = route.spokenLines(chinese: chinese, immediateSignal: value)
                            XCTAssertTrue(lines.first?.contains(value) == true)
                            XCTAssertEqual(lines.count, route.lines.count + 1)
                            XCTAssertEqual(route.spokenLines(chinese: chinese).count, route.lines.count)
                            XCTAssertEqual(source.resume(chosen, position: nil)?.id, route.id)
                            var ends = Set<String>()
                            for choice in route.options {
                                var story = chosen
                                let branch: SharedStory.Branch = choice.action == .perform ? .duringService : .afterClosing
                                XCTAssertTrue(story.choose(branch))
                                let moment = try restored(source, story, choice.next)
                                XCTAssertEqual(moment.branch, branch)
                                XCTAssertEqual(source.resume(story, position: first.id)?.id, moment.id)
                                for boundary in moment.options {
                                    var completed = story
                                    XCTAssertTrue(completed.finish(at: .now))
                                    let end = try restored(source, completed, boundary.next)
                                    XCTAssertEqual(end.stage, .ending)
                                    XCTAssertTrue(end.options.isEmpty)
                                    XCTAssertEqual(source.resume(completed, position: nil)?.id, end.id)
                                    ends.insert(end.id)
                                }
                            }
                            XCTAssertEqual(ends.count, 2)
                        }
                    }
                }
            }
        }
    }

    func testCustomSignalLengthAndEcho() throws {
        let value = String(repeating: "👨‍👩‍👧", count: 20)
        XCTAssertNil(StorySpaceAct.shortSignal("   "))
        XCTAssertNil(StorySpaceAct.shortSignal("one\ntwo"))
        XCTAssertNil(StorySpaceAct.shortSignal(value + "a"))
        XCTAssertEqual(StorySpaceAct.shortSignal(" " + value + " "), value)
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            let echo = try XCTUnwrap(act.nodes.first { $0.stage == .route })
            let turn = echo.spokenLines(chinese: true, immediateSignal: value)
            XCTAssertEqual(turn.joined().components(separatedBy: value).count, 2)
            XCTAssertFalse(echo.spokenLines(chinese: true).joined().contains(value))
        }
    }

    func testConfigAndOptionalMedia() throws {
        let act = try StorySpaceAct.load(for: .odette)
        var raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(act)) as! [String: Any]
        var nodes = raw["nodes"] as! [[String: Any]]
        nodes[0]["layers"] = ["background": "emotion:night", "person": "bundle:person.png"]
        nodes[0]["voice"] = "https://example.invalid/line"
        nodes[0]["video"] = "bundle:loop.mov"
        raw["mix"] = ["bgm": "bundle:bed.m4a", "volume": 0.3, "duckRatio": 0.1]
        raw["nodes"] = nodes
        let configured = try StorySpaceAct.decode(JSONSerialization.data(withJSONObject: raw), for: .odette)
        let mix = try XCTUnwrap(configured.mix)
        XCTAssertEqual(mix.gain(speaking: false), 0.3, accuracy: 0.001)
        XCTAssertEqual(mix.gain(speaking: true), 0.03, accuracy: 0.001)
        XCTAssertEqual(mix.gain(speaking: false), 0.3, accuracy: 0.001)
        XCTAssertNotNil(configured.nodes.first?.layers)
        XCTAssertNotNil(StorySpaceAct.secureURL(configured.nodes.first?.voice))
        XCTAssertNil(StorySpaceAct.secureURL("file:///private/irrelevant"))
        XCTAssertNil(StorySpaceAct.secureURL("http://example.invalid/line"))
        XCTAssertNil(StorySpaceAct.secureURL(nil))
        nodes[1]["layers"] = ["background": "emotion:night"]
        raw["nodes"] = nodes
        let partial = try StorySpaceAct.decode(JSONSerialization.data(withJSONObject: raw), for: .odette)
        XCTAssertNil(partial.nodes[1].layers?.person)
        nodes[1]["id"] = "duplicate-or-missing"
        raw["nodes"] = nodes
        let broken = try JSONSerialization.data(withJSONObject: raw)
        XCTAssertThrowsError(try StorySpaceAct.decode(broken, for: .odette))
        XCTAssertEqual(try StorySpaceAct.load(for: .odette, override: broken).start, act.start)
        XCTAssertThrowsError(try StorySpaceAct.decode(JSONEncoder().encode(act), for: .sua))
    }

    private func restored(_ act: StorySpaceAct, _ story: SharedStory, _ position: String) throws -> StorySpaceAct.Node {
        let loaded = try JSONDecoder().decode(SharedStory.self, from: JSONEncoder().encode(story))
        let node = try XCTUnwrap(act.resume(loaded, position: position))
        XCTAssertEqual(node.id, position)
        return node
    }
}
