import Foundation

/// Pure helpers around Memory Item injection and ranking. Kept separate from
/// `MemoryService` so the algorithm is unit-testable without a network.
public enum MemoryInjection {

    /// Top-`limit` most-recent memories by `updatedAt`, descending.
    ///
    /// Property 12 contract:
    /// - returned length == `min(items.count, limit)`
    /// - exactly the most-recent `limit` items by `updatedAt`, in descending order
    /// Layered quotas from docs/memory-layers.md. Empty layers stay empty.
    public static func layered(_ items: [MemoryItem]) -> [MemoryItem] {
        MemoryLayer.select(items)
    }

    public static func mostRecent(_ items: [MemoryItem], limit: Int = 50) -> [MemoryItem] {
        guard limit > 0 else { return [] }
        return items
            .sorted { a, b in
                if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
                // Tie-break by id so the result is deterministic.
                return a.id.uuidString > b.id.uuidString
            }
            .prefix(limit)
            .map { $0 }
    }
}
