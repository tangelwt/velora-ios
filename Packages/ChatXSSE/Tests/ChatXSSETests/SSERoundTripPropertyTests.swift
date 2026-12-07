import XCTest
@testable import ChatXSSE

/// Property 33: SSE round-trip
/// "FOR ALL valid event lists E, parse(prettyPrint(E)) == E under field equality."
///
/// Implementation notes:
/// - We avoid generating data with leading/trailing CR/LF since the printer
///   normalizes line breaks. The "valid event" predicate is: data uses only \n
///   (not \r), and is non-empty (the parser intentionally drops empty-data events
///   per WHATWG).
/// - "event" is restricted to the seven event types ChatX's Gateway will emit,
///   plus the default "message", to keep tests focused on real shapes.
final class SSERoundTripPropertyTests: XCTestCase {

    private static let iterations = 200

    func test_property_33_round_trip_random_events() {
        var rng = SeededRandomNumberGenerator(seed: 0xC0FFEE)

        for i in 0..<Self.iterations {
            let events = randomEvents(rng: &rng, count: Int.random(in: 1...8, using: &rng))
            let printed = SSEPrettyPrinter().prettyPrint(events)
            let reparsed = SSEParser().parse(printed)

            XCTAssertEqual(
                reparsed, events,
                """
                Round-trip failed at iteration \(i).
                Original events: \(events)
                Printed:
                \(printed)
                Re-parsed: \(reparsed)
                """
            )
        }
    }

    func test_property_33_round_trip_fixed_corpus() {
        // Edge cases worth pinning explicitly.
        let corpus: [[SSEEvent]] = [
            [SSEEvent(data: "hello")],
            [SSEEvent(event: "delta", data: "你好")],
            [SSEEvent(data: "line1\nline2\nline3")],
            [SSEEvent(event: "done", data: "{\"ok\":true}", id: "req-42", retry: 250)],
            [
                SSEEvent(event: "delta",        data: "你"),
                SSEEvent(event: "delta",        data: "好"),
                SSEEvent(event: "mood_update", data: "开心"),
                SSEEvent(event: "done",         data: "{}")
            ]
        ]
        for events in corpus {
            let printed = SSEPrettyPrinter().prettyPrint(events)
            let reparsed = SSEParser().parse(printed)
            XCTAssertEqual(reparsed, events,
                "Corpus round-trip failed for events=\(events)\nprinted=\n\(printed)")
        }
    }

    // MARK: Generators

    private let allowedEvents = ["message", "delta", "tool_use", "mood_update",
                                 "memory_update", "moderation_block", "done"]

    private func randomEvents(rng: inout SeededRandomNumberGenerator, count: Int) -> [SSEEvent] {
        // The WHATWG SSE spec defines `id` (and `retry`) as PERSISTENT across events:
        // once a field is set, subsequent events inherit it until it changes. The
        // parser therefore always produces events where every event has the same id
        // as the previous event UNLESS an explicit `id:` line changed it.
        //
        // To make the round-trip property meaningful, our generator simulates that
        // persistence: each event either keeps the previous (id, retry) pair or sets
        // a new pair, but never goes back to nil mid-sequence (you can't "unset" id
        // through the wire format).
        var lastId: String? = nil
        var lastRetry: Int? = nil
        var out: [SSEEvent] = []
        for _ in 0..<count {
            let event = allowedEvents.randomElement(using: &rng)!
            let data  = randomDataString(rng: &rng)

            // 30% chance to introduce a new id; otherwise inherit lastId.
            if Int.random(in: 0..<10, using: &rng) < 3 || lastId == nil {
                if Int.random(in: 0..<10, using: &rng) < 7 {
                    lastId = randomIdString(rng: &rng)
                }
                // else: no id yet, keep nil
            }
            if Int.random(in: 0..<10, using: &rng) < 2 || lastRetry == nil {
                if Int.random(in: 0..<10, using: &rng) < 5 {
                    lastRetry = Int.random(in: 0...60_000, using: &rng)
                }
            }

            out.append(SSEEvent(event: event, data: data, id: lastId, retry: lastRetry))
        }
        return out
    }

    private func randomDataString(rng: inout SeededRandomNumberGenerator) -> String {
        // Mix of printable ASCII, Chinese chars, and embedded "\n" (multi-line).
        let palette = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 !@#$%^&*()_+-=[]{};,.<>?/`~你好世界Aria聊天")
        let len = Int.random(in: 1...30, using: &rng)
        var s = ""
        for _ in 0..<len {
            // 1-in-10 chance of newline (within data is fine and required to test multi-line).
            if Int.random(in: 0..<10, using: &rng) == 0 {
                s.append("\n")
            } else {
                s.append(palette.randomElement(using: &rng)!)
            }
        }
        // Ensure data is non-empty (parser drops empty data per spec) and does not
        // start or end with "\n" (those would be ambiguous on round-trip in our
        // simple printer, which is allowed by WHATWG to merge them).
        var t = s.trimmingCharacters(in: .newlines)
        if t.isEmpty { t = "x" }
        return t
    }

    private func randomIdString(rng: inout SeededRandomNumberGenerator) -> String {
        let palette = Array("abcdefghijklmnopqrstuvwxyz0123456789-_")
        let len = Int.random(in: 1...12, using: &rng)
        return String((0..<len).map { _ in palette.randomElement(using: &rng)! })
    }
}

// MARK: Deterministic seeded RNG for reproducible PBT runs

struct SeededRandomNumberGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0xDEADBEEF : seed }
    mutating func next() -> UInt64 {
        // splitmix64
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
