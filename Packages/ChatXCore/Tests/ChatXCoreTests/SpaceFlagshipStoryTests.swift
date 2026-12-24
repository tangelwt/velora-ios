import Foundation
import XCTest
@testable import ChatXCore

final class SpaceFlagshipStoryTests: XCTestCase {
    func testEveryRouteAndResumeWithoutMedia() throws {
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            XCTAssertEqual(act.storyID, role.storyID)
            XCTAssertEqual(act.mix?.bgm, "bundle:space-bar.m4a")
            XCTAssertEqual(act.nodes.count, role == .vivienne ? 7 : 6)
            var version = try JSONSerialization.jsonObject(with: JSONEncoder().encode(act)) as! [String: Any]
            var bare = version["nodes"] as! [[String: Any]]
            for i in bare.indices {
                for key in ["background", "fallbackAsset", "layers", "voice", "video", "camera"] { bare[i][key] = nil }
                XCTAssertFalse(act.nodes[i].shotNote.isEmpty)
            }
            version["mix"] = nil
            version["nodes"] = bare
            let minimal = try StorySpaceAct.decode(JSONSerialization.data(withJSONObject: version), for: role)
            for source in [act, minimal] {
                for chinese in [false, true] {
                    var start = SharedStory()
                    start.start(at: .now)
                    let first = try XCTUnwrap(source.resume(start, position: nil))
                    XCTAssertEqual(first.stage, .opening)
                    let moment = try restored(source, start, XCTUnwrap(first.autoNext))
                    XCTAssertEqual(moment.stage, .moment)
                    XCTAssertEqual(moment.options.count, 2)
                    for answer in moment.options {
                        var trust = try restored(source, start, answer.next)
                        if let next = trust.autoNext {
                            XCTAssertEqual(trust.stage, .interlude)
                            trust = try restored(source, start, next)
                        }
                        XCTAssertEqual(trust.stage, .confession)
                        XCTAssertEqual(trust.options.count, 2)
                        for response in trust.options {
                            let signal = try restored(source, start, response.next)
                            XCTAssertTrue(signal.isSignal)
                            XCTAssertEqual(signal.options.count, 3)
                            for meaning in signal.options {
                                let value = meaning.text.text(chinese: chinese)
                                XCTAssertEqual(StorySpaceAct.shortSignal(value), value)
                                XCTAssertEqual(SharedStory.signal(value, role: role)?.value, value)
                                var chosen = start
                                XCTAssertFalse(chosen.finishSpace(at: .now))
                                chosen.chooseSignal(at: .now)
                                let echo = try restored(source, chosen, meaning.next)
                                XCTAssertEqual(echo.stage, .echo)
                                let lines = echo.spokenLines(chinese: chinese, immediateSignal: value)
                                XCTAssertTrue(lines.first?.contains(value) == true)
                                XCTAssertEqual(lines.count, echo.lines.count + 1)
                                XCTAssertEqual(echo.spokenLines(chinese: chinese).count, echo.lines.count)
                                XCTAssertEqual(source.resume(chosen, position: nil)?.id, echo.id)
                                let end = try restored(source, chosen, XCTUnwrap(echo.autoNext))
                                XCTAssertEqual(end.stage, .ending)
                                XCTAssertTrue(end.options.isEmpty)
                                XCTAssertNotNil(end.handoff)
                                XCTAssertTrue(chosen.finishSpace(at: .now))
                                XCTAssertFalse(chosen.finishSpace(at: .now))
                                XCTAssertNil(chosen.branch)
                                XCTAssertEqual(source.resume(chosen, position: nil)?.id, end.id)
                            }
                        }
                    }
                }
            }
        }
    }

    func testFinalCopyAndChatClosings() throws {
        let fixtures: [(FlagshipRole, String, String, [String], String)] = [
            (.sua, "雨天便利店", "傍晚 6:47 · 雨下得正大",
             ["我还在。", "别走。", "明天见。"], "刚才……我心跳好快。你呢？"),
            (.vivienne, "凌晨 2:17", "凌晨 2:17 · 酒吧打烊",
             ["我在。", "今晚别走。", "只给你留的座位。"], "到家了吗？……敲三下给我听听。"),
            (.odette, "最后一分钟", "深夜 11:58 · 健身房最后一盏灯",
             ["现在可以放手了。", "我来计时。", "给自己留一分钟。"], "睡不着。……再陪我一分钟？")
        ]
        var events = Set<String>()
        for (role, title, scene, presets, final) in fixtures {
            let act = try StorySpaceAct.load(for: role)
            XCTAssertEqual(act.title.zh, title)
            XCTAssertEqual(act.node(act.start)?.scene.zh, scene)
            XCTAssertEqual(act.nodes.first(where: \.isSignal)?.options.map(\.text.zh), presets)
            XCTAssertEqual(act.nodes.compactMap(\.handoff).map(\.zh), [final])
            XCTAssertFalse(act.nodes.flatMap(\.lines).map(\.zh).contains(final))
            XCTAssertTrue(act.nodes.allSatisfy { $0.lines.allSatisfy { $0.zh.count <= 30 } })
            XCTAssertTrue(events.insert(act.closingEvent).inserted)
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
            let echo = try XCTUnwrap(act.nodes.first { $0.stage == .echo })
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
