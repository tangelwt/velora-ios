import Foundation
import XCTest
@testable import ChatXCore

final class SpaceFlagshipStoryTests: XCTestCase {
    func testOpeningReplayStartsAtFirstQuestionWithoutRewritingCompletedStory() throws {
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            var story = SharedStory()
            story.start(at: .now)
            story.chooseSignal(at: .now)
            let closing = try XCTUnwrap(act.resume(story, position: nil))
            let interrupted = StorySpaceVisit(start: act.start, checkpoint: closing.id,
                                              completed: story.completedAt != nil)
            XCTAssertEqual(interrupted.nodeID, closing.id)
            XCTAssertFalse(interrupted.isReplay)
            interrupted.record { XCTAssertTrue(story.finishSpace(at: .now)) }

            let saved = try XCTUnwrap(act.resume(story, position: nil))
            let replay = StorySpaceVisit(start: act.start, checkpoint: saved.id,
                                         completed: story.completedAt != nil)
            XCTAssertTrue(replay.isReplay)
            XCTAssertEqual(replay.nodeID, act.start)
            var node = try XCTUnwrap(act.node(replay.nodeID))
            for i in 0..<4 {
                XCTAssertNil(node.endingNotice)
                XCTAssertEqual(node.playerOptions.count, 3)
                let option = try XCTUnwrap(node.playerOptions.dropFirst(i % 3).first)
                replay.record { XCTFail("Replay must not save answers") }
                let next = try XCTUnwrap(act.node(option.next))
                XCTAssertNotEqual(node.background, next.background)
                node = next
            }
            XCTAssertNotNil(node.endingNotice)
            replay.record { XCTFail("Replay must not send the closing again") }
        }
    }

    func testRecoverOnlyBrokenSignalCheckpoints() throws {
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            let signal = try XCTUnwrap(act.nodes.first(where: \.isSignal))
            let question = try XCTUnwrap(act.nodes.first { $0.stage == .confession })
            var story = SharedStory()
            story.start(at: .now)
            for reply in [nil, "obsolete"] {
                XCTAssertEqual(act.resume(story, position: signal.id, replyID: reply)?.id, question.id)
            }
            for option in question.options {
                XCTAssertEqual(act.resume(story, position: signal.id, replyID: option.id)?.id, signal.id)
            }
            story.chooseSignal(at: .now)
            XCTAssertEqual(act.resume(story, position: signal.id, replyID: nil)?.stage, .ending)
            XCTAssertTrue(story.finishSpace(at: .now))
            XCTAssertEqual(act.resume(story, position: nil, replyID: nil)?.stage, .ending)
        }
    }

    func testGuestRekeyRetainsProgressAfterCoding() throws {
        var story = SharedStory()
        story.start(at: .now)
        story.chooseSignal(at: .now)
        XCTAssertTrue(story.finishSpace(at: .now))
        let account = SharedStory()
        let before = story.completedAt
        story.rekeyMemories([story.signalID: account.signalID, story.dateID: account.dateID,
                             story.choiceID: account.choiceID])
        let restored = try JSONDecoder().decode(SharedStory.self, from: JSONEncoder().encode(story))
        XCTAssertEqual(restored.memoryIDs, account.memoryIDs)
        XCTAssertEqual(restored.completedAt, before)
    }

    func testEndingActionMigrationAndPreparedVoiceKeys() throws {
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            let signal = try XCTUnwrap(act.nodes.first(where: \.isSignal))
            for choice in signal.options {
                XCTAssertEqual(act.legacySignalAction(choice.text.zh), choice.action)
                XCTAssertEqual(act.legacySignalAction(choice.text.en), choice.action)
            }
        }
        XCTAssertEqual(try StorySpaceAct.load(for: .vivienne).legacySignalAction("今晚别走"), .stay)
        XCTAssertEqual(StorySpaceAct.stayEnding(role: .vivienne, chinese: true)?.joined(separator: "\n"),
                       "上来吧。灯我留着。\n今晚不用再隔着吧台说话。")
        XCTAssertEqual(StorySpaceAct.stayEnding(role: .odette, chinese: false)?.joined(separator: "\n"),
                       "Door's locked. The watch is in your hand.\nThis minute, you call it.")
        XCTAssertNil(StorySpaceAct.stayEnding(role: .sua, chinese: true))
    }

    func testNodeSpokenTextIsWholeQuestionJoined() throws {
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            for node in act.nodes {
                for chinese in [false, true] {
                    // Playback speaks the entire node as one prepared
                    // clip, never only its last line.
                    XCTAssertEqual(node.spokenText(chinese: chinese),
                                   node.lines.map { $0.text(chinese: chinese) }
                                       .joined(separator: "\n"),
                                   "\(role) \(node.id)")
                    guard node.lines.count > 1,
                          let repeated = node.lines.first?.text(chinese: chinese)
                    else { continue }
                    XCTAssertTrue(node.spokenText(chinese: chinese).contains(repeated))
                    // A previous reply repeated as a line is removed
                    // from both the shown lines and the spoken clip.
                    let presented = node.presentedLines(chinese: chinese,
                                                        previousReply: repeated)
                    XCTAssertFalse(presented.contains(repeated))
                    XCTAssertEqual(node.spokenText(chinese: chinese,
                                                   previousReply: repeated),
                                   presented.joined(separator: "\n"))
                }
            }
        }
    }

    func testEveryRouteAndResumeWithoutMedia() throws {
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            XCTAssertEqual(act.storyID, role.storyID)
            XCTAssertEqual(act.nodes.count, 5)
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
                    XCTAssertEqual(first.options.count, 3)
                    XCTAssertEqual(source.resume(start, position: "knocks")?.id, "trust")
                    for opening in first.options {
                        let moment = try restored(source, start, opening.next)
                        XCTAssertEqual(moment.stage, .moment)
                        XCTAssertEqual(moment.options.count, 3)
                        for answer in moment.options {
                            let trust = try restored(source, start, answer.next)
                            XCTAssertEqual(trust.stage, .confession)
                            XCTAssertEqual(trust.options.count, 3)
                            for response in trust.options {
                                let signal = try restored(source, start, response.next)
                                XCTAssertTrue(signal.isSignal)
                                XCTAssertEqual(signal.options.count, 3)
                                for meaning in signal.options {
                                    let value = meaning.text.text(chinese: chinese)
                                    XCTAssertEqual(StorySpaceAct.shortSignal(value), value)
                                    XCTAssertEqual(SharedStory.signal(value, role: role)?.value, value)
                                    XCTAssertNotNil(meaning.reply)
                                    var chosen = start
                                    XCTAssertFalse(chosen.finishSpace(at: .now))
                                    chosen.chooseSignal(at: .now)
                                    let end = try restored(source, chosen, meaning.next)
                                    XCTAssertEqual(end.stage, .ending)
                                    XCTAssertTrue(end.options.isEmpty)
                                    XCTAssertNotNil(end.handoff)
                                    XCTAssertTrue(chosen.finishSpace(at: .now))
                                    XCTAssertFalse(chosen.finishSpace(at: .now))
                                    XCTAssertNil(chosen.branch)
                                    XCTAssertEqual(source.resume(chosen, position: "answer")?.id, end.id)
                                    XCTAssertEqual(source.resume(chosen, position: nil)?.id, end.id)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func testStoryCardAndLiveVoiceUseTheSameFlagshipIdentity() {
        let cast: [(FlagshipRole, String, String)] = [
            (.sua, "Sua", "87e2073002bf449fb8f7ea46129b72c6"),
            (.vivienne, "Vivienne", "f7fe817b4b634c2cb763d240d95b1c2c"),
            (.odette, "Odette", "e3cd384158934cc9a01029cd7d278634")
        ]
        for (role, name, voiceID) in cast {
            XCTAssertEqual(role.spaceSpeakerName, name)
            XCTAssertEqual(role.spaceVoiceID, voiceID)
        }
    }

    func testEndingNoticeReplacesChoicesIncludingCompletedSaves() throws {
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            var story = SharedStory()
            story.start(at: .now)
            for node in act.nodes where node.stage != .ending {
                XCTAssertNil(node.endingNotice)
                XCTAssertEqual(node.playerOptions.count, 3)
                XCTAssertEqual(node.playerOptions.map(\.id), node.options.map(\.id))
            }

            story.chooseSignal(at: .now)
            XCTAssertTrue(story.finishSpace(at: .now))
            let saved = try JSONDecoder().decode(SharedStory.self, from: JSONEncoder().encode(story))
            for position in [nil, "answer", "tomorrow", "unknown"] {
                let end = try XCTUnwrap(act.resume(saved, position: position))
                XCTAssertEqual(end.stage, .ending)
                XCTAssertEqual(end.endingNotice?.text(chinese: true), "本篇已结束")
                XCTAssertEqual(end.endingNotice?.text(chinese: false), "End of episode")
                XCTAssertTrue(end.playerOptions.isEmpty)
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
            let signal = try XCTUnwrap(act.nodes.first(where: \.isSignal))
            XCTAssertEqual(signal.options.count, 3)
            XCTAssertTrue(signal.options.allSatisfy { $0.reply != nil })
            XCTAssertNil(act.nodes.first { $0.stage == .echo })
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

    /// Owner 2026-12-31: one picture per question. Every bundled
    /// node's portrait reference is that node's own background (or
    /// its matching shot), never another scene's picture; the stay
    /// ending is the boudoir for Vivienne and tomorrow otherwise.
    func testEveryNodeShowsItsOwnPicture() throws {
        for role in FlagshipRole.allCases {
            let act = try StorySpaceAct.load(for: role)
            for node in act.nodes {
                for stayed in [false, true] {
                    let shot = StoryShot.fallback(role: role, nodeID: node.id, stayed: stayed)
                    let reference = StoryShot.portraitReference(
                        remoteEpisode: false,
                        sceneBackground: node.background,
                        shotReference: shot.flatMap { StoryShot.reference(role: role, shot: $0) },
                        stayEndingReference: stayed && node.stage == .ending
                            ? StoryShot.reference(role: role, shot: "boudoir") : nil)
                    let expected: String?
                    if role == .vivienne {
                        expected = "bundle:vivienne-\(shot ?? node.id).jpg"
                    } else if role == .odette {
                        expected = "https://www.velora.black/portraits/story/odette-\(shot ?? node.id).jpg"
                    } else {
                        // Sua has no shot layer: the node background itself.
                        expected = node.background
                    }
                    XCTAssertEqual(reference, expected,
                                   "\(role.rawValue) \(node.id) stayed=\(stayed)")
                }
                // Remote episodes always show the scene's own picture,
                // whatever legacy shot state exists.
                XCTAssertEqual(
                    StoryShot.portraitReference(
                        remoteEpisode: true,
                        sceneBackground: node.background,
                        shotReference: "bundle:vivienne-boudoir.jpg",
                        stayEndingReference: "bundle:vivienne-boudoir.jpg"),
                    node.background, "\(role.rawValue) \(node.id) remote")
            }
        }
    }
}
