import Foundation
import ChatXCore
import CryptoKit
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

    private func journalKey(_ scope: String) -> String { scope + ".memorySegments" }

    func journal(_ scope: String) -> MemoryJournal {
        guard let data = UserDefaults.standard.data(forKey: journalKey(scope)),
              let value = try? JSONDecoder().decode(MemoryJournal.self, from: data) else { return MemoryJournal() }
        return value
    }

    private func persist(_ value: MemoryJournal, _ scope: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: journalKey(scope))
        }
    }

    func completeTurn(_ scope: String) -> Int {
        var value = journal(scope)
        let number = value.completeTurn()
        persist(value, scope)
        return number
    }

    func index(_ id: UUID, segment: Int, scope: String) {
        var value = journal(scope)
        value.record(id, in: segment)
        persist(value, scope)
    }

    private func fingerprint(_ text: String) -> String {
        let normalized = MemoryLayer.normalize(MemoryLayer.parse(text)?.text ?? text)
        return Data(SHA256.hash(data: Data(normalized.utf8))).base64EncodedString()
    }

    func isForgotten(_ text: String, scope: String) -> Bool {
        let ids = UserDefaults.standard.stringArray(forKey: scope + ".blockedAuto") ?? []
        return ids.contains(fingerprint(text)) ||
            MemoryLayer.forgottenTexts(namespace: scope).contains(MemoryLayer.normalize(text))
    }

    /// Cut prompt history at a user correction without deleting the visible chat.
    /// In-flight extractors must not restore pre-edit data after this point.
    func invalidate(_ scope: String, previous: [String], ids: Set<UUID>) {
        revisions[scope] = UUID()
        let defaults = UserDefaults.standard
        defaults.set(Date.now, forKey: scope + ".contextAfter")
        var blocked = Set(defaults.stringArray(forKey: scope + ".blockedAuto") ?? [])
        blocked.formUnion(previous.filter { !$0.isEmpty }.map { fingerprint($0) })
        defaults.set(blocked.sorted(), forKey: scope + ".blockedAuto")
        var value = journal(scope)
        value.forget(ids)
        persist(value, scope)
    }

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
        let previous = deleting && rememberDeleted ? items.map(\.text) : []
        for item in items { item.stageSync(for: id, deleting: deleting) }
        try context.save()
        if deleting {
            revisions[scope] = UUID()
            if rememberDeleted {
                invalidate(scope, previous: previous, ids: Set(items.map(\.id)))
                self.rememberDeleted(items.map(\.id), namespace: scope)
            }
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
            for start in stride(from: 0, to: writes.count, by: 200) {
                guard AccountLocalCache.isStillCurrent(account) else { return }
                let batch = Array(writes[start..<min(start + 200, writes.count)])
                try await service.syncMemories(userId: account, companionId: id, memories: batch, expectedAccount: account)
            }
        }
        guard AccountLocalCache.isStillCurrent(account) else { return }
        let snapshot = try await service.fetchMemorySnapshot(userId: account, companionId: id, expectedAccount: account)
        guard AccountLocalCache.isStillCurrent(account) else { return }
        var remote: [UUID: ServerMemory] = [:]
        let guestIDs = SharedStoryPilot.shared.guestMemoryMap(target: account)
        for row in snapshot.rows {
            if let key = UUID(uuidString: row.id), guestIDs[key] == nil { remote[key] = row }
        }

        let confirmedKey = scope + ".confirmedMemories"
        let known = Set(UserDefaults.standard.stringArray(forKey: confirmedKey) ?? [])
        let current = Set(remote.keys.map(\.uuidString))
        var removed: [UUID] = []
        var obsolete: [String] = []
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
                if item.text != server.text { obsolete.append(item.text) }
                item.text = server.text
                item.source = server.source ?? item.source
                item.updatedAt = updated
            } else if snapshot.complete, known.contains(item.id.uuidString),
                      item.syncCompanionID == id, revision(scope) == initialRevision {
                // Only a previously confirmed, non-pending row in a fully paged
                // snapshot can be removed. Old gateways can truncate at 200.
                removed.append(item.id)
                obsolete.append(item.text)
                context.delete(item)
            }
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
        if snapshot.complete && revision(scope) == initialRevision {
            UserDefaults.standard.set(current.sorted(), forKey: confirmedKey)
        }
        if !obsolete.isEmpty {
            rememberDeleted(removed, namespace: scope)
            invalidate(scope, previous: obsolete, ids: Set(removed))
        }
        if unconfirmed { throw ProactiveError.serverError(-1) }
    }

    private static func date(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
            ?? (try? Date.ISO8601FormatStyle().parse(raw))
    }
}
