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
    /// Account that initiated the purchase currently in flight (outer nil =
    /// none). A receipt belongs to whoever tapped Buy, not to whoever is
    /// signed in when StoreKit delivers it: binding at initiation lets the
    /// direct purchase result AND a Transaction.updates delivery that wins
    /// the coalescing race attribute the receipt to the buyer, even after
    /// an account switch. Inner nil = initiated signed out (no owner; the
    /// queue's legacy claim semantics apply).
    private var inFlightPurchaseAccount: String?? = nil

    /// Called by purchase entry points right before StoreKit is invoked,
    /// with the account captured when the user tapped Buy. Pair with
    /// `endPurchase()` once the result has been synced.
    func beginPurchase(account: String?) {
        inFlightPurchaseAccount = .some(account)
    }

    func endPurchase() {
        inFlightPurchaseAccount = nil
    }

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
        // Balance/tier write-backs bind to the starting identity; a
        // sign-in/sign-out/switch mid-reconcile must not let the old
        // identity's snapshot overwrite the new one's UI. Nil is the
        // signed-out guest identity, compared exactly like an account.
        let startAccount = BackendAuth.sessionUserID
        func stillCurrent() -> Bool {
            BackendAuth.sessionUserID == startAccount
        }
        if billingService != nil, startAccount == nil {
            // Signed out: subscription state comes from StoreKit alone
            // (subscribing without an account is supported; the
            // transaction identity owns it until sign-in maps it).
            // Energy belongs to the real account, so it reads 0 and no
            // wallet call is made. Transaction sync is still attempted
            // so the backend can record the purchase against the
            // transaction identity; failures queue for sign-in replay.
            var didReconcile = true
            for transaction in await iapService.currentTransactions() {
                if !(await sync(transaction: transaction)) {
                    didReconcile = false
                }
            }
            let local = await iapService.entitlements()
            guard stillCurrent() else { return false }
            tier = local.tier
            trialExpiresAt = nil
            energyBalance = 0
            firstPurchaseEligible = await iapService.isFirstPurchaseEligible()
            return didReconcile
        }
        if let billingService {
            var didReconcile = await drainDeferredSyncs()
            for transaction in await iapService.currentTransactions() {
                if !(await sync(transaction: transaction)) {
                    didReconcile = false
                }
            }
            do {
                let account = try await billingService.account()
                if stillCurrent() { apply(account) }
            } catch {
                // A gateway/session outage must not turn a paid subscriber
                // into Free. Preserve the cached tier; when StoreKit can still
                // see an active subscription, refresh that local fallback too.
                let local = await iapService.entitlements()
                if stillCurrent(), local.tier != .free {
                    tier = local.tier
                    trialExpiresAt = local.plusTrialExpiresAt
                }
                didReconcile = false
                print("[Billing] Account refresh failed: \(error)")
            }
            let eligible = await iapService.isFirstPurchaseEligible()
            if stillCurrent() { firstPurchaseEligible = eligible }
            return didReconcile
        } else {
            await iapService.activateNewUserBenefits(now: .now)
            for transaction in await iapService.currentTransactions() {
                await iapService.finish(transactionId: transaction.transactionId)
            }
            let entitlements = await iapService.entitlements()
            guard stillCurrent() else { return false }
            tier = entitlements.tier
            firstPurchaseEligible = !entitlements.firstPurchaseUsed
            trialExpiresAt = entitlements.plusTrialExpiresAt
            let balance = await iapService.packBalance(for: IAPProductCatalog.coinBucket)
            guard stillCurrent() else { return false }
            energyBalance = balance
            let eligible = await iapService.isFirstPurchaseEligible()
            if stillCurrent() { firstPurchaseEligible = eligible }
            return true
        }
    }

    /// `initiatingAccount` binds the receipt to the account that started
    /// the purchase (outer nil = ambient delivery — listener/reconcile —
    /// where the current session is the only attribution available; the
    /// in-flight purchase binding still applies then, so a listener
    /// delivery racing the direct purchase result cannot steal the
    /// attribution after an account switch).
    @discardableResult
    func sync(transaction: VerifiedTransaction, initiatingAccount: String?? = nil) async -> Bool {
        if let existing = transactionSyncTasks[transaction.transactionId] {
            return await existing.value
        }
        let task = Task { [weak self] in
            guard let self else { return false }
            return await self.performSync(transaction: transaction, initiatingAccount: initiatingAccount)
        }
        transactionSyncTasks[transaction.transactionId] = task
        let result = await task.value
        transactionSyncTasks.removeValue(forKey: transaction.transactionId)
        return result
    }

    private func performSync(transaction: VerifiedTransaction, initiatingAccount: String?? = nil) async -> Bool {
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
        // Attribution: the initiating account when bound (explicitly or via
        // the in-flight purchase), else the current session. If the buyer
        // is no longer the signed-in account, do NOT sync under the new
        // session and do NOT tag the queue entry with it — queue the
        // receipt under the buyer so it replays when they sign back in.
        let binding = initiatingAccount ?? inFlightPurchaseAccount
        let account: String?
        if let binding {
            account = binding
            if let account, deletedDeferredSyncAccountIDs.contains(account) {
                await iapService.finish(transactionId: transaction.transactionId)
                return false
            }
            guard BackendAuth.sessionUserID == account else {
                let queued = deferSync(transaction.jws, accountID: account)
                print("[Billing] Buyer no longer signed in, \(queued ? "queued under buyer for retry" : "queue write failed; leaving transaction unfinished")")
                if queued {
                    await iapService.finish(transactionId: transaction.transactionId)
                }
                return false
            }
        } else {
            account = BackendAuth.sessionUserID
        }
        do {
            let snapshot = try await billingService.sync(signedTransaction: transaction.jws)
            if BackendAuth.sessionUserID == account { apply(snapshot, signedOut: account == nil) }
            await iapService.finish(transactionId: transaction.transactionId)
            return true
        } catch {
            // Account deletion can complete while the receipt is in flight.
            if let account, deletedDeferredSyncAccountIDs.contains(account) {
                await iapService.finish(transactionId: transaction.transactionId)
                return false
            }
            // Persist the signed StoreKit payload before finishing. This covers
            // timeouts, temporary auth/session failures, and server-side
            // configuration faults without silently dropping a consumable.
            // If the queue cannot be written durably, leave the StoreKit
            // transaction unfinished so StoreKit redelivers it next launch.
            let queued = deferSync(transaction.jws, accountID: account)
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
    private var deletedDeferredSyncAccountIDs: Set<String> = []

    private static var deferredSyncFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Velora", isDirectory: true)
            .appendingPathComponent("deferred-signed-transactions.json")
    }

    /// One queued receipt, tagged with the account whose session it must
    /// be replayed under. Replaying account A's receipt under account B's
    /// session would credit the wrong wallet, so entries wait until their
    /// own account signs in again — never discarded, never cross-sent.
    /// `accountID == nil` marks entries queued before tagging existed
    /// (legacy file/UserDefaults formats); they are claimed by the first
    /// account to drain after the update, the same one-time claim the
    /// pre-isolation local data uses, so paid receipts are not stranded.
    private struct DeferredSyncEntry: Codable, Equatable {
        var accountID: String?
        var jws: String
    }

    private var deferredSyncs: [DeferredSyncEntry] {
        loadDeferredSyncs()
    }

    func purgeDeferredSyncs(for account: String) {
        deletedDeferredSyncAccountIDs.insert(account)
        _ = loadDeferredSyncs()
    }

    private func loadDeferredSyncs() -> [DeferredSyncEntry] {
        var queue: [DeferredSyncEntry] = []
        if let data = try? Data(contentsOf: Self.deferredSyncFileURL) {
            if let stored = try? JSONDecoder().decode([DeferredSyncEntry].self, from: data) {
                queue = stored
            } else if let legacy = try? JSONDecoder().decode([String].self, from: data) {
                queue = legacy.map { DeferredSyncEntry(accountID: nil, jws: $0) }
            }
        }
        let legacy = UserDefaults.standard.stringArray(forKey: Self.deferredSyncKey) ?? []
        if !legacy.isEmpty {
            for jws in legacy where !queue.contains(where: { $0.jws == jws }) {
                queue.append(DeferredSyncEntry(accountID: nil, jws: jws))
            }
        }
        let previousCount = queue.count
        queue.removeAll { entry in
            entry.accountID.map(deletedDeferredSyncAccountIDs.contains) == true
        }
        if !legacy.isEmpty || previousCount != queue.count {
            // Only drop the legacy copy once the merged queue is durably in
            // the file; otherwise a later read merges it again (deduplicated).
            if persistDeferredSyncs(queue) {
                UserDefaults.standard.removeObject(forKey: Self.deferredSyncKey)
            }
        }
        return queue
    }

    @discardableResult
    private func persistDeferredSyncs(_ queue: [DeferredSyncEntry]) -> Bool {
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
    private func deferSync(_ jws: String, accountID: String?) -> Bool {
        var queue = deferredSyncs
        guard !queue.contains(where: { $0.jws == jws }) else { return true }
        queue.append(DeferredSyncEntry(accountID: accountID, jws: jws))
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
        // Only this session's own receipts replay. Entries belonging to
        // another account stay queued for their owner's next sign-in;
        // untagged legacy entries are claimed by the current account.
        while let currentAccount = BackendAuth.sessionUserID,
              let entry = deferredSyncs.first(where: {
                  !attempted.contains($0.jws)
                      && ($0.accountID == nil || $0.accountID == currentAccount)
              }) {
            attempted.insert(entry.jws)
            do {
                let snapshot = try await billingService.sync(signedTransaction: entry.jws)
                // Apply only if the session is still the receipt's account;
                // the removal below is still correct after a switch — the
                // server confirmed it under the session that sent it.
                if BackendAuth.sessionUserID == currentAccount { apply(snapshot) }
                // Server confirmed this receipt: remove exactly it from the
                // current queue, preserving anything enqueued meanwhile.
                var queue = deferredSyncs
                queue.removeAll { $0.jws == entry.jws }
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

    private func apply(_ account: BackendAccountSnapshot, signedOut: Bool = false) {
        tier = Tier.fromServer(account.tier)
        // Signed out there is no wallet: a transaction-sync snapshot
        // must never surface an Energy balance for guest-local mode.
        energyBalance = signedOut ? 0 : account.energyBalance
        trialExpiresAt = signedOut ? nil : Self.parseServerDate(account.trialExpiresAt)
    }

    private static func parseServerDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return ISO8601DateFormatter().date(from: value)
    }

    /// Drops the previous identity's cached entitlement on sign-out or an
    /// account switch. The next reconcile repopulates it from the server /
    /// StoreKit for whoever is signed in now; the deferred-receipt queue is
    /// deliberately kept, each entry tagged with its account so it only
    /// replays under its owner's session (paid receipts must survive
    /// identity changes without being credited to the wrong wallet).
    /// Applies the tier/energy snapshot returned by /v1/auth/link so an
    /// account switch shows the switched-to wallet immediately instead
    /// of waiting for the next reconcile (owner bug 2026-12-25).
    func applyLinkedAccount(tier serverTier: String?, energyBalance: Int?, trialExpiresAt: String?) {
        if let serverTier { tier = Tier.fromServer(serverTier) }
        if let energyBalance { self.energyBalance = energyBalance }
        self.trialExpiresAt = Self.parseServerDate(trialExpiresAt)
    }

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
