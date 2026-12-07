import XCTest
@testable import ChatXAudio

final class SentenceDetectorTests: XCTestCase {

    // MARK: Examples

    func test_chinese_question_marks() {
        var d = SentenceDetector()
        let emitted = d.feed("你好，今天怎么样？我在听你。")
        XCTAssertEqual(emitted, ["你好，今天怎么样？", "我在听你。"])
        XCTAssertNil(d.flush())
    }

    func test_english_period() {
        var d = SentenceDetector()
        let emitted = d.feed("Hi. How are you?")
        XCTAssertEqual(emitted, ["Hi.", " How are you?"])
        XCTAssertNil(d.flush())
    }

    func test_residual_is_flushed_at_done() {
        var d = SentenceDetector()
        XCTAssertEqual(d.feed("Hello"), [])
        XCTAssertEqual(d.flush(), "Hello")
    }

    func test_streaming_token_by_token_chinese() {
        var d = SentenceDetector()
        var emitted: [String] = []
        for ch in "今天累不累？我陪你。" {
            emitted.append(contentsOf: d.feed(String(ch)))
        }
        XCTAssertEqual(emitted, ["今天累不累？", "我陪你。"])
        XCTAssertNil(d.flush())
    }

    func test_no_terminator_means_no_emission() {
        var d = SentenceDetector()
        XCTAssertEqual(d.feed("just words"), [])
        XCTAssertEqual(d.feed(" more words"), [])
        XCTAssertEqual(d.flush(), "just words more words")
    }

    // MARK: Property 10 — total reconstruction

    func test_property_10_total_reconstruction_random_inputs() {
        var rng = SeededAudioRNG(seed: 0xBEEF_BABE)
        for _ in 0..<200 {
            let input = randomStreamText(rng: &rng)
            var d = SentenceDetector()
            var emitted: [String] = []
            // Random chunk sizes 1..6
            var i = input.startIndex
            while i < input.endIndex {
                let chunkSize = min(Int.random(in: 1...6, using: &rng),
                                    input.distance(from: i, to: input.endIndex))
                let next = input.index(i, offsetBy: chunkSize)
                emitted.append(contentsOf: d.feed(String(input[i..<next])))
                i = next
            }
            let residual = d.flush()
            let reconstructed = emitted.joined() + (residual ?? "")
            XCTAssertEqual(reconstructed, input,
                "Property 10 reconstruction failed for: \(input)")

            // Each emitted sentence ends with a terminator.
            for s in emitted {
                XCTAssertTrue(
                    SentenceDetector.terminators.contains(s.last ?? " "),
                    "emitted sentence not terminated by punctuation: \(s)"
                )
            }
        }
    }

    private func randomStreamText(rng: inout SeededAudioRNG) -> String {
        let palette = Array("hello, world.今天是个好日子！你好吗？我说很好.really? yes! 嗯。")
        let len = Int.random(in: 0...80, using: &rng)
        return String((0..<len).map { _ in palette.randomElement(using: &rng)! })
    }
}

final class BackendTTSRoutingTests: XCTestCase {
    func test_backend_config_routes_to_fish_audio_tts() {
        let config = VeloraTTSService.Config(backendBaseURL: URL(string: "https://api.velora.example")!)

        XCTAssertEqual(config.backendProvider, "fish")
        XCTAssertEqual(config.backendModel, "s2.1-pro-free")
    }

    func test_voice_presets_use_fish_reference_ids() {
        let presets = VeloraTTSService.voicePresets

        XCTAssertFalse(presets.isEmpty)
        // Every preset voice must be a Fish Audio reference ID (32-char hex) —
        // Gemini-era voice NAMES ("Kore", "Leda", ...) cause "Reference not
        // found" and silent playback failure.
        for preset in presets {
            XCTAssertEqual(preset.voiceType.count, 32, "not a Fish reference ID: \(preset.voiceType)")
            XCTAssertTrue(preset.voiceType.allSatisfy(\.isHexDigit), "not hex: \(preset.voiceType)")
        }
    }

    func test_legacy_gemini_names_resolve_to_fish_ids() {
        // Seed companions still carry legacy names; they must map to real IDs.
        for legacy in ["Kore", "Pulcherrima", "Leda", "Callirrhoe", "Charon"] {
            let resolved = VeloraTTSService.resolveVoiceId(legacy)
            XCTAssertEqual(resolved.count, 32)
            XCTAssertTrue(resolved.allSatisfy(\.isHexDigit))
        }
        // Aria's explicit Fish ID (Laura) must pass through untouched.
        XCTAssertEqual(
            VeloraTTSService.resolveVoiceId("e3cd384158934cc9a01029cd7d278634"),
            "e3cd384158934cc9a01029cd7d278634"
        )
    }
}

struct SeededAudioRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0xDEADBEEF : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
