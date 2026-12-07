import XCTest
import ChatXCore
@testable import ChatXStorage

final class StoredMemoryItemRoundTripTests: XCTestCase {

    func test_value_to_stored_to_value_preserves_fields() {
        let original = MemoryItem(
            text: "用户喜欢 Velora",
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 100),
            source: .user
        )
        let stored = StoredMemoryItem.fromValue(original)
        let recovered = stored.toValue()
        XCTAssertEqual(original, recovered)
        XCTAssertEqual(stored.namespace, StoredMemoryItem.defaultNamespace)
    }

    func test_unknown_source_string_falls_back_to_auto() {
        let stored = StoredMemoryItem(
            id: UUID(),
            text: "x",
            createdAt: .now,
            updatedAt: .now,
            source: "garbage"
        )
        XCTAssertEqual(stored.toValue().source, .auto)
    }

    func test_namespace_can_scope_memory_to_a_companion() {
        let stored = StoredMemoryItem(
            text: "User prefers late-night voice notes",
            namespace: "velora.companion.seraphine"
        )

        XCTAssertEqual(stored.namespace, "velora.companion.seraphine")
    }
}
