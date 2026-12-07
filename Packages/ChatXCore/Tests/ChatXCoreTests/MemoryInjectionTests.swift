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
}
