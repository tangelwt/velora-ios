import Foundation
import XCTest
@testable import ChatXCore

/// Fixtures mirror the gateway contract (`velora.space.episode/v1`,
/// gateway PR #4) exactly as `convert-space-episodes.mjs` produces it:
/// `{code: 0, data: ...}` envelopes, summary list items without
/// nodes/assets, tag objects, `layout.options: "list"`, mix levels as
/// 0-100 integers, `entryNodeId`, pending clips with null
/// `audioAssetId`, and version-pinned asset URLs.
final class SpaceEpisodeTests: XCTestCase {

    // MARK: - Fixtures (backend shape)

    /// Branching six scenes, two endings, signal question. Node order
    /// deliberately puts "left" first so entryNodeId has to win.
    /// `autoVoice: false` is the leftover preview value; ready clips
    /// must still speak.
    private func packageJSON(schema: String = "velora.space.episode/v1",
                             status: String = "published",
                             autoVoice: Bool = false,
                             readyAudio: Bool = true) -> String {
        func audio(_ id: String) -> String { readyAudio ? "\"\(id)\"" : "null" }
        func option(_ id: String, tag: String, text: String, next: String,
                    memory: String, replyAudio: String? = nil,
                    image: String? = nil) -> String {
            let imageField = image.map { ",\"imageAssetId\":\"\($0)\"" } ?? ""
            return """
            {"id":"\(id)","tag":\(tag),"text":{"en":"\(text)","zh":"选 \(id)"},
             "reply":{"text":{"en":"Reply \(id)","zh":"回复 \(id)"},
                      "audioAssetId":\(replyAudio.map { audio($0) } ?? "null")}\(imageField),
             "next":"\(next)","memory":"\(memory)"}
            """
        }
        let nodes = """
        [
          {"id":"left","stage":"moment","place":{"en":"At the wheel","zh":"转盘前"},
           "lines":[{"id":"left-line-1","text":{"en":"It is turning into a hat."},"audioAssetId":null}],
           "backgroundAssetId":"image-sua-rain-2","handoff":null,
           "options":[
             \(option("left-opt-1", tag: "{\"en\":\"Cue\",\"zh\":\"口令\"}", text: "Drop your shoulders.", next: "signal", memory: "choice", replyAudio: "voice-left-opt-1")),
             \(option("left-opt-2", tag: "{\"en\":\"Praise\"}", text: "Excellent core stability.", next: "signal", memory: "choice")),
             \(option("left-opt-3", tag: "{\"en\":\"Pause\"}", text: "Foot off the pedal.", next: "signal", memory: "choice"))]},
          {"id":"arrival","stage":"opening","place":{"en":"Rainy store","zh":"雨夜便利店"},
           "lines":[{"id":"arrival-line-1","text":{"en":"You came.","zh":"你来了。"},
                     "audioAssetId":\(audio("voice-arrival-line"))}],
           "backgroundAssetId":"image-sua-rain-1","handoff":null,
           "options":[
             \(option("arrival-opt-1", tag: "{\"en\":\"Challenge\",\"zh\":\"挑战\"}", text: "Copy the teacher.", next: "left", memory: "", replyAudio: "voice-arrival-opt-1", image: "image-option-a1")),
             \(option("arrival-opt-2", tag: "{\"zh\":\"稳妥\"}", text: "Start with the handle.", next: "right", memory: "")),
             \(option("arrival-opt-3", tag: "{\"en\":\"\"}", text: "Try the wheel.", next: "left", memory: ""))]},
          {"id":"right","stage":"moment","place":{"en":"Worktable","zh":"木桌前"},
           "lines":[{"id":"right-line-1","text":{"en":"Room for both hands."},"audioAssetId":null}],
           "backgroundAssetId":"image-sua-rain-3","handoff":null,
           "options":[
             \(option("right-opt-1", tag: "{\"en\":\"Practical\"}", text: "Keep it wide.", next: "signal", memory: "choice")),
             \(option("right-opt-2", tag: "{\"en\":\"Team up\"}", text: "One side each.", next: "signal", memory: "choice")),
             \(option("right-opt-3", tag: "{\"en\":\"Invent\"}", text: "Make a small dish.", next: "signal", memory: "choice"))]},
          {"id":"signal","stage":"signal","place":{"en":"Drying rack","zh":"晾架前"},
           "lines":[{"id":"signal-line-1","text":{"en":"Which would you keep?"},
                     "audioAssetId":\(audio("voice-signal-line"))}],
           "backgroundAssetId":"image-sua-rain-4","handoff":null,
           "options":[
             \(option("signal-opt-1", tag: "{\"en\":\"The cup\"}", text: "The cup. It leans my way.", next: "finale-a", memory: "tomorrow", replyAudio: "voice-signal-opt-1")),
             \(option("signal-opt-2", tag: "{\"en\":\"Stay\"}", text: "Stay a little longer.", next: "finale-b", memory: "stay")),
             \(option("signal-opt-3", tag: "{\"en\":\"Miss\"}", text: "Miss me a little.", next: "finale-a", memory: "miss"))]},
          {"id":"finale-a","stage":"ending","place":{"en":"Walking home"},
           "lines":[{"id":"finale-a-line-1","text":{"en":"Then walk with me."},
                     "audioAssetId":\(audio("voice-finale-a-line"))}],
           "backgroundAssetId":"image-sua-rain-5",
           "handoff":{"en":"We shared one umbrella.","zh":"我们共撑一把伞。"},"options":[]},
          {"id":"finale-b","stage":"ending","place":{"en":"The platform"},
           "lines":[{"id":"finale-b-line-1","text":{"en":"Tomorrow, then."},"audioAssetId":null}],
           "backgroundAssetId":"image-sua-rain-6",
           "handoff":{"en":"She kept the spare umbrella for you."},"options":[]}
        ]
        """
        func asset(_ id: String, _ kind: String, _ file: String, _ type: String) -> String {
            """
            {"id":"\(id)","kind":"\(kind)","fileName":"\(file)","contentType":"\(type)",
             "bytes":12345,"sha256":"aa11",
             "url":"/v1/space-episodes/sua-rain-01/assets/\(id)?version=1"}
            """
        }
        // Every line and reply has a clip, as the gateway emits:
        // ready clips carry an assetId, pending ones are null.
        let clipSpecs: [(id: String, node: String, kind: String,
                         option: String?, asset: String?)] = [
            ("clip-arrival-line", "arrival", "line", nil, "voice-arrival-line"),
            ("clip-arrival-opt-1", "arrival", "reply", "arrival-opt-1", "voice-arrival-opt-1"),
            ("clip-arrival-opt-2", "arrival", "reply", "arrival-opt-2", nil),
            ("clip-arrival-opt-3", "arrival", "reply", "arrival-opt-3", nil),
            ("clip-left-line", "left", "line", nil, nil),
            ("clip-left-opt-1", "left", "reply", "left-opt-1", "voice-left-opt-1"),
            ("clip-left-opt-2", "left", "reply", "left-opt-2", nil),
            ("clip-left-opt-3", "left", "reply", "left-opt-3", nil),
            ("clip-right-line", "right", "line", nil, nil),
            ("clip-right-opt-1", "right", "reply", "right-opt-1", nil),
            ("clip-right-opt-2", "right", "reply", "right-opt-2", nil),
            ("clip-right-opt-3", "right", "reply", "right-opt-3", nil),
            ("clip-signal-line", "signal", "line", nil, "voice-signal-line"),
            ("clip-signal-opt-1", "signal", "reply", "signal-opt-1", "voice-signal-opt-1"),
            ("clip-signal-opt-2", "signal", "reply", "signal-opt-2", nil),
            ("clip-signal-opt-3", "signal", "reply", "signal-opt-3", nil),
            ("clip-finale-a-line", "finale-a", "line", nil, "voice-finale-a-line"),
            ("clip-finale-b-line", "finale-b", "line", nil, nil)
        ]
        let clips = "[" + clipSpecs.map { spec -> String in
            let ready = readyAudio && spec.asset != nil
            let optionField = spec.option.map { ",\"optionId\":\"\($0)\"" } ?? ""
            let assetField = ready ? "\"\(spec.asset ?? "")\"" : "null"
            let status = ready ? "ready" : "pending"
            return "{\"id\":\"\(spec.id)\",\"nodeId\":\"\(spec.node)\""
                + ",\"kind\":\"\(spec.kind)\"\(optionField)"
                + ",\"text\":\"\(spec.id)\",\"assetId\":\(assetField)"
                + ",\"status\":\"\(status)\"}"
        }.joined(separator: ",") + "]"
        return """
        {
          "schema":"\(schema)","episodeId":"sua-rain-01","role":"sua","name":"Sua",
          "templateId":"branch-6","version":1,"status":"\(status)",
          "publishedAt":"2026-12-29T00:00:00.000Z","contentHash":"abc123",
          "title":{"en":"One Umbrella","zh":"一把伞"},
          "invitation":{"en":"Come in from the rain.","zh":"进来躲雨。"},
          "hook":{"en":"The store bell rings twice."},
          "signature":{"en":"Half a beat, held."},
          "callback":{"en":"The umbrella is still by the door."},
          "choiceSubject":{"en":"Sharing the umbrella","zh":"共撑一把伞"},
          "entryNodeId":"arrival",
          "layout":{"theme":"iris","options":"list","composer":true,"call":true,
                    "autoVoice":\(autoVoice),"sfx":true,"resume":true,
                    "endingSuggestions":true},
          "mix":{"musicAssetId":"music-rain","volume":38,"duck":22,
                 "sfx":{"enter":"sfx-enter","choice":"sfx-choice",
                        "tap":"sfx-tap","knock":"sfx-knock"}},
          "nodes":\(nodes),
          "assets":[
            \(asset("image-sua-rain-1", "image", "sua-rain-1.jpg", "image/jpeg")),
            \(asset("image-sua-rain-2", "image", "sua-rain-2.jpg", "image/jpeg")),
            \(asset("image-sua-rain-3", "image", "sua-rain-3.jpg", "image/jpeg")),
            \(asset("image-option-a1", "image", "option-a1.jpg", "image/jpeg")),
            \(asset("music-rain", "music", "rain.m4a", "audio/mp4")),
            \(asset("sfx-enter", "sfx", "space-enter.m4a", "audio/mp4")),
            \(asset("sfx-choice", "sfx", "space-choice.m4a", "audio/mp4")),
            \(asset("sfx-tap", "sfx", "space-tap.m4a", "audio/mp4")),
            \(asset("sfx-knock", "sfx", "space-knock.m4a", "audio/mp4")),
            \(asset("voice-arrival-line", "voice", "arrival.mp3", "audio/mpeg"))
          ],
          "voice":{"language":"en","model":"s2.1-pro-free","voiceId":"flagship-sua",
                   "clips":\(clips)},
          "brandNewTopLevelField":[1,2,3]
        }
        """
    }

    private func detailData(schema: String = "velora.space.episode/v1",
                            status: String = "published",
                            autoVoice: Bool = false,
                            readyAudio: Bool = true) -> Data {
        Data("{\"code\":0,\"data\":\(packageJSON(schema: schema, status: status, autoVoice: autoVoice, readyAudio: readyAudio))}".utf8)
    }

    /// Summary exactly as `episodeSummary` emits it: no nodes, no assets.
    private func summaryJSON() -> String {
        """
        {"schema":"velora.space.episode/v1","episodeId":"sua-rain-01","role":"sua",
         "name":"Sua","templateId":"branch-6","version":1,"status":"published",
         "publishedAt":"2026-12-29T00:00:00.000Z","contentHash":"abc123",
         "title":{"en":"One Umbrella","zh":"一把伞"},
         "invitation":{"en":"Come in from the rain."},
         "hook":{"en":"The store bell rings twice."},
         "signature":{"en":"Half a beat, held."},
         "callback":{"en":"The umbrella is still by the door."},
         "choiceSubject":{"en":"Sharing the umbrella"},
         "entryNodeId":"arrival",
         "layout":{"theme":"iris","options":"list","composer":true,"call":true,
                   "autoVoice":false,"sfx":true,"resume":true,"endingSuggestions":true},
         "mix":{"musicAssetId":"music-rain","volume":38,"duck":22},
         "nodeCount":6,"assetCount":8,
         "voice":{"language":"en","model":"s2.1-pro-free","clipCount":18,"pendingCount":5}}
        """
    }

    private func mutatedPackage(_ change: (inout [String: Any]) -> Void) throws -> Data {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(packageJSON().utf8)) as? [String: Any])
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    // MARK: - Envelope and summaries

    func testPlaybackNeverSubstitutesPromptForOptionOrBorrowedClip() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        XCTAssertEqual(episode.playbackAssets(nodeID: "arrival", optionID: nil).map(\.id), ["voice-arrival-line"])
        // The fixture declares a ready clip but omits its asset. Do not substitute the prompt.
        XCTAssertTrue(episode.playbackAssets(nodeID: "arrival", optionID: "arrival-opt-1").isEmpty)
        let payload = String(decoding: detailData(), as: UTF8.self)
            .replacingOccurrences(of: "Reply arrival-opt-1", with: "You came.")
            .replacingOccurrences(of: "回复 arrival-opt-1", with: "你来了。")
            .replacingOccurrences(of: #""assets":["#, with:
                #""assets":[{"id":"voice-arrival-opt-1","kind":"voice","fileName":"reply.mp3","contentType":"audio/mpeg"},"#)
        let withReply = try XCTUnwrap(SpaceEpisode.decodePlayable(Data(payload.utf8)))
        XCTAssertEqual(withReply.playbackAssets(nodeID: "arrival", optionID: nil).map(\.id), ["voice-arrival-line"])
        XCTAssertEqual(withReply.playbackAssets(nodeID: "arrival", optionID: "arrival-opt-1").map(\.id), ["voice-arrival-opt-1"])
        XCTAssertTrue(episode.playbackAssets(nodeID: "arrival", optionID: "arrival-opt-2").isEmpty)
        XCTAssertTrue(episode.playbackAssets(nodeID: "arrival", optionID: "left-opt-1").isEmpty)
        XCTAssertTrue(episode.playbackAssets(nodeID: "left", optionID: nil).isEmpty)
    }

    func testOnlyCurrentVisiblePictureCanStartSpeech() {
        var frame = StoryFrameGate()
        let old = frame.ticket
        frame = StoryFrameGate()
        frame.didDisplay(old)
        XCTAssertNil(frame.presentation(active: true, covered: false))
        frame.didDisplay(frame.ticket)
        XCTAssertNil(frame.presentation(active: false, covered: false))
        XCTAssertNil(frame.presentation(active: true, covered: true))
        XCTAssertEqual(frame.presentation(active: true, covered: false), frame.ticket)
        XCTAssertEqual(StoryFrameGate.replyPause, .milliseconds(1200))
        XCTAssertEqual(StoryFrameGate.fadeSeconds, 0.35)
    }

    func testDecodesGatewayDetailEnvelopeRealShape() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        XCTAssertEqual(episode.episodeId, "sua-rain-01")
        XCTAssertEqual(episode.flagshipRole, .sua)
        XCTAssertEqual(episode.version, 1)
        XCTAssertEqual(episode.nodes.count, 6)
        XCTAssertEqual(episode.nodes.reduce(0) { $0 + $1.options.count }, 12)
        XCTAssertEqual(episode.endingNodes.map(\.id), ["finale-a", "finale-b"])
        XCTAssertEqual(episode.title.text(chinese: true), "一把伞")
        XCTAssertEqual(episode.voice?.language, "en")
        XCTAssertEqual(episode.voice?.clips.count, 18)
        XCTAssertEqual(episode.voice?.readyCount, 6)
        XCTAssertEqual(episode.voice?.pendingCount, 12)
        XCTAssertEqual(episode.asset("music-rain")?.url,
                       "/v1/space-episodes/sua-rain-01/assets/music-rain?version=1")
        // Pending line: subtitle copy present, audio explicitly null.
        let left = try XCTUnwrap(episode.node("left"))
        XCTAssertNil(left.lines.first?.audioAssetId)
        XCTAssertEqual(left.lines.first?.text.en, "It is turning into a hat.")
    }

    func testDetailEnvelopeFailuresAreIgnored() {
        let nonZero = Data("{\"code\":404,\"message\":\"Not found\"}".utf8)
        XCTAssertNil(SpaceEpisode.decodePlayable(nonZero))
        XCTAssertNil(SpaceEpisode.decodePlayable(detailData(schema: "velora.space.episode/v2")))
        XCTAssertNil(SpaceEpisode.decodePlayable(detailData(status: "unpublished")))
        XCTAssertNil(SpaceEpisode.decodePlayable(Data("{}".utf8)))
        XCTAssertNil(SpaceEpisode.decodePlayable(Data("not json".utf8)))
        // A summary is not a package: no nodes, never playable.
        XCTAssertNil(SpaceEpisode.decodePlayable(
            Data("{\"code\":0,\"data\":\(summaryJSON())}".utf8)))
        // Bare package (pre-envelope cache) still decodes.
        XCTAssertNotNil(SpaceEpisode.decodePlayable(Data(packageJSON().utf8)))
    }

    func testListEnvelopeDecodesSummariesNotPackages() throws {
        let envelope = """
        {"code":0,"data":{"items":[\(summaryJSON()),
          {"schema":"other/v9","episodeId":"x","role":"sua","version":1,
           "title":{"en":"Nope"}}],"nextCursor":"page-2"}}
        """
        let list = try JSONDecoder().decode(SpaceEpisodeList.self, from: Data(envelope.utf8))
        XCTAssertEqual(list.summaries.map(\.episodeId), ["sua-rain-01"])
        XCTAssertEqual(list.nextCursor, "page-2")
        let summary = try XCTUnwrap(list.summaries.first)
        XCTAssertEqual(summary.flagshipRole, .sua)
        XCTAssertEqual(summary.nodeCount, 6)
        XCTAssertEqual(summary.assetCount, 8)
        XCTAssertEqual(summary.entryNodeId, "arrival")
        XCTAssertEqual(summary.voice?.pendingCount, 5)
        XCTAssertEqual(summary.layout.optionsStyle, "list")
        XCTAssertTrue(summary.layout.showsOptions)
        XCTAssertEqual(summary.mix?.volume ?? -1, 0.38, accuracy: 0.001)

        let lastPage = """
        {"code":0,"data":{"items":[\(summaryJSON())],"nextCursor":null}}
        """
        let decoded = try JSONDecoder().decode(SpaceEpisodeList.self, from: Data(lastPage.utf8))
        XCTAssertEqual(decoded.summaries.count, 1)
        XCTAssertNil(decoded.nextCursor)
    }

    func testListNonZeroCodeThrows() {
        let data = Data("{\"code\":500,\"message\":\"boom\"}".utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(SpaceEpisodeList.self, from: data))
    }

    // MARK: - Contract fields

    func testTagObjectEnglishFirstChineseFallback() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        let arrival = try XCTUnwrap(episode.node("arrival"))
        XCTAssertEqual(arrival.options[0].tagText, "Challenge")
        XCTAssertEqual(arrival.options[0].tag?.zh, "挑战")
        // No English tag: Chinese is the fallback, not a dropped label.
        XCTAssertEqual(arrival.options[1].tagText, "稳妥")
        // Empty tag keeps the player's built-in tone tag.
        XCTAssertNil(arrival.options[2].tagText)
    }

    func testLayoutOptionsStyleSeparateFromVisibility() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        XCTAssertEqual(episode.layout.optionsStyle, "list")
        XCTAssertTrue(episode.layout.showsOptions)

        let swipe = try mutatedPackage { object in
            var layout = object["layout"] as? [String: Any] ?? [:]
            layout["options"] = "swipe"
            object["layout"] = layout
        }
        let swipeEpisode = try XCTUnwrap(SpaceEpisode.decodePlayable(swipe))
        XCTAssertEqual(swipeEpisode.layout.optionsStyle, "swipe")
        XCTAssertTrue(swipeEpisode.layout.showsOptions)

        // Legacy boolean false is the only shape that hides options.
        let hidden = try mutatedPackage { object in
            var layout = object["layout"] as? [String: Any] ?? [:]
            layout["options"] = false
            object["layout"] = layout
        }
        XCTAssertFalse(try XCTUnwrap(SpaceEpisode.decodePlayable(hidden)).layout.showsOptions)
    }

    func testMixLevelsNormalizeFromPercentAndKeepSFX() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        XCTAssertEqual(episode.mix?.volume ?? -1, 0.38, accuracy: 0.001)
        XCTAssertEqual(episode.mix?.duck ?? -1, 0.22, accuracy: 0.001)
        XCTAssertEqual(episode.mix?.sfx?.byMoment, [
            "enter": "sfx-enter", "choice": "sfx-choice",
            "tap": "sfx-tap", "knock": "sfx-knock"
        ])

        // Legacy fractional levels pass through unchanged.
        let legacy = try mutatedPackage { object in
            object["mix"] = ["musicAssetId": "music-rain", "volume": 0.3, "duck": 0.25]
        }
        let legacyEpisode = try XCTUnwrap(SpaceEpisode.decodePlayable(legacy))
        XCTAssertEqual(legacyEpisode.mix?.volume ?? -1, 0.3, accuracy: 0.001)
        XCTAssertEqual(legacyEpisode.mix?.duck ?? -1, 0.25, accuracy: 0.001)
        XCTAssertNil(legacyEpisode.mix?.sfx)
    }

    func testAutoVoiceFalseWithReadyAudioStillSpeaks() throws {
        // The 18 preview episodes carry autoVoice: false; ready
        // pre-recorded audio must not be muted by it.
        let ready = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        XCTAssertFalse(ready.layout.autoVoice)
        XCTAssertTrue(ready.hasReadyVoice)
        XCTAssertTrue(ready.effectiveAutoVoice)

        // No ready audio at all: autoVoice false stays subtitle-only.
        let pending = try XCTUnwrap(SpaceEpisode.decodePlayable(
            detailData(autoVoice: false, readyAudio: false)))
        XCTAssertFalse(pending.hasReadyVoice)
        XCTAssertFalse(pending.effectiveAutoVoice)

        let authored = try XCTUnwrap(SpaceEpisode.decodePlayable(
            detailData(autoVoice: true, readyAudio: false)))
        XCTAssertTrue(authored.effectiveAutoVoice)
    }

    func testEntryNodeIdWinsOverNodeOrder() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        XCTAssertEqual(episode.nodes.first?.id, "left")
        XCTAssertEqual(episode.entryNodeId, "arrival")
        XCTAssertEqual(episode.startNode?.id, "arrival")
        let act = episode.makeAct { $0 }
        XCTAssertEqual(act.start, "arrival")
    }

    func testOptionImageAssetIdIsRetained() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        let option = try XCTUnwrap(episode.node("arrival")?.options.first)
        XCTAssertEqual(option.imageAssetId, "image-option-a1")
        XCTAssertNotNil(episode.asset(option.imageAssetId))
        XCTAssertNil(episode.node("arrival")?.options[1].imageAssetId)
    }

    // MARK: - Player mapping

    func testMapsSignalStayMissTomorrowOntoPlayer() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        let act = episode.makeAct { assetId in assetId.map { "/cache/\($0).bin" } }
        XCTAssertEqual(act.storyID, "remote.sua-rain-01")
        XCTAssertEqual(act.nodes.filter { $0.stage == .ending }.count, 2)
        XCTAssertEqual(act.node("arrival")?.background, "/cache/image-sua-rain-1.bin")
        XCTAssertEqual(act.node("finale-a")?.handoff?.en, "We shared one umbrella.")
        XCTAssertEqual(act.mix?.bgm, "/cache/music-rain.bin")
        XCTAssertEqual(Double(act.mix?.gain(speaking: false) ?? 0), 0.38, accuracy: 0.001)
        XCTAssertEqual(Double(act.mix?.gain(speaking: true) ?? 0), 0.38 * 0.22, accuracy: 0.001)

        let signal = try XCTUnwrap(act.node("signal"))
        XCTAssertTrue(signal.isSignal)
        XCTAssertEqual(signal.stage, .signal)
        XCTAssertEqual(signal.options.map(\.action), [.tomorrow, .stay, .miss])
        XCTAssertEqual(signal.options.map(\.next), ["finale-a", "finale-b", "finale-a"])
        XCTAssertEqual(act.nodes.filter(\.isSignal).map(\.id), ["signal"])
        // Choice-marked and unmarked options stay plain lines.
        XCTAssertEqual(act.node("left")?.options.map(\.action), [.say, .say, .say])
        XCTAssertEqual(act.node("arrival")?.options.map(\.action), [.say, .say, .say])
    }

    func testBrokenGraphFailsSafely() throws {
        let data = try mutatedPackage { object in
            var nodes = object["nodes"] as? [[String: Any]] ?? []
            var options = nodes[1]["options"] as? [[String: Any]] ?? []
            options[0]["next"] = "missing-node"
            nodes[1]["options"] = options
            object["nodes"] = nodes
        }
        XCTAssertNil(SpaceEpisode.decodePlayable(data))
    }

    // MARK: - Progress and memory

    func testRemoteGuestMemoriesFollowSignInAndRepairWithoutCrossingAccounts() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        var progress = SpaceEpisodeProgress(episode: episode)
        let node = try XCTUnwrap(episode.startNode)
        let option = try XCTUnwrap(node.options.first)
        progress.recordChoice(nodeId: node.id, option: option, chinese: false)
        let guest = "guest-local"
        func key(_ account: String) -> String {
            SpaceEpisodeProgress.storageKey(account: account, role: .sua,
                                            episodeId: episode.episodeId, version: episode.version)
        }
        func mapping(_ account: String) -> [String: String] {
            SpaceEpisodeProgress.guestMemorySeeds(guest: guest, target: account, defaults: defaults)
        }
        let bytes = try JSONEncoder().encode(progress)
        defaults.set(bytes, forKey: key(guest))
        let first = mapping("Alice")
        let second = mapping("Bob")
        XCTAssertEqual(first.count, 3)
        for purpose in ["choiceSubject", "date", "choice.\(node.id).\(option.id)"] {
            let base = "velora:space-episode:sua:\(episode.episodeId):v\(episode.version):\(purpose):"
            XCTAssertEqual(first[base + guest], base + "alice")
            XCTAssertEqual(second[base + guest], base + "bob")
        }
        defaults.set(bytes, forKey: key("Alice"))
        defaults.removeObject(forKey: key(guest))
        XCTAssertEqual(mapping("Alice"), first)
        XCTAssertTrue(mapping("Bob").isEmpty)
        XCTAssertTrue(mapping(guest).isEmpty)
    }

    func testProgressKeyIsolation() {
        let base = SpaceEpisodeProgress.storageKey(
            account: "user-1", role: .sua, episodeId: "sua-rain-01", version: 1)
        XCTAssertNotEqual(base, SpaceEpisodeProgress.storageKey(
            account: "user-2", role: .sua, episodeId: "sua-rain-01", version: 1))
        XCTAssertNotEqual(base, SpaceEpisodeProgress.storageKey(
            account: "user-1", role: .vivienne, episodeId: "sua-rain-01", version: 1))
        XCTAssertNotEqual(base, SpaceEpisodeProgress.storageKey(
            account: "user-1", role: .sua, episodeId: "sua-rain-02", version: 1))
        XCTAssertNotEqual(base, SpaceEpisodeProgress.storageKey(
            account: "user-1", role: .sua, episodeId: "sua-rain-01", version: 2))
        XCTAssertNotEqual(
            SpaceEpisodeProgress.storageKey(account: "a.b", role: .sua, episodeId: "e", version: 1),
            SpaceEpisodeProgress.storageKey(account: "a", role: .sua, episodeId: "b.e", version: 1))
        XCTAssertTrue(base.hasPrefix("velora.account.user-1."))
    }

    func testKeyCallbackUsesTheSingleSavedSummaryAndMatchesTheCompletedSignal() throws {
        let answer = "Inside the front door. She made it in."
        let json = packageJSON().replacingOccurrences(of: "sua-rain-01", with: "vivienne-the-useless-key")
            .replacingOccurrences(of: "\"sua\"", with: "\"vivienne\"")
            .replacingOccurrences(of: "Stay a little longer.", with: answer)
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(Data(json.utf8)))
        var progress = SpaceEpisodeProgress(episode: episode)
        for (node, index) in [("arrival", 0), ("left", 0), ("signal", 1)] {
            let item = try XCTUnwrap(episode.node(node))
            progress.recordChoice(nodeId: node, option: item.options[index], chinese: false)
        }
        let old = try XCTUnwrap(CompanionMemory(kind: .choice, subject: "Key", value: answer))
        XCTAssertNil(progress.keyPlace(in: old))
        progress.complete(endingNodeId: "finale-b", handoff: nil, choiceSubject: "Key")
        let plan = SpaceEpisodeMemoryPlan.plan(episode: episode, progress: progress, chinese: false, day: "2026-12-29")
        let choices = plan.entries.filter { $0.kind == .choice }
        XCTAssertEqual(choices.count, 1)
        let entry = try XCTUnwrap(choices.first)
        let memory = try XCTUnwrap(CompanionMemory(kind: entry.kind, subject: entry.subject, value: entry.value))
        XCTAssertFalse(memory.value.contains("Copy the teacher."))
        XCTAssertTrue(memory.value.contains("Drop your shoulders."))
        XCTAssertEqual(progress.keyPlace(in: memory), .door)
        var line = SpaceRelationship()
        _ = line.finishOpening(at: .now)
        _ = line.didOpen(.key)
        _ = line.complete(.key, memoryID: UUID())
        XCTAssertEqual(line.echo("那把旧钥匙呢？", memory: memory, at: .now)?.1,
                       SpaceRelationship.Place.door.line(zh: true))
        let other = try XCTUnwrap(CompanionMemory(kind: .choice, subject: "Key", value: "跟照片放一起。这个故事我想私藏。"))
        XCTAssertNil(progress.keyPlace(in: other))
    }

    func testMarkersSaveSelectedTextNotLiteral() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        var progress = SpaceEpisodeProgress(episode: episode, now: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(progress.nodeId, "arrival")

        // memory: "" remembers nothing.
        let unmarked = try XCTUnwrap(episode.node("arrival")?.options.first)
        progress.recordChoice(nodeId: "arrival", option: unmarked, chinese: false,
                              choiceSubject: "Sharing the umbrella",
                              now: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(progress.nodeId, "left")
        XCTAssertNil(progress.choices.last?.memory)
        XCTAssertTrue(progress.memoryMarkers.isEmpty)

        // memory: "choice" saves subject + selected text.
        let choice = try XCTUnwrap(episode.node("left")?.options.first)
        progress.recordChoice(nodeId: "left", option: choice, chinese: false,
                              choiceSubject: "Sharing the umbrella",
                              now: Date(timeIntervalSince1970: 30))
        XCTAssertEqual(progress.choices.last?.marker, "choice")
        XCTAssertEqual(progress.choices.last?.memory, "Drop your shoulders.")
        XCTAssertEqual(progress.choices.last?.memorySubject, "Sharing the umbrella")
        XCTAssertFalse(progress.choseStay)

        // memory: "stay" saves the selected text, never the literal,
        // and is remembered as a stay for re-entry.
        let stay = try XCTUnwrap(episode.node("signal")?.options[1])
        progress.recordChoice(nodeId: "signal", option: stay, chinese: false,
                              choiceSubject: "Sharing the umbrella",
                              now: Date(timeIntervalSince1970: 40))
        XCTAssertEqual(progress.choices.last?.marker, "stay")
        XCTAssertEqual(progress.choices.last?.memory, "Stay a little longer.")
        XCTAssertTrue(progress.choseStay)
        XCTAssertEqual(progress.memoryMarkers,
                       ["Drop your shoulders.", "Stay a little longer."])
        XCTAssertFalse(progress.memoryMarkers.contains("stay"))
        XCTAssertFalse(progress.memoryMarkers.contains("choice"))

        progress.complete(endingNodeId: "finale-b", handoff: "She kept the spare umbrella for you.",
                          choiceSubject: "Sharing the umbrella",
                          now: Date(timeIntervalSince1970: 50))
        XCTAssertTrue(progress.isCompleted)
        let restored = try JSONDecoder().decode(
            SpaceEpisodeProgress.self, from: JSONEncoder().encode(progress))
        XCTAssertEqual(restored, progress)
        XCTAssertTrue(restored.choseStay)

        progress.restart(startNodeId: "arrival", now: Date(timeIntervalSince1970: 60))
        XCTAssertFalse(progress.isCompleted)
        XCTAssertEqual(progress.nodeId, "arrival")
        XCTAssertTrue(progress.choices.isEmpty)
        // Replaying never un-remembers.
        XCTAssertEqual(progress.memoryMarkers,
                       ["Drop your shoulders.", "Stay a little longer."])
    }

    // MARK: - Assets

    func testAssetURLResolutionPreservesVersionQuery() throws {
        let production = try XCTUnwrap(URL(string: "https://www.velora.black"))
        let candidate = try XCTUnwrap(URL(string: "https://www.velora.black/candidate"))
        XCTAssertEqual(
            SpaceEpisode.resolvedAssetURL(
                "/v1/space-episodes/sua-rain-01/assets/image-sua-rain-1?version=1",
                baseURL: production)?.absoluteString,
            "https://www.velora.black/v1/space-episodes/sua-rain-01/assets/image-sua-rain-1?version=1")
        XCTAssertEqual(
            SpaceEpisode.resolvedAssetURL(
                "/v1/space-episodes/sua-rain-01/assets/image-sua-rain-1?version=1",
                baseURL: candidate)?.absoluteString,
            "https://www.velora.black/candidate/v1/space-episodes/sua-rain-01/assets/image-sua-rain-1?version=1")
        XCTAssertEqual(
            SpaceEpisode.resolvedAssetURL("media/rain.m4a", baseURL: candidate)?.absoluteString,
            "https://www.velora.black/candidate/media/rain.m4a")
        // A package may not point the app at an arbitrary host, an
        // http downgrade, embedded credentials or a protocol-relative
        // disguise; only the gateway's own HTTPS origin is trusted.
        XCTAssertNil(SpaceEpisode.resolvedAssetURL(
            "https://cdn.example.com/x.jpg?version=2", baseURL: production))
        XCTAssertNil(SpaceEpisode.resolvedAssetURL(
            "http://www.velora.black/x.jpg", baseURL: production))
        XCTAssertNil(SpaceEpisode.resolvedAssetURL(
            "https://user:pass@www.velora.black/x.jpg", baseURL: production))
        XCTAssertNil(SpaceEpisode.resolvedAssetURL(
            "//cdn.example.com/x.jpg", baseURL: production))
        XCTAssertEqual(
            SpaceEpisode.resolvedAssetURL(
                "https://www.velora.black/media/rain.m4a?version=2",
                baseURL: production)?.absoluteString,
            "https://www.velora.black/media/rain.m4a?version=2")
        XCTAssertTrue(SpaceEpisode.redirectAllowed(
            to: try XCTUnwrap(URL(string: "https://www.velora.black/v1/x")),
            baseURL: production))
        XCTAssertFalse(SpaceEpisode.redirectAllowed(
            to: try XCTUnwrap(URL(string: "https://cdn.example.com/x")),
            baseURL: production))
        XCTAssertNil(SpaceEpisode.resolvedAssetURL(nil, baseURL: production))
        XCTAssertNil(SpaceEpisode.resolvedAssetURL("  ", baseURL: production))

        XCTAssertEqual(
            SpaceEpisode.assetEndpointURL(baseURL: candidate, episodeId: "sua rain/01",
                                          assetId: "bg open", version: 3)?.absoluteString,
            "https://www.velora.black/candidate/v1/space-episodes/sua%20rain%2F01/assets/bg%20open?version=3")
    }

    func testSHA256Matching() {
        XCTAssertTrue(SpaceEpisode.sha256Matches(expected: "AA11", actualHex: "aa11"))
        XCTAssertFalse(SpaceEpisode.sha256Matches(expected: "aa11", actualHex: "bb22"))
        // No declared hash means the bytes are refused, never
        // accepted unverified.
        XCTAssertFalse(SpaceEpisode.sha256Matches(expected: nil, actualHex: "aa11"))
        XCTAssertFalse(SpaceEpisode.sha256Matches(expected: "", actualHex: "aa11"))
        XCTAssertFalse(SpaceEpisode.sha256Matches(expected: "  ", actualHex: "aa11"))
    }

    func testTrustedAssetURLComparesPort() throws {
        let production = try XCTUnwrap(URL(string: "https://www.velora.black"))
        let candidate = try XCTUnwrap(URL(string: "https://www.velora.black:8443/candidate"))
        // Same host, different port: a different origin, refused.
        XCTAssertFalse(SpaceEpisode.isTrustedAssetURL(
            try XCTUnwrap(URL(string: "https://www.velora.black:8443/x.jpg")),
            baseURL: production))
        XCTAssertNil(SpaceEpisode.resolvedAssetURL(
            "https://www.velora.black:8443/x.jpg", baseURL: production))
        // Explicit default port is the same origin.
        XCTAssertTrue(SpaceEpisode.isTrustedAssetURL(
            try XCTUnwrap(URL(string: "https://www.velora.black:443/x.jpg")),
            baseURL: production))
        // A gateway base on a non-default port trusts only that port.
        XCTAssertTrue(SpaceEpisode.isTrustedAssetURL(
            try XCTUnwrap(URL(string: "https://www.velora.black:8443/x.jpg")),
            baseURL: candidate))
        XCTAssertFalse(SpaceEpisode.isTrustedAssetURL(
            try XCTUnwrap(URL(string: "https://www.velora.black/x.jpg")),
            baseURL: candidate))
        XCTAssertFalse(SpaceEpisode.redirectAllowed(
            to: try XCTUnwrap(URL(string: "https://www.velora.black:8443/x")),
            baseURL: production))
    }

    func testRemoteEndingsReplaceSuggestionsWithNoticeAndKeepComposer() throws {
        for value in [true, false, ["Keep talking"]] as [Any] {
            let data = try mutatedPackage { object in
                object["layout"] = ["endingSuggestions": value, "composer": true]
            }
            let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(data))
            XCTAssertTrue(episode.layout.composer)
            let act = episode.makeAct(assetReference: { $0 })
            XCTAssertTrue(act.nodes.contains { $0.stage == .ending })
            for node in act.nodes {
                if node.stage == .ending {
                    XCTAssertEqual(node.endingNotice?.text(chinese: true), "本篇已结束")
                    XCTAssertEqual(node.endingNotice?.text(chinese: false), "End of episode")
                    XCTAssertTrue(node.playerOptions.isEmpty)
                } else {
                    XCTAssertNil(node.endingNotice)
                    XCTAssertEqual(node.playerOptions.count, 3)
                }
            }
        }
    }

    func testLayoutDefaultsWhenAbsent() throws {
        let data = try mutatedPackage { object in
            object["layout"] = nil
            object["mix"] = nil
        }
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(data))
        XCTAssertEqual(episode.layout.optionsStyle, "swipe")
        XCTAssertTrue(episode.layout.showsOptions)
        XCTAssertTrue(episode.layout.composer)
        XCTAssertTrue(episode.layout.call)
        XCTAssertTrue(episode.layout.autoVoice)
        XCTAssertTrue(episode.layout.sfx)
        XCTAssertTrue(episode.layout.resume)
        XCTAssertNil(episode.layout.endingSuggestions)
        XCTAssertNil(episode.mix)
    }
    // MARK: - Memory summary (allowed values only)

    func testCompletionSummaryMixedAllowedAndDoNotSave() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        var progress = SpaceEpisodeProgress(episode: episode)
        // arrival options are memory: "" — do not save.
        let unmarked = try XCTUnwrap(episode.node("arrival")?.options.first)
        progress.recordChoice(nodeId: "arrival", option: unmarked, chinese: false)
        let marked = try XCTUnwrap(episode.node("left")?.options.first)
        progress.recordChoice(nodeId: "left", option: marked, chinese: false)
        let stay = try XCTUnwrap(episode.node("signal")?.options[1])
        progress.recordChoice(nodeId: "signal", option: stay, chinese: false)
        progress.complete(endingNodeId: "finale-b", handoff: nil, choiceSubject: "Umbrella")
        XCTAssertEqual(progress.allowedMemoryValues,
                       ["Drop your shoulders.", "Stay a little longer."])
        XCTAssertEqual(progress.completionSummary,
                       "Drop your shoulders.; Stay a little longer.")
        XCTAssertFalse(progress.completionSummary?.contains("Copy the teacher.") ?? true)
    }

    func testCompletionSummaryAllDoNotSaveWritesNothing() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        var progress = SpaceEpisodeProgress(episode: episode)
        for nodeId in ["arrival"] {
            let option = try XCTUnwrap(episode.node(nodeId)?.options.first)
            progress.recordChoice(nodeId: nodeId, option: option, chinese: false)
        }
        progress.complete(endingNodeId: "finale-a", handoff: nil, choiceSubject: "Umbrella")
        XCTAssertTrue(progress.allowedMemoryValues.isEmpty)
        XCTAssertNil(progress.completionSummary)
    }

    func testRemoteVisitOnlyReplaysAfterCompletion() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        let act = episode.makeAct { $0 }
        var progress = SpaceEpisodeProgress(episode: episode)
        func visit() -> StorySpaceVisit {
            StorySpaceVisit(start: act.start, checkpoint: progress.nodeId, completed: progress.isCompleted)
        }
        for id in ["arrival", "right", "signal"] {
            let current = visit()
            XCTAssertEqual(current.nodeID, id)
            let question = try XCTUnwrap(episode.node(id))
            let option = try XCTUnwrap(question.options.dropFirst(1).first)
            current.record { progress.recordChoice(nodeId: id, option: option, chinese: false) }
        }
        let pending = visit()
        XCTAssertEqual(pending.nodeID, "finale-b")
        pending.record { progress.complete(endingNodeId: "finale-b", handoff: "Done", choiceSubject: nil) }
        let saved = progress
        let replay = visit()
        XCTAssertEqual(replay.nodeID, "arrival")
        XCTAssertEqual(act.node(replay.nodeID)?.playerOptions.count, 3)
        XCTAssertEqual(episode.entryAssetIDs(nodeId: replay.nodeID).first, "image-sua-rain-1")
        replay.record { progress.restart(startNodeId: replay.nodeID) }
        XCTAssertEqual(progress, saved)
    }

    func testMarkerQuestionRecordedOnceAcrossReplayAndReanswer() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        var progress = SpaceEpisodeProgress(episode: episode)
        let stay = try XCTUnwrap(episode.node("signal")?.options[1])
        progress.recordChoice(nodeId: "signal", option: stay, chinese: false)
        // Same question committed twice (double tap / resume) replaces.
        progress.recordChoice(nodeId: "signal", option: stay, chinese: false)
        XCTAssertEqual(progress.choices.filter { $0.nodeId == "signal" }.count, 1)
        progress.complete(endingNodeId: "finale-b", handoff: nil, choiceSubject: "Umbrella")
        XCTAssertEqual(progress.completionSummary, "Stay a little longer.")
        // Replay and choose the same marker again: still one value.
        progress.restart(startNodeId: "arrival")
        progress.recordChoice(nodeId: "signal", option: stay, chinese: false)
        progress.complete(endingNodeId: "finale-b", handoff: nil, choiceSubject: "Umbrella")
        XCTAssertEqual(progress.allowedMemoryValues, ["Stay a little longer."])
        XCTAssertEqual(progress.memoryMarkers, ["Stay a little longer."])
    }

    // MARK: - Remote scene image wins over legacy shots

    func testRemoteSceneImageBeatsLegacyShotEverywhere() {
        // First scene, scene change, free-input reply and restored
        // progress all resolve through this one rule.
        for _ in 0..<4 {
            XCTAssertEqual(
                StoryShot.portraitReference(remoteEpisode: true,
                                            sceneBackground: "/cache/remote-arrival.jpg",
                                            shotReference: "bundle:vivienne-arrival.jpg",
                                            stayEndingReference: "bundle:vivienne-boudoir.jpg"),
                "/cache/remote-arrival.jpg")
        }
        XCTAssertNil(StoryShot.portraitReference(remoteEpisode: true,
                                                 sceneBackground: nil,
                                                 shotReference: "bundle:vivienne-arrival.jpg",
                                                 stayEndingReference: nil))
        XCTAssertEqual(
            StoryShot.portraitReference(remoteEpisode: false,
                                        sceneBackground: "bundle:scene.jpg",
                                        shotReference: "bundle:vivienne-close.jpg",
                                        stayEndingReference: nil),
            "bundle:vivienne-close.jpg")
        XCTAssertTrue(StoryShot.allowedShots(remoteEpisode: true, role: .vivienne,
                                             stage: .moment, stayed: false).isEmpty)
        XCTAssertFalse(StoryShot.allowedShots(remoteEpisode: false, role: .vivienne,
                                              stage: .moment, stayed: false).isEmpty)
    }

    // MARK: - Pagination

    func testEleventhEpisodeReachableThroughCursor() async throws {
        func summary(_ index: Int) throws -> SpaceEpisodeSummary {
            let json = """
            {"schema":"velora.space.episode/v1","episodeId":"ep-\(index)","role":"sua",
             "version":1,"status":"published","title":{"en":"Episode \(index)"},
             "invitation":{"en":"Come"},"entryNodeId":"arrival"}
            """
            return try JSONDecoder().decode(SpaceEpisodeSummary.self, from: Data(json.utf8))
        }
        let first = try (1...10).map(summary)
        let eleventh = try summary(11)
        final class CursorBox: @unchecked Sendable { var cursors: [String?] = [] }
        let box = CursorBox()
        let all = try await SpaceEpisodeList.collectAll { cursor in
            box.cursors.append(cursor)
            if cursor == nil {
                return SpaceEpisodeList(summaries: first, nextCursor: "page-2")
            }
            // Duplicate of page one must not repeat; 11th must arrive.
            return SpaceEpisodeList(summaries: [first[0], eleventh], nextCursor: nil)
        }
        XCTAssertEqual(box.cursors, [nil, "page-2"])
        XCTAssertEqual(all.count, 11)
        XCTAssertEqual(all.last?.episodeId, "ep-11")
    }

    func testPaginationStopsOnRepeatedCursor() async throws {
        final class CallBox: @unchecked Sendable { var calls = 0 }
        let box = CallBox()
        let all = try await SpaceEpisodeList.collectAll { _ in
            box.calls += 1
            return SpaceEpisodeList(summaries: [], nextCursor: "same")
        }
        XCTAssertTrue(all.isEmpty)
        XCTAssertEqual(box.calls, 2)
    }

    // MARK: - Entry assets and subtitle dwell

    func testEntryAssetsPrioritisedAndPrefetchCoversRest() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        let entry = episode.entryAssetIDs(nodeId: "arrival")
        XCTAssertEqual(Array(entry.prefix(4)), [
            "image-sua-rain-1", "voice-arrival-line", "image-sua-rain-2", "image-sua-rain-3"
        ])
        XCTAssertFalse(entry.contains("image-option-a1"))
        XCTAssertEqual(episode.entryAssetIDs(nodeId: "right").first, "image-sua-rain-3")
        XCTAssertEqual(episode.entryAssetIDs(nodeId: "unknown").first, "image-sua-rain-1")
        XCTAssertTrue(entry.contains("music-rain"))
        // Later package assets are not entry-blocking.
        XCTAssertFalse(entry.contains("sfx-knock"))
        let rest = episode.prefetchAssetIDs(after: entry)
        XCTAssertTrue(rest.contains("sfx-knock"))
        XCTAssertTrue(Set(entry).isDisjoint(with: rest))
        XCTAssertEqual(Set(entry + rest), Set(episode.assets.map(\.id)))
    }

    func testSubtitleDwellScalesAndCaps() {
        XCTAssertEqual(SubtitleDwell.seconds(for: "  "), 0)
        XCTAssertGreaterThanOrEqual(SubtitleDwell.seconds(for: "Stay."), 1.4)
        let short = SubtitleDwell.seconds(for: "Stay a little longer.")
        let long = SubtitleDwell.seconds(for: String(repeating: "word ", count: 80))
        XCTAssertGreaterThan(long, short)
        XCTAssertLessThanOrEqual(long, 6)
        XCTAssertGreaterThan(SubtitleDwell.seconds(for: "留下来陪我一会儿好吗"),
                             SubtitleDwell.seconds(for: "Stay here"))
    }

    /// One fully-voiced episode and one subtitle-only episode, logic
    /// layer: ready audio speaks, pending audio is silent-but-known
    /// and gets a readable dwell instead.
    func testVoicedAndSubtitleOnlyEpisodes() throws {
        let voiced = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        XCTAssertTrue(voiced.hasReadyVoice)
        XCTAssertTrue(voiced.effectiveAutoVoice)
        let silentData = try mutatedPackage { object in
            var voice = object["voice"] as? [String: Any] ?? [:]
            voice["clips"] = []
            object["voice"] = voice
            var nodes = object["nodes"] as? [[String: Any]] ?? []
            for index in nodes.indices {
                var lines = nodes[index]["lines"] as? [[String: Any]] ?? []
                for line in lines.indices { lines[line]["audioAssetId"] = nil }
                nodes[index]["lines"] = lines
                var options = nodes[index]["options"] as? [[String: Any]] ?? []
                for option in options.indices {
                    var reply = options[option]["reply"] as? [String: Any] ?? [:]
                    reply["audioAssetId"] = nil
                    options[option]["reply"] = reply
                }
                nodes[index]["options"] = options
            }
            object["nodes"] = nodes
        }
        let silent = try XCTUnwrap(SpaceEpisode.decodePlayable(silentData))
        XCTAssertFalse(silent.hasReadyVoice)
        XCTAssertGreaterThan(SubtitleDwell.seconds(for: "Then walk with me."), 1.4)
    }

    // MARK: - Memory plan (one layer, all-do-not-save, replay cleanup)

    func testMemoryPlanAllDoNotSaveWritesNothingIncludingDate() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        var progress = SpaceEpisodeProgress(episode: episode)
        let unmarked = try XCTUnwrap(episode.node("arrival")?.options.first)
        progress.recordChoice(nodeId: "arrival", option: unmarked, chinese: false)
        progress.complete(endingNodeId: "finale-a", handoff: nil,
                          choiceSubject: "Umbrella",
                          now: Date(timeIntervalSince1970: 1_767_225_600))
        let plan = SpaceEpisodeMemoryPlan.plan(
            episode: episode, progress: progress, chinese: false, day: "2026-01-01")
        XCTAssertTrue(plan.entries.isEmpty,
                      "all-do-not-save writes no summary and no date")
        XCTAssertEqual(Set(plan.clearedPurposes), ["choiceSubject", "date"],
                       "a previous run's summary/date are cleared")
        XCTAssertTrue(plan.legacyPurposes.contains("choice.arrival.arrival-opt-1"))
    }

    func testMemoryPlanSingleSummaryLayerNoPerQuestionEntries() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        var progress = SpaceEpisodeProgress(episode: episode)
        let marked = try XCTUnwrap(episode.node("left")?.options.first)
        progress.recordChoice(nodeId: "left", option: marked, chinese: false)
        let stay = try XCTUnwrap(episode.node("signal")?.options[1])
        progress.recordChoice(nodeId: "signal", option: stay, chinese: false)
        // Before completion nothing is written or cleared.
        let early = SpaceEpisodeMemoryPlan.plan(
            episode: episode, progress: progress, chinese: false, day: nil)
        XCTAssertTrue(early.entries.isEmpty)
        XCTAssertTrue(early.legacyPurposes.isEmpty)
        XCTAssertTrue(early.clearedPurposes.isEmpty)

        progress.complete(endingNodeId: "finale-b", handoff: nil,
                          choiceSubject: "Sharing the umbrella",
                          now: Date(timeIntervalSince1970: 1_767_225_600))
        let plan = SpaceEpisodeMemoryPlan.plan(
            episode: episode, progress: progress, chinese: false, day: "2026-01-01")
        // Exactly the bundled layer: one summary + the date.
        XCTAssertEqual(plan.entries.map(\.purpose), ["choiceSubject", "date"])
        XCTAssertEqual(plan.entries.first?.value,
                       "Drop your shoulders.; Stay a little longer.")
        XCTAssertEqual(plan.entries.last?.kind, .date)
        XCTAssertTrue(plan.clearedPurposes.isEmpty)
    }

    func testMemoryPlanReplayChangedAnswerClearsOldChoiceRecords() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        var progress = SpaceEpisodeProgress(episode: episode)
        let first = try XCTUnwrap(episode.node("left")?.options[0])
        progress.recordChoice(nodeId: "left", option: first, chinese: false)
        progress.complete(endingNodeId: "finale-b", handoff: nil,
                          choiceSubject: "Sharing the umbrella")
        // Replay and pick a different option at the same question.
        progress.restart(startNodeId: "arrival")
        let second = try XCTUnwrap(episode.node("left")?.options[1])
        progress.recordChoice(nodeId: "left", option: second, chinese: false)
        progress.complete(endingNodeId: "finale-b", handoff: nil,
                          choiceSubject: "Sharing the umbrella")
        let plan = SpaceEpisodeMemoryPlan.plan(
            episode: episode, progress: progress, chinese: false, day: "2026-01-02")
        XCTAssertEqual(plan.entries.first?.value, "Excellent core stability.")
        XCTAssertFalse(plan.entries.first?.value.contains("Drop your shoulders") ?? true)
        // Every legacy per-question id of this episode is cleared,
        // including the previously chosen option's.
        for node in episode.nodes {
            for option in node.options {
                XCTAssertTrue(plan.legacyPurposes.contains(
                    "choice.\(node.id).\(option.id)"))
            }
        }
    }

    // MARK: - Prefetch, late pictures, presentation route

    func testBackgroundPrefetchStartsWithCurrentSceneAndCoversEachAssetOnce() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        let entry = episode.entryAssetIDs(nodeId: "arrival")
        let background = episode.backgroundPrefetchAssetIDs(entryIDs: entry)
        XCTAssertEqual(Array(background.prefix(entry.count)), entry)
        XCTAssertEqual(Set(background), Set(episode.assets.map(\.id)))
        XCTAssertEqual(background.count, Set(background).count)
    }

    func testLatePictureArrivingAfterOldDeadlineStillRefreshes() async {
        final class Polls: @unchecked Sendable { var count = 0 }
        let polls = Polls()
        // Arrives on poll 61 — past the old 40 x 500ms (~20s) bound.
        let arrived = await LateAssetWait.waitUntilPresent(
            exists: { polls.count += 1; return polls.count > 60 },
            sleep: {})
        XCTAssertTrue(arrived)
        XCTAssertGreaterThan(polls.count, 60)
    }

    func testLatePictureWaitStopsOnCancellation() async {
        let task = Task {
            await LateAssetWait.waitUntilPresent(
                exists: { false },
                sleep: { try? await Task.sleep(for: .milliseconds(10)) })
        }
        task.cancel()
        let arrived = await task.value
        XCTAssertFalse(arrived)
    }

    func testPrefetchGateBlocksStartAfterHostGone() {
        var gate = PrefetchGate()
        XCTAssertTrue(gate.mayStart(taskIsCancelled: false))
        XCTAssertFalse(gate.mayStart(taskIsCancelled: true))
        gate.cancel()
        XCTAssertFalse(gate.mayStart(taskIsCancelled: false),
                       "prepare finishing after close must not prefetch")
    }

    func testPresentationRouteAndLateCloseGuard() throws {
        XCTAssertEqual(SpacePresentationRoute(summary: nil), .bundled)
        let summary = try JSONDecoder().decode(
            SpaceEpisodeSummary.self, from: Data(summaryJSON().utf8))
        XCTAssertEqual(SpacePresentationRoute(summary: summary),
                       .remote(episodeId: "sua-rain-01", version: 1))
        let current = UUID()
        XCTAssertTrue(SpacePresentationRoute.shouldClose(
            currentID: current, closingID: current))
        XCTAssertFalse(SpacePresentationRoute.shouldClose(
            currentID: current, closingID: UUID()),
            "a late close must not pop a newly opened space")
        XCTAssertFalse(SpacePresentationRoute.shouldClose(
            currentID: nil, closingID: current))
    }
}

extension SpaceEpisodeTests {
    func testAccountMergeDoesNotRestartCompletedRemoteStory() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(detailData()))
        let start = Date(timeIntervalSince1970: 1000)
        var progress = SpaceEpisodeProgress(episode: episode, now: start)
        let role = try XCTUnwrap(FlagshipRole(rawValue: progress.role))
        let suffix = String(SpaceEpisodeProgress.storageKey(account: "x", role: role,
            episodeId: progress.episodeId, version: progress.version).dropFirst("velora.account.x.".count))
        let fresh = try JSONEncoder().encode(progress)
        progress.complete(endingNodeId: "done", handoff: "ok", choiceSubject: nil, now: start)
        let done = try JSONEncoder().encode(progress)
        progress.restart(startNodeId: nil, now: start.addingTimeInterval(3600))
        let replay = try JSONEncoder().encode(progress)
        XCTAssertEqual(StorySave.merge(suffix: suffix, existing: done, incoming: replay), done)
        XCTAssertEqual(StorySave.merge(suffix: suffix, existing: replay, incoming: done), done)
        XCTAssertEqual(StorySave.merge(suffix: suffix, existing: fresh, incoming: replay), replay)
        XCTAssertEqual(StorySave.merge(suffix: suffix, existing: done, incoming: Data()), done)
        XCTAssertEqual(StorySave.merge(suffix: suffix + "2", existing: fresh, incoming: done), fresh)
    }

    func testGuestCollisionKeepsOwnerBranchAndUnionsMilestones() throws {
        let start = Date(timeIntervalSince1970: 1000)
        let d7 = start.addingTimeInterval(168 * 3600)
        var story = SharedStory()
        story.start(at: start)
        story.chooseSignal(at: start)
        XCTAssertTrue(story.finishSpace(at: start))
        var owner = StorySave(story: story, spaceVersion: 2)
        var guest = StorySave(story: SharedStory(), spaceVersion: 2)
        var first = SpaceRelationship()
        XCTAssertNotNil(first.finishOpening(at: start))
        XCTAssertEqual(first.chat(at: d7, prompted: false), .daySeven)
        owner.relationship = first
        var second = SpaceRelationship()
        _ = second.finishOpening(at: start)
        _ = second.didOpen(.key)
        let id = UUID()
        _ = second.complete(.key, memoryID: id)
        second.decline(.monday)
        guest.relationship = second
        for (a,b) in [(owner,guest),(guest,owner)] {
            let data = try XCTUnwrap(StorySave.merge(suffix: "vivienne.217.v1.space2",
                 existing: JSONEncoder().encode(a), incoming: JSONEncoder().encode(b)))
            let merged = try JSONDecoder().decode(StorySave.self, from: data)
            XCTAssertEqual(merged.story, owner.story)
            var rel = try XCTUnwrap(merged.relationship)
            XCTAssertTrue(rel.keyFinished)
            XCTAssertNil(rel.chat(at: d7, prompted: false))
            XCTAssertNil(rel.didOpen(.key))
            XCTAssertFalse(rel.available(.monday, openingComplete: true, chat: true))
            let new = UUID()
            rel.rekey([id: new])
            XCTAssertEqual(rel.keyMemoryID, new)
        }
    }

    func testUtcDayBoundary() {
        XCTAssertEqual(ChatDay.utc(Date(timeIntervalSince1970: 86399)), 19700101)
        XCTAssertEqual(ChatDay.utc(Date(timeIntervalSince1970: 86400)), 19700102)
    }
}
