import XCTest
import ChatXCore
@testable import ChatXStorage

/// Property 34: Memory JSON round-trip.
/// "FOR ALL MemoryItem instances m, deserialize(serialize(m)) == m under field-by-field
/// equality (id, text, createdAt, updatedAt, source)."
final class MemoryJSONRoundTripPropertyTests: XCTestCase {

    func test_property_34_round_trip_random_items() throws {
        var rng = SeededStorageRNG(seed: 0xC0DE_F00D)
        for _ in 0..<200 {
            let item = randomMemory(rng: &rng)
            let encoded = try MemoryJSONCodec.encode(item)
            let decoded = try MemoryJSONCodec.decode(encoded)
            XCTAssertEqual(item, decoded)
        }
    }

    func test_corpus_round_trip() throws {
        let items: [MemoryItem] = [
            MemoryItem(text: "用户最爱拿铁", source: .auto),
            MemoryItem(text: "user prefers concise replies", source: .user),
            MemoryItem(text: "包含\n换行符\n的记忆", source: .auto),
            MemoryItem(text: "包含 \"引号\" 和 \\ 反斜杠", source: .user)
        ]
        for item in items {
            let encoded = try MemoryJSONCodec.encode(item)
            let decoded = try MemoryJSONCodec.decode(encoded)
            XCTAssertEqual(item, decoded)
        }
    }

    private func randomMemory(rng: inout SeededStorageRNG) -> MemoryItem {
        let texts = ["A", "Bb", "中文记忆", "包含\"引号\"", "with\nnewline"]
        let createdAt = Date(timeIntervalSinceReferenceDate: Double.random(in: 0..<1_000_000, using: &rng))
        let updatedAt = createdAt.addingTimeInterval(Double.random(in: 0..<10_000, using: &rng))
        return MemoryItem(
            id: UUID(),
            text: texts.randomElement(using: &rng)!,
            createdAt: createdAt,
            updatedAt: updatedAt,
            source: Bool.random(using: &rng) ? .auto : .user
        )
    }
}

struct SeededStorageRNG: RandomNumberGenerator {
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
