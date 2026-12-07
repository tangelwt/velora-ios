import Foundation
import Observation
import SwiftData
import ChatXCore
import ChatXStorage

/// SwiftData-backed history store for the smart assistant. Reads `Conversation`
/// records from the persistent store, applies the search filter, then groups by
/// recency bucket per Requirement 3.11.2.
///
/// Phase 1 keeps this local-only. CloudKit sync (Requirement 7.6) ships in
/// Phase 3 alongside the premium entitlement check.
@MainActor
@Observable
final class HistoryStore {

    // MARK: Public state

    /// Conversations grouped by recency bucket.
    var groups: [HistoryBucket: [HistoryItem]] = [:]
    var searchQuery: String = "" {
        didSet { rebuildGroups() }
    }

    private let context: ModelContext

    // MARK: Singleton — Phase 1 keeps a single store; later phases may inject per-account stores.
    static let shared = HistoryStore(context: PersistenceController.shared.mainContext)

    init(context: ModelContext) {
        self.context = context
        rebuildGroups()
    }

    // MARK: Public API

    /// Return today's conversations + 4 buckets of older ones, in display order.
    var orderedBuckets: [HistoryBucket] {
        HistoryBucket.allCases.filter { (groups[$0]?.isEmpty == false) }
    }

    /// Add or update a conversation when a chat message lands. Inserts a new
    /// `Conversation` record on first call for an id, otherwise patches the
    /// title + lastMessageAt.
    func upsert(id: UUID, title: String, lastMessagePreview: String, lastMessageAt: Date = .now) {
        let descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == id }
        )
        if let existing = (try? context.fetch(descriptor))?.first {
            // Preserve manual titles (Requirement 3.12.4).
            if !title.isEmpty && !existing.manualTitle {
                existing.title = String(title.prefix(20))
            }
            existing.lastMessageAt = lastMessageAt
        } else {
            let conv = Conversation(
                id: id,
                title: title.isEmpty ? "新对话" : String(title.prefix(20)),
                manualTitle: false,
                modelTierLabel: "fast",
                createdAt: lastMessageAt,
                lastMessageAt: lastMessageAt,
                archived: false
            )
            context.insert(conv)
        }
        try? context.save()
        rebuildGroups()
    }

    func delete(_ item: HistoryItem) {
        let id = item.id
        let descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == id }
        )
        if let existing = (try? context.fetch(descriptor))?.first {
            context.delete(existing)
            try? context.save()
        }
        rebuildGroups()
    }

    /// Manually mark a title as user-set so future auto-titles don't overwrite it.
    func renameManually(_ item: HistoryItem, to newTitle: String) {
        let id = item.id
        let descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == id }
        )
        if let existing = (try? context.fetch(descriptor))?.first {
            existing.title = String(newTitle.prefix(20))
            existing.manualTitle = true
            try? context.save()
        }
        rebuildGroups()
    }

    // MARK: Internals

    private func rebuildGroups() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Fetch all non-archived conversations sorted by lastMessageAt desc.
        // 排除 companion（伴侣）会话——它有自己专属的入口，不混进智能助手历史。
        var descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.archived == false && $0.modelTierLabel != "companion" },
            sortBy: [SortDescriptor(\.lastMessageAt, order: .reverse)]
        )
        descriptor.fetchLimit = 200

        let conversations = (try? context.fetch(descriptor)) ?? []
        let now = Date()

        var newGroups: [HistoryBucket: [HistoryItem]] = [:]
        for conv in conversations {
            let preview = lastMessagePreview(for: conv)
            if !q.isEmpty {
                let titleHit = conv.title.lowercased().contains(q)
                let previewHit = preview.lowercased().contains(q)
                if !titleHit && !previewHit { continue }
            }
            let item = HistoryItem(
                id: conv.id,
                title: conv.title,
                lastMessagePreview: preview,
                lastMessageAt: conv.lastMessageAt,
                archived: conv.archived
            )
            let bucket = HistoryBucket.bucket(for: conv.lastMessageAt, now: now)
            newGroups[bucket, default: []].append(item)
        }
        self.groups = newGroups
    }

    /// Most-recent message text trimmed to a single-line preview.
    private func lastMessagePreview(for conv: Conversation) -> String {
        let recent = conv.messages
            .sorted { $0.createdAt > $1.createdAt }
            .first
        guard let text = recent?.content, !text.isEmpty else { return "" }
        return text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// View model for a single conversation row in the sidebar.
struct HistoryItem: Identifiable, Equatable {
    let id: UUID
    var title: String
    var lastMessagePreview: String
    var lastMessageAt: Date
    var archived: Bool

    init(
        id: UUID = UUID(),
        title: String,
        lastMessagePreview: String,
        lastMessageAt: Date,
        archived: Bool = false
    ) {
        self.id = id
        self.title = title
        self.lastMessagePreview = lastMessagePreview
        self.lastMessageAt = lastMessageAt
        self.archived = archived
    }

    var relativeTimestamp: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh-Hans")
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: lastMessageAt, relativeTo: .now)
    }
}
