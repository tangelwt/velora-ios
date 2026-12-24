import XCTest
@testable import ChatXCore

final class MemoryInjectionTests: XCTestCase {

    func test_property_12_top_n_by_updated_at_descending() {
        let now = Date(timeIntervalSince1970: 10_000)
        let items: [MemoryItem] = (0..<60).map { i in
            MemoryItem(
                text: "item \(i)",
                createdAt: now.addingTimeInterval(-Double(i) * 60),
                updatedAt: now.addingTimeInterval(-Double(i) * 60),
                source: .auto
            )
        }

        let result = MemoryInjection.mostRecent(items, limit: 50)

        XCTAssertEqual(result.count, 50)
        XCTAssertEqual(result.first?.text, "item 0", "most-recent first")

        // Strictly descending updatedAt
        for i in 1..<result.count {
            XCTAssertGreaterThanOrEqual(result[i-1].updatedAt, result[i].updatedAt)
        }
    }

    func test_returns_min_of_count_and_limit() {
        let items: [MemoryItem] = (0..<10).map { i in
            MemoryItem(text: "x\(i)", updatedAt: Date(timeIntervalSince1970: Double(i)))
        }
        XCTAssertEqual(MemoryInjection.mostRecent(items, limit: 50).count, 10)
        XCTAssertEqual(MemoryInjection.mostRecent(items, limit: 5).count, 5)
        XCTAssertEqual(MemoryInjection.mostRecent(items, limit: 0).count, 0)
    }

    func test_empty_input_yields_empty_output() {
        XCTAssertTrue(MemoryInjection.mostRecent([], limit: 50).isEmpty)
    }

    func test_layered_injection_keeps_an_old_fact_and_the_open_event() {
        let old = Date(timeIntervalSince1970: 1_000)
        var items = [
            MemoryItem(text: "用户生日是3月2日", createdAt: old, updatedAt: old),
            MemoryItem(text: "[Shared event] open → 上次停在还没说完的那句", createdAt: old, updatedAt: old),
            MemoryItem(text: "[Preference] 喜欢被叫名字", createdAt: old, updatedAt: old, source: .user)
        ]
        for index in 0..<30 {
            let stamp = Date(timeIntervalSince1970: 10_000 + Double(index))
            items.append(MemoryItem(text: "用户今天提到了第\(index)件小事", createdAt: stamp, updatedAt: stamp))
        }
        let selected = MemoryInjection.layered(items).map(\.text)
        XCTAssertTrue(selected.contains("用户生日是3月2日"))
        XCTAssertTrue(selected.contains("[Preference] 喜欢被叫名字"))
        XCTAssertTrue(selected.contains("[Shared event] open → 上次停在还没说完的那句"))
        XCTAssertEqual(selected.filter { MemoryLayer.parse($0)?.kind == .fact }.count, 8)
    }

    func test_shared_event_is_not_classified_as_a_fact_and_deleted_text_stays_gone() {
        let classified = MemoryLayer.classify(layer: "fact", subject: nil, text: "我们上次还没把那句话说完")
        XCTAssertEqual(classified?.kind, .sharedEvent)
        let existing = [MemoryItem(text: "用户喜欢猫")]
        XCTAssertEqual(MemoryLayer.planWrite(existing: existing, extracted: MemoryLayer.Extracted(kind: .fact, subject: "", text: "用户喜欢猫"), forgotten: []).action, .skip)
        XCTAssertEqual(MemoryLayer.planWrite(existing: [], extracted: MemoryLayer.Extracted(kind: .fact, subject: "", text: "用户喜欢猫"), forgotten: ["用户喜欢猫"]).action, .skip)
    }
}
