import Foundation
import SwiftData
import Observation
import ChatXNetworking
import ChatXStorage

/// Serializes writes per account and companion. SwiftData is the durable queue.
/// A pending deletion has no text and is excluded from all memory prompts.
@MainActor
@Observable
final class CompanionMemorySync {
    static let shared = CompanionMemorySync()
    private let service = ProactiveService()
    private var context: ModelContext { PersistenceController.shared.mainContext }
    private(set) var active = Set<String>()
    private(set) var failed = Set<String>()
    private var requested = Set<String>()
    private var revisions: [String: UUID] = [:]

    func revision(_ namespace: String) -> UUID? { revisions[namespace] }

    func wasDeleted(_ id: UUID, namespace: String) -> Bool {
        UserDefaults.standard.stringArray(forKey: namespace + ".forgotten")?.contains(id.uuidString) == true
    }

    /// Keep only IDs to ignore a stale restore that started before a delete.
    private func rememberDeleted(_ ids: [UUID], namespace: String) {
        let key = namespace + ".forgotten"
        var removed = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        removed.formUnion(ids.map(\.uuidString))
        UserDefaults.standard.set(removed.sorted(), forKey: key)
    }

    /// `rememberDeleted` records the ids as forgotten so no stale
    /// snapshot or replay can resurrect them — right for a deletion
    /// the user asked for. System cleanup that a later legitimate
    /// write must be able to undo under the same deterministic id
    /// (a remote episode replay that saves again) passes `false`.
    func stage(_ items: [StoredMemoryItem], for id: String, deleting: Bool = false,
               rememberDeleted: Bool = true) throws {
        guard let scope = AccountLocalCache.memoryNamespace(companionID: id),
              items.allSatisfy({ $0.namespace == scope && !$0.pendingDeletion }) else {
            throw ProactiveError.serverError(401)
        }
        for item in items { item.stageSync(for: id, deleting: deleting) }
        try context.save()
        if deleting {
            revisions[scope] = UUID()
            if rememberDeleted { self.rememberDeleted(items.map(\.id), namespace: scope) }
        }
        if !items.isEmpty { refresh(id) }
    }

    func retryPending() {
        guard let prefix = AccountLocalCache.memoryNamespacePrefix else { return }
        let pending = FetchDescriptor<StoredMemoryItem>(predicate: #Predicate { $0.pendingRevision != nil })
        let items = (try? context.fetch(pending)) ?? []
        for id in Set(items.filter { $0.namespace.hasPrefix(prefix) }.compactMap(\.syncCompanionID)) {
            refresh(id)
        }
    }

    func refresh(_ id: String) {
        guard let account = AccountLocalCache.accountID,
              let scope = AccountLocalCache.memoryNamespace(companionID: id) else { return }
        guard active.insert(scope).inserted else {
            requested.insert(scope)
            return
        }
        failed.remove(scope)
        Task {
            defer { active.remove(scope) }
            repeat {
                requested.remove(scope)
                do {
                    try await reconcile(id: id, account: account, scope: scope)
                    failed.remove(scope)
                } catch {
                    failed.insert(scope)
                }
            } while requested.contains(scope) && AccountLocalCache.isStillCurrent(account)
        }
    }

    private func reconcile(id: String, account: String, scope: String) async throws {
        let query = FetchDescriptor<StoredMemoryItem>(predicate: #Predicate { $0.namespace == scope })
        let rows = try context.fetch(query)
        let initialRevision = revision(scope)
        let deleting = rows.contains { $0.pendingDeletion }
        var sent: [UUID: UUID] = [:]
        var writes: [[String: String]] = []
        for item in rows where item.pendingRevision != nil && item.syncCompanionID == id {
            guard AccountLocalCache.isStillCurrent(account) else { return }
            sent[item.id] = item.pendingRevision
            if item.pendingDeletion {
                try await service.deleteMemory(userId: account, companionId: id,
                                               memoryId: item.id.uuidString, expectedAccount: account)
            } else {
                let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
                writes.append(["id": item.id.uuidString, "text": item.text, "source": item.source,
                               "created_at": item.createdAt.formatted(style), "updated_at": item.updatedAt.formatted(style)])
            }
        }
        guard AccountLocalCache.isStillCurrent(account) else { return }
        if !writes.isEmpty {
            try await service.syncMemories(userId: account, companionId: id, memories: writes, expectedAccount: account)
        }
        guard AccountLocalCache.isStillCurrent(account) else { return }
        let snapshot = try await service.fetchMemories(userId: account, companionId: id, expectedAccount: account)
        guard AccountLocalCache.isStillCurrent(account) else { return }
        var remote: [UUID: ServerMemory] = [:]
        let guestIDs = SharedStoryPilot.shared.guestMemoryMap(target: account)
        for row in snapshot {
            if let key = UUID(uuidString: row.id), guestIDs[key] == nil { remote[key] = row }
        }

        var unconfirmed = false
        for item in try context.fetch(query) {
            let server = remote.removeValue(forKey: item.id)
            if let pending = item.pendingRevision {
                // An edit made during this request always wins over its response.
                guard sent[item.id] == pending else { continue }
                if item.pendingDeletion && server == nil {
                    context.delete(item)
                } else if !item.pendingDeletion && server?.text == item.text {
                    item.pendingRevision = nil
                } else {
                    unconfirmed = true
                }
            } else if let server {
                item.syncCompanionID = id
                let updated = Self.date(server.updated_at)
                guard let updated, updated > item.updatedAt else { continue }
                item.text = server.text
                item.source = server.source ?? item.source
                item.updatedAt = updated
            }
            // Absence is not a delete receipt. Older gateways silently cap
            // snapshots at 200. Only confirm an explicit pending delete above.
        }
        // A delayed snapshot cannot re-populate a cleared conversation.
        if deleting || revision(scope) != initialRevision { remote.removeAll() }
        for (uuid, row) in remote where !wasDeleted(uuid, namespace: scope) {
            // SwiftData UUIDs are globally unique, even across namespaces.
            let anyScope = FetchDescriptor<StoredMemoryItem>(predicate: #Predicate { $0.id == uuid })
            guard try context.fetchCount(anyScope) == 0 else { continue }
            let item = StoredMemoryItem(id: uuid, text: row.text, namespace: scope,
                                        createdAt: Self.date(row.created_at) ?? .now,
                                        updatedAt: Self.date(row.updated_at), source: row.source ?? "auto")
            item.syncCompanionID = id
            context.insert(item)
        }
        try context.save()
        if unconfirmed { throw ProactiveError.serverError(-1) }
    }

    private static func date(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
            ?? (try? Date.ISO8601FormatStyle().parse(raw))
    }
}
