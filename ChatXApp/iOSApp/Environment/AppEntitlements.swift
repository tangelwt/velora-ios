import Foundation
import Observation
import ChatXCore
import ChatXIAP
import ChatXNetworking

/// Single source of truth for the user's current subscription tier across the
/// whole app. Every screen that gates UI on tier (Video lock, Draw HD chip,
/// Companion quota, Profile crown badge, etc.) should read from this object
/// rather than hold its own copy.
///
/// Phase 1.4：tier 由 `LiveIAPService` 从 StoreKit 2 的 `Transaction.currentEntitlements`
/// 计算得出，并通过 `transactionUpdates` 持续同步（订阅续订、退款、家庭共享、
/// 跨设备恢复等都会经过 listener）。开发者可在调试构建里通过 Settings 强制覆盖。
///
/// Tier 仍持久化到 UserDefaults，作为冷启动到 IAP 同步完成之间的"乐观缓存"——
/// `bind(to:)` 跑完后会被真实权益覆盖。
@MainActor
@Observable
final class AppEntitlements {

    /// Singleton — every view binds to `.shared`.
    static let shared = AppEntitlements()

    var tier: Tier {
        didSet {
            guard tier != oldValue else { return }
            UserDefaults.standard.set(tier.rawValue, forKey: Self.tierKey)
        }
    }

    /// 是否首购可享（用于 paywall 显示首月特价）
    var firstPurchaseEligible: Bool = true
    var energyBalance: Int = 0
    var trialExpiresAt: Date?

    private static let tierKey = "chatx.entitlements.tier"
    private var iapService: IAPService? = nil
    private var billingService: (any BillingService)? = nil
    private var listenerTask: Task<Void, Never>? = nil
    /// A direct purchase result and Transaction.updates can describe the same
    /// StoreKit transaction. Coalesce them so the receipt is delivered once.
    private var transactionSyncTasks: [UInt64: Task<Bool, Never>] = [:]
    /// Serializes deferred-receipt replay. Concurrent reconcile calls share
    /// one drain instead of racing snapshots of the same queue.
    private var deferredSyncTask: Task<Bool, Never>? = nil

    private init() {
        let raw = UserDefaults.standard.string(forKey: Self.tierKey) ?? Tier.free.rawValue
        self.tier = Tier(rawValue: raw) ?? .free
    }

    /// 把 entitlements 绑定到一个 IAPService 实例。App 启动时调一次。
    /// - 立即从 IAPService 拉一次最新权益覆盖本地缓存
    /// - 注册 `transactionUpdates` listener，每条新交易都重算 tier
    func bind(to iap: IAPService, billing: (any BillingService)? = nil) {
        guard iapService == nil else { return }   // 只绑一次
        self.iapService = iap
        self.billingService = billing

        // 1) 启动时立刻同步一次
        Task { [weak self] in
            guard let self else { return }
            await self.reconcile()
        }

        // 2) 持续监听后续交易
        listenerTask?.cancel()
        listenerTask = Task { [weak self] in
            for await transaction in iap.transactionUpdates {
                guard let self else { return }
                _ = await self.sync(transaction: transaction)
            }
        }
    }

    @discardableResult
    func reconcile() async -> Bool {
        guard let iapService else { return false }
        if let billingService {
            var didReconcile = await drainDeferredSyncs()
            for transaction in await iapService.currentTransactions() {
                if !(await sync(transaction: transaction)) {
                    didReconcile = false
                }
            }
            do {
                apply(try await billingService.account())
            } catch {
                // A gateway/session outage must not turn a paid subscriber
                // into Free. Preserve the cached tier; when StoreKit can still
                // see an active subscription, refresh that local fallback too.
                let local = await iapService.entitlements()
                if local.tier != .free {
                    tier = local.tier
                    trialExpiresAt = local.plusTrialExpiresAt
                }
                didReconcile = false
                print("[Billing] Account refresh failed: \(error)")
            }
            firstPurchaseEligible = await iapService.isFirstPurchaseEligible()
            return didReconcile
        } else {
            await iapService.activateNewUserBenefits(now: .now)
            for transaction in await iapService.currentTransactions() {
                await iapService.finish(transactionId: transaction.transactionId)
            }
            let entitlements = await iapService.entitlements()
            tier = entitlements.tier
            firstPurchaseEligible = !entitlements.firstPurchaseUsed
            trialExpiresAt = entitlements.plusTrialExpiresAt
            energyBalance = await iapService.packBalance(for: IAPProductCatalog.coinBucket)
            firstPurchaseEligible = await iapService.isFirstPurchaseEligible()
            return true
        }
    }

    @discardableResult
    func sync(transaction: VerifiedTransaction) async -> Bool {
        if let existing = transactionSyncTasks[transaction.transactionId] {
            return await existing.value
        }
        let task = Task { [weak self] in
            guard let self else { return false }
            return await self.performSync(transaction: transaction)
        }
        transactionSyncTasks[transaction.transactionId] = task
        let result = await task.value
        transactionSyncTasks.removeValue(forKey: transaction.transactionId)
        return result
    }

    private func performSync(transaction: VerifiedTransaction) async -> Bool {
        guard let iapService else { return false }
        guard transaction.environment != .xcode else {
            await iapService.finish(transactionId: transaction.transactionId)
            return false
        }
        guard let billingService else {
            await reconcile()
            // Development/local mode has no Gateway to confirm against. Local
            // StoreKit state is the authority there, so finish only after its
            // entitlement state and consumable balance have been persisted.
            await iapService.finish(transactionId: transaction.transactionId)
            return true
        }
        do {
            apply(try await billingService.sync(signedTransaction: transaction.jws))
            await iapService.finish(transactionId: transaction.transactionId)
            return true
        } catch {
            // Persist the signed StoreKit payload before finishing. This covers
            // timeouts, temporary auth/session failures, and server-side
            // configuration faults without silently dropping a consumable.
            // If the queue cannot be written durably, leave the StoreKit
            // transaction unfinished so StoreKit redelivers it next launch.
            let queued = deferSync(transaction.jws)
            print("[Billing] Sync failed, \(queued ? "queued for retry" : "queue write failed; leaving transaction unfinished"): \(error)")
            if queued {
                await iapService.finish(transactionId: transaction.transactionId)
            }
            return false
        }
    }

    // MARK: - Deferred server sync

    /// Signed transactions the backend has not accepted yet. The payload is
    /// written to an atomically replaced file before its StoreKit transaction
    /// is finished, so a failed delivery cannot silently lose a consumable
    /// while the Store remains usable. Older builds kept this queue in
    /// UserDefaults; it is migrated on first read.
    private static let deferredSyncKey = "chatx.billing.deferredSignedTransactions"

    private static var deferredSyncFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Velora", isDirectory: true)
            .appendingPathComponent("deferred-signed-transactions.json")
    }

    private var deferredSyncs: [String] {
        loadDeferredSyncs()
    }

    private func loadDeferredSyncs() -> [String] {
        var queue: [String] = []
        if let data = try? Data(contentsOf: Self.deferredSyncFileURL),
           let stored = try? JSONDecoder().decode([String].self, from: data) {
            queue = stored
        }
        let legacy = UserDefaults.standard.stringArray(forKey: Self.deferredSyncKey) ?? []
        if !legacy.isEmpty {
            for jws in legacy where !queue.contains(jws) {
                queue.append(jws)
            }
            // Only drop the legacy copy once the merged queue is durably in
            // the file; otherwise a later read merges it again (deduplicated).
            if persistDeferredSyncs(queue) {
                UserDefaults.standard.removeObject(forKey: Self.deferredSyncKey)
            }
        }
        return queue
    }

    @discardableResult
    private func persistDeferredSyncs(_ queue: [String]) -> Bool {
        do {
            let fileURL = Self.deferredSyncFileURL
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(queue)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // Flush the replaced file before the caller finishes the StoreKit
            // transaction; an app kill must not be able to resurrect the
            // pre-write queue after StoreKit has forgotten the receipt.
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.synchronize()
            try handle.close()
            return true
        } catch {
            print("[Billing] Deferred receipt queue write failed: \(error)")
            return false
        }
    }

    @discardableResult
    private func deferSync(_ jws: String) -> Bool {
        var queue = deferredSyncs
        guard !queue.contains(jws) else { return true }
        queue.append(jws)
        return persistDeferredSyncs(queue)
    }

    /// Replays queued receipts serially and removes each one only after the
    /// backend confirms it. Removals are applied to the live queue one at a
    /// time — never by writing back a snapshot taken before the awaits — so
    /// a receipt enqueued while a replay is in flight cannot be overwritten
    /// and lost. A locally verified StoreKit transaction can be rejected
    /// while a session is stale or backend configuration is rolling out;
    /// dropping it would make a paid consumable unrecoverable, so failures
    /// stay queued for the next reconcile.
    private func drainDeferredSyncs() async -> Bool {
        if let deferredSyncTask {
            return await deferredSyncTask.value
        }
        let task = Task { [weak self] in
            guard let self else { return false }
            return await self.performDrainDeferredSyncs()
        }
        deferredSyncTask = task
        let result = await task.value
        deferredSyncTask = nil
        return result
    }

    private func performDrainDeferredSyncs() async -> Bool {
        guard let billingService else { return true }
        var attempted: Set<String> = []
        var allDelivered = true
        while let jws = deferredSyncs.first(where: { !attempted.contains($0) }) {
            attempted.insert(jws)
            do {
                apply(try await billingService.sync(signedTransaction: jws))
                // Server confirmed this receipt: remove exactly it from the
                // current queue, preserving anything enqueued meanwhile.
                var queue = deferredSyncs
                queue.removeAll { $0 == jws }
                if !persistDeferredSyncs(queue) {
                    // The receipt stays on disk and will be replayed; server
                    // sync is idempotent per transaction, so this is safe.
                    allDelivered = false
                }
            } catch {
                allDelivered = false
                print("[Billing] Deferred receipt still pending: \(error)")
            }
        }
        return allDelivered
    }

    private func apply(_ account: BackendAccountSnapshot) {
        tier = Tier.fromServer(account.tier)
        energyBalance = account.energyBalance
        trialExpiresAt = Self.parseServerDate(account.trialExpiresAt)
    }

    private static func parseServerDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return ISO8601DateFormatter().date(from: value)
    }

    /// Drops the previous identity's cached entitlement on sign-out or an
    /// account switch. The next reconcile repopulates it from the server /
    /// StoreKit for whoever is signed in now; the deferred-receipt queue is
    /// deliberately kept (paid receipts must survive identity changes).
    func resetCachedAccountState() {
        tier = .free
        energyBalance = 0
        trialExpiresAt = nil
        firstPurchaseEligible = true
    }

    /// Manually override the active tier. Called by the dev switcher in
    /// Settings (debug only) and rarely from internal flows.
    func setTier(_ newTier: Tier) {
        tier = newTier
    }
}
