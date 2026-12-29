import Foundation
import XCTest
@testable import ChatXCore

final class SpaceEpisodeTests: XCTestCase {
    /// Six nodes, twelve options, two endings — the template shape the
    /// studio publishes, with unknown fields sprinkled at every level.
    private func sampleJSON(schema: String = "velora.space.episode/v1",
                            status: String = "published") -> Data {
        func option(_ id: String, _ next: String) -> String {
            """
            {"id":"\(id)","tag":"Closer","text":{"en":"Pick \(id)","zh":"选 \(id)"},
             "reply":{"text":{"en":"Reply \(id)"},"audioAssetId":"voice-\(id)"},
             "next":"\(next)","memory":{"subject":"The rainy store","value":"Chose \(id)"},
             "futureField":{"nested":true}}
            """
        }
        let nodes = """
        [
          {"id":"open","stage":"opening","place":{"en":"Rainy store","zh":"雨夜便利店"},
           "lines":[{"id":"l1","text":{"en":"You came.","zh":"你来了。"},"audioAssetId":"voice-open-1"},
                    {"id":"l2","text":"Stay a minute.","audioAssetId":"voice-open-2"}],
           "backgroundAssetId":"bg-open","handoff":null,
           "options":[\(option("a1", "n2")),\(option("a2", "n3")),\(option("a3", "n4"))],
           "unknownNodeField":42},
          {"id":"n2","stage":"moment","place":"By the window",
           "lines":[{"id":"l3","text":{"en":"The rain is loud."},"audioAssetId":"voice-n2"}],
           "backgroundAssetId":"bg-n2",
           "options":[\(option("b1", "n3")),\(option("b2", "n4")),\(option("b3", "end-warm"))]},
          {"id":"n3","stage":"confession","place":{"en":"Under one umbrella"},
           "lines":[{"id":"l4","text":{"en":"Closer."},"audioAssetId":"voice-n3"}],
           "options":[\(option("c1", "n4")),\(option("c2", "end-warm")),\(option("c3", "end-quiet"))]},
          {"id":"n4","stage":"moment","place":{"en":"The last train"},
           "lines":[{"id":"l5","text":{"en":"Decide."},"audioAssetId":"voice-n4"}],
           "options":[\(option("d1", "end-warm")),\(option("d2", "end-quiet")),\(option("d3", "n2"))]},
          {"id":"end-warm","stage":"ending","place":{"en":"Walking home"},
           "lines":[{"id":"l6","text":{"en":"Then walk with me."},"audioAssetId":"voice-end-warm"}],
           "backgroundAssetId":"bg-end","handoff":{"en":"We shared one umbrella.","zh":"我们共撑一把伞。"},
           "options":[]},
          {"id":"end-quiet","stage":"ending","place":{"en":"The platform"},
           "lines":[{"id":"l7","text":{"en":"Tomorrow, then."},"audioAssetId":"voice-end-quiet"}],
           "handoff":"She kept the spare umbrella for you.","options":[]}
        ]
        """
        let json = """
        {
          "schema":"\(schema)","episodeId":"sua-rain-01","role":"sua","version":3,
          "status":"\(status)","publishedAt":"2026-12-29T00:00:00Z","contentHash":"abc123",
          "title":{"en":"One Umbrella","zh":"一把伞"},
          "invitation":{"en":"Come in from the rain."},
          "hook":"The store bell rings twice.",
          "signature":{"en":"Half a beat, held."},
          "callback":{"en":"The umbrella is still by the door."},
          "choiceSubject":{"en":"Sharing the umbrella","zh":"共撑一把伞"},
          "layout":{"theme":"rain","options":true,"composer":true,"call":false,
                    "autoVoice":true,"sfx":false,"resume":true,
                    "endingSuggestions":[{"en":"Walk me home."},"Same store tomorrow."],
                    "futureLayout":true},
          "mix":{"musicAssetId":"music-rain","volume":0.3,"duck":0.25},
          "nodes":\(nodes),
          "assets":[
            {"id":"bg-open","kind":"image","fileName":"open.jpg","contentType":"image/jpeg",
             "bytes":12345,"sha256":"AA11","url":"/v1/space-episodes/sua-rain-01/assets/bg-open"},
            {"id":"music-rain","kind":"music","fileName":"rain.m4a","contentType":"audio/mp4",
             "bytes":"999","sha256":"bb22","url":"media/rain.m4a"},
            {"id":"voice-open-1","kind":"voice","fileName":"open-1.m4a","url":"media/open-1.m4a"}
          ],
          "voice":{"language":"en","model":"fish-s2","clips":[{"assetId":"voice-open-1"}]},
          "brandNewTopLevelField":[1,2,3]
        }
        """
        return Data(json.utf8)
    }

    func testDecodesV1SampleWithUnknownFields() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(sampleJSON()))
        XCTAssertEqual(episode.episodeId, "sua-rain-01")
        XCTAssertEqual(episode.flagshipRole, .sua)
        XCTAssertEqual(episode.version, 3)
        XCTAssertEqual(episode.nodes.count, 6)
        XCTAssertEqual(episode.nodes.reduce(0) { $0 + $1.options.count }, 12)
        XCTAssertEqual(episode.endingNodes.map(\.id), ["end-warm", "end-quiet"])
        XCTAssertEqual(episode.startNode?.id, "open")
        XCTAssertEqual(episode.title.text(chinese: true), "一把伞")
        // Missing zh falls back to English instead of failing.
        XCTAssertEqual(episode.invitation.text(chinese: true), "Come in from the rain.")
        XCTAssertEqual(episode.hook.en, "The store bell rings twice.")
        XCTAssertFalse(episode.layout.call)
        XCTAssertFalse(episode.layout.sfx)
        XCTAssertTrue(episode.layout.composer)
        XCTAssertEqual(episode.layout.endingSuggestions?.count, 2)
        XCTAssertEqual(episode.mix?.musicAssetId, "music-rain")
        XCTAssertEqual(episode.mix?.volume, 0.3)
        XCTAssertEqual(episode.mix?.duck, 0.25)
        XCTAssertEqual(episode.voice?.language, "en")
        XCTAssertEqual(episode.voice?.clipAssetIds, ["voice-open-1"])
        XCTAssertEqual(episode.asset("music-rain")?.bytes, 999)
        let first = try XCTUnwrap(episode.node("open")?.options.first)
        XCTAssertEqual(first.tag, "Closer")
        XCTAssertEqual(first.memory?.value, "Chose a1")
        XCTAssertEqual(first.reply?.audioAssetId, "voice-a1")
    }

    func testUnsupportedSchemaAndDraftAreIgnored() {
        XCTAssertNil(SpaceEpisode.decodePlayable(sampleJSON(schema: "velora.space.episode/v2")))
        XCTAssertNil(SpaceEpisode.decodePlayable(sampleJSON(status: "draft")))
        XCTAssertNil(SpaceEpisode.decodePlayable(Data("{}".utf8)))
        XCTAssertNil(SpaceEpisode.decodePlayable(Data("not json".utf8)))
    }

    func testBrokenGraphFailsSafely() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: sampleJSON()) as? [String: Any])
        var nodes = try XCTUnwrap(object["nodes"] as? [[String: Any]])
        var options = try XCTUnwrap(nodes[0]["options"] as? [[String: Any]])
        options[0]["next"] = "missing-node"
        nodes[0]["options"] = options
        object["nodes"] = nodes
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(SpaceEpisode.decodePlayable(data))
    }

    func testMapsOntoExistingPlayerAct() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(sampleJSON()))
        let act = episode.makeAct { assetId in assetId.map { "/cache/\($0).bin" } }
        XCTAssertEqual(act.storyID, "remote.sua-rain-01")
        XCTAssertEqual(act.version, 3)
        XCTAssertEqual(act.start, "open")
        XCTAssertEqual(act.nodes.count, 6)
        XCTAssertEqual(act.nodes.filter { $0.stage == .ending }.count, 2)
        XCTAssertEqual(act.node("open")?.background, "/cache/bg-open.bin")
        XCTAssertEqual(act.node("open")?.lines.count, 2)
        XCTAssertEqual(act.node("open")?.options.first?.reply?.en, "Reply a1")
        XCTAssertEqual(act.node("end-warm")?.handoff?.en, "We shared one umbrella.")
        XCTAssertEqual(act.node("end-quiet")?.handoff?.en, "She kept the spare umbrella for you.")
        XCTAssertEqual(act.mix?.bgm, "/cache/music-rain.bin")
        XCTAssertEqual(Double(act.mix?.gain(speaking: false) ?? 0), 0.3, accuracy: 0.001)
        XCTAssertEqual(Double(act.mix?.gain(speaking: true) ?? 0), 0.075, accuracy: 0.001)
        XCTAssertTrue(act.nodes.allSatisfy { !$0.isSignal })
    }

    func testListEnvelopeDropsUnplayablePackages() throws {
        let good = String(decoding: sampleJSON(), as: UTF8.self)
        let envelope = """
        {"episodes":[\(good),{"schema":"other/v9","episodeId":"x"}],"nextCursor":"page-2"}
        """
        let list = try JSONDecoder().decode(SpaceEpisodeList.self, from: Data(envelope.utf8))
        XCTAssertEqual(list.episodes.map(\.episodeId), ["sua-rain-01"])
        XCTAssertEqual(list.nextCursor, "page-2")

        let bare = try JSONDecoder().decode(SpaceEpisodeList.self, from: Data("[\(good)]".utf8))
        XCTAssertEqual(bare.episodes.count, 1)
        XCTAssertNil(bare.nextCursor)
    }

    func testProgressKeyIsolation() {
        let base = SpaceEpisodeProgress.storageKey(
            account: "user-1", role: .sua, episodeId: "sua-rain-01", version: 3)
        XCTAssertNotEqual(base, SpaceEpisodeProgress.storageKey(
            account: "user-2", role: .sua, episodeId: "sua-rain-01", version: 3))
        XCTAssertNotEqual(base, SpaceEpisodeProgress.storageKey(
            account: "user-1", role: .vivienne, episodeId: "sua-rain-01", version: 3))
        XCTAssertNotEqual(base, SpaceEpisodeProgress.storageKey(
            account: "user-1", role: .sua, episodeId: "sua-rain-02", version: 3))
        XCTAssertNotEqual(base, SpaceEpisodeProgress.storageKey(
            account: "user-1", role: .sua, episodeId: "sua-rain-01", version: 4))
        // Dots inside components cannot forge another account's key.
        XCTAssertNotEqual(
            SpaceEpisodeProgress.storageKey(account: "a.b", role: .sua, episodeId: "e", version: 1),
            SpaceEpisodeProgress.storageKey(account: "a", role: .sua, episodeId: "b.e", version: 1))
        XCTAssertTrue(base.hasPrefix("velora.account.user-1."))
    }

    func testProgressRecordsChoicesMemoryAndCompletion() throws {
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(sampleJSON()))
        var progress = SpaceEpisodeProgress(episode: episode, now: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(progress.nodeId, "open")
        let option = try XCTUnwrap(episode.node("open")?.options.first)
        progress.recordChoice(nodeId: "open", option: option, chinese: false,
                              now: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(progress.nodeId, "n2")
        XCTAssertEqual(progress.choices.map(\.optionId), ["a1"])
        XCTAssertEqual(progress.memoryMarkers, ["Chose a1"])
        progress.complete(endingNodeId: "end-warm", handoff: "We shared one umbrella.",
                          choiceSubject: "Sharing the umbrella",
                          now: Date(timeIntervalSince1970: 30))
        XCTAssertTrue(progress.isCompleted)
        XCTAssertEqual(progress.handoffText, "We shared one umbrella.")
        XCTAssertEqual(progress.choiceSubjectText, "Sharing the umbrella")

        let restored = try JSONDecoder().decode(
            SpaceEpisodeProgress.self, from: JSONEncoder().encode(progress))
        XCTAssertEqual(restored, progress)

        progress.restart(startNodeId: "open", now: Date(timeIntervalSince1970: 40))
        XCTAssertFalse(progress.isCompleted)
        XCTAssertEqual(progress.nodeId, "open")
        XCTAssertTrue(progress.choices.isEmpty)
        // Replaying never un-remembers.
        XCTAssertEqual(progress.memoryMarkers, ["Chose a1"])
        XCTAssertEqual(progress.handoffText, "We shared one umbrella.")
    }

    func testAssetURLResolution() throws {
        let production = try XCTUnwrap(URL(string: "https://www.velora.black"))
        let candidate = try XCTUnwrap(URL(string: "https://www.velora.black/candidate"))
        XCTAssertEqual(
            SpaceEpisode.resolvedAssetURL("/v1/space-episodes/e/assets/a", baseURL: production)?.absoluteString,
            "https://www.velora.black/v1/space-episodes/e/assets/a")
        XCTAssertEqual(
            SpaceEpisode.resolvedAssetURL("/v1/space-episodes/e/assets/a", baseURL: candidate)?.absoluteString,
            "https://www.velora.black/candidate/v1/space-episodes/e/assets/a")
        XCTAssertEqual(
            SpaceEpisode.resolvedAssetURL("media/rain.m4a", baseURL: candidate)?.absoluteString,
            "https://www.velora.black/candidate/media/rain.m4a")
        XCTAssertEqual(
            SpaceEpisode.resolvedAssetURL("https://cdn.example.com/x.jpg", baseURL: production)?.absoluteString,
            "https://cdn.example.com/x.jpg")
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
        XCTAssertTrue(SpaceEpisode.sha256Matches(expected: nil, actualHex: "aa11"))
        XCTAssertTrue(SpaceEpisode.sha256Matches(expected: "", actualHex: "aa11"))
    }

    func testLayoutDefaultsWhenAbsent() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: sampleJSON()) as? [String: Any])
        object["layout"] = nil
        object["mix"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)
        let episode = try XCTUnwrap(SpaceEpisode.decodePlayable(data))
        XCTAssertTrue(episode.layout.options)
        XCTAssertTrue(episode.layout.composer)
        XCTAssertTrue(episode.layout.call)
        XCTAssertTrue(episode.layout.autoVoice)
        XCTAssertTrue(episode.layout.sfx)
        XCTAssertTrue(episode.layout.resume)
        XCTAssertNil(episode.layout.endingSuggestions)
        XCTAssertNil(episode.mix)
    }
}
