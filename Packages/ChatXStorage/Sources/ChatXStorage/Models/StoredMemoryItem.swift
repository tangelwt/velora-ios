import Foundation
import SwiftData
import ChatXCore

/// SwiftData mirror of `MemoryItem`. The pure value type lives in `ChatXCore` so it
/// can be transmitted in DTOs and tested without `SwiftData`.
@Model
public final class StoredMemoryItem {
    public static let defaultNamespace = "velora.companion.default"

    @Attribute(.unique) public var id: UUID
    public var text: String
    public var namespace: String
    public var createdAt: Date
    public var updatedAt: Date
    public var source: String              // "auto" | "user"

    public init(
        id: UUID = UUID(),
        text: String,
        namespace: String = StoredMemoryItem.defaultNamespace,
        createdAt: Date = .now,
        updatedAt: Date? = nil,
        source: String = "auto"
    ) {
        self.id = id
        self.text = text
        self.namespace = namespace
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.source = source
    }

    public func toValue() -> MemoryItem {
        MemoryItem(
            id: id,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt,
            source: MemoryItem.Source(rawValue: source) ?? .auto
        )
    }

    public static func fromValue(_ value: MemoryItem, namespace: String = StoredMemoryItem.defaultNamespace) -> StoredMemoryItem {
        StoredMemoryItem(
            id: value.id,
            text: value.text,
            namespace: namespace,
            createdAt: value.createdAt,
            updatedAt: value.updatedAt,
            source: value.source.rawValue
        )
    }

    public static func recentDescriptor(namespace: String, limit: Int? = nil) -> FetchDescriptor<StoredMemoryItem> {
        var descriptor = FetchDescriptor<StoredMemoryItem>(
            predicate: #Predicate { $0.namespace == namespace },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        if let limit {
            descriptor.fetchLimit = limit
        }
        return descriptor
    }
}
