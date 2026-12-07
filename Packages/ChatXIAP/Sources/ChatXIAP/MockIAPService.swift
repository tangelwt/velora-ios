import Foundation
import ChatXCore

/// In-memory mock for the paywall flow before StoreKit 2 is wired up in Phase 1.4.
///
/// The mock simulates:
/// - First-purchase eligibility (defaults to true; consumes after a "purchase")
/// - Purchase delays (~1.2 s as if Apple was confirming)
/// - Tier upgrades broadcast to the App via the public `transactionUpdates` stream
///
/// The display catalog (titles + localized prices) is injected at construction
/// time via a `LocalizedCatalog` because region-specific literals must live in
/// the app target — see comment on `IAPProductCatalog`.
public final actor MockIAPService: IAPService {

    /// What the host app supplies to drive `products()` listing. Region-aware
    /// strings are owned by the app target, not this package.
    public struct LocalizedCatalog: Sendable {
        public let subscriptions: [IAPProductCatalog.DisplayInfo]
        public let packs: [IAPProductCatalog.DisplayInfo]
        public let permanentUnlocks: [IAPProductCatalog.DisplayInfo]
        public init(subscriptions: [IAPProductCatalog.DisplayInfo],
                    packs: [IAPProductCatalog.DisplayInfo],
                    permanentUnlocks: [IAPProductCatalog.DisplayInfo] = []) {
            self.subscriptions = subscriptions
            self.packs = packs
            self.permanentUnlocks = permanentUnlocks
        }
    }

    private let catalog: LocalizedCatalog
    private var firstPurchaseUsed: Bool = false
    private var currentEntitlements: Entitlements = .free
    private var packBalances: [String: Int] = [:]
    private var newUserBenefitsActivated: Bool = false
    private var firstSubscriptionBonusGranted: Bool = false
    private var plusTrialExpiresAt: Date? = nil
    private var monthlyCoinGrantKeys: Set<String> = []

    private let updatesContinuation: AsyncStream<VerifiedTransaction>.Continuation
    public nonisolated let transactionUpdates: AsyncStream<VerifiedTransaction>

    public init(catalog: LocalizedCatalog) {
        self.catalog = catalog
        var continuation: AsyncStream<VerifiedTransaction>.Continuation!
        let stream = AsyncStream<VerifiedTransaction> { c in continuation = c }
        self.transactionUpdates = stream
        self.updatesContinuation = continuation
    }

    public func products() async throws -> [IAPProduct] {
        let subs = catalog.subscriptions.map {
            IAPProduct(id: $0.id, displayName: $0.title, displayPrice: $0.displayPrice, kind: .autoRenewable)
        }
        let packs = catalog.packs.map {
            IAPProduct(id: $0.id, displayName: $0.title, displayPrice: $0.displayPrice, kind: .consumable)
        }
        let unlocks = catalog.permanentUnlocks.map {
            IAPProduct(id: $0.id, displayName: $0.title, displayPrice: $0.displayPrice, kind: .consumable)
        }
        return subs + packs + unlocks
    }

    public func purchase(productId: String) async throws -> PurchaseResult {
        // Simulate Apple-confirmation delay.
        try await Task.sleep(nanoseconds: 1_200_000_000)

        let txn = VerifiedTransaction(
            productId: productId,
            originalTransactionId: UInt64(Date().timeIntervalSince1970 * 1000),
            purchaseDate: .now,
            expirationDate: subscriptionExpirationDate(for: productId),
            jws: "mock-jws-\(productId)-\(UUID().uuidString.prefix(8))"
        )

        applyTransaction(txn)
        updatesContinuation.yield(txn)

        return .success(txn)
    }

    public func restore() async throws {
        // Mock: no-op (we'd resync StoreKit transactions here in Phase 1.4).
    }

    public func currentTransactions() async -> [VerifiedTransaction] { [] }

    public func finish(transactionId: UInt64) async {}

    public func entitlements() async -> Entitlements {
        // Single-tier model (2026-07-16): the new-user trial grants the merged
        // Pro tier so trial users experience the actual product being sold.
        guard let plusTrialExpiresAt, plusTrialExpiresAt > .now, currentEntitlements.tier < .pro else {
            return currentEntitlements
        }
        return Entitlements(
            tier: .pro,
            activeSubscriptionId: currentEntitlements.activeSubscriptionId,
            firstPurchaseUsed: currentEntitlements.firstPurchaseUsed,
            plusFirstMonthExpiresAt: currentEntitlements.plusFirstMonthExpiresAt,
            plusTrialExpiresAt: plusTrialExpiresAt,
            renewalDate: currentEntitlements.renewalDate
        )
    }

    public func isFirstPurchaseEligible() async -> Bool {
        !firstPurchaseUsed
    }

    public func activateNewUserBenefits(now: Date) async {
        guard !newUserBenefitsActivated else { return }
        newUserBenefitsActivated = true
        packBalances[IAPProductCatalog.coinBucket, default: 0] += IAPProductCatalog.welcomeCoinGrant
        plusTrialExpiresAt = Calendar.current.date(
            byAdding: .day,
            value: IAPProductCatalog.newUserProTrialDays,
            to: now
        )
    }

    /// QA helper: read pack balance for a bucket.
    public func packBalance(for bucket: String) async -> Int {
        packBalances[bucket] ?? 0
    }

    @discardableResult
    public func consumePack(bucket: String, count: Int = 1) async -> Bool {
        let current = packBalances[bucket] ?? 0
        guard current >= count else { return false }
        packBalances[bucket] = current - count
        return true
    }

    /// QA helper: directly grant a tier without going through purchase.
    public func override(tier: Tier) {
        currentEntitlements = Entitlements(tier: tier)
    }

    // MARK: Internal

    private func subscriptionExpirationDate(for productId: String) -> Date? {
        switch productId {
        case IAPProductCatalog.proMonthly:
            return Calendar.current.date(byAdding: .month, value: 1, to: .now)
        case IAPProductCatalog.proYearly:
            return Calendar.current.date(byAdding: .year, value: 1, to: .now)
        default:
            return nil
        }
    }

    private func applyTransaction(_ txn: VerifiedTransaction) {
        switch txn.productId {
        case IAPProductCatalog.proMonthly, IAPProductCatalog.proYearly:
            grantFirstSubscriptionBonusIfNeeded(tier: .pro)
            grantMonthlyCoinsIfNeeded(tier: .pro, date: txn.purchaseDate)
            firstPurchaseUsed = true
            currentEntitlements = Entitlements(
                tier: .pro,
                activeSubscriptionId: txn.productId,
                firstPurchaseUsed: true,
                plusTrialExpiresAt: plusTrialExpiresAt,
                renewalDate: txn.expirationDate
            )

        default:
            // Consumable
            if let grant = IAPProductCatalog.creditGrant(for: txn.productId) {
                packBalances[grant.bucket, default: 0] += grant.count
            }
        }
    }

    private func grantFirstSubscriptionBonusIfNeeded(tier: Tier) {
        guard !firstSubscriptionBonusGranted else { return }
        firstSubscriptionBonusGranted = true
        guard tier == .pro else { return }
        packBalances[IAPProductCatalog.coinBucket, default: 0] += IAPProductCatalog.proFirstSubscriptionBonusCoins
    }

    private func grantMonthlyCoinsIfNeeded(tier: Tier, date: Date) {
        let amount: Int
        switch tier {
        case .free: return
        case .pro: amount = IAPProductCatalog.proMonthlyCoins
        }
        let key = monthlyGrantKey(tier: tier, date: date)
        guard !monthlyCoinGrantKeys.contains(key) else { return }
        monthlyCoinGrantKeys.insert(key)
        packBalances[IAPProductCatalog.coinBucket, default: 0] += amount
    }

    private func monthlyGrantKey(tier: Tier, date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month], from: date)
        return "\(tier.rawValue)-\(components.year ?? 0)-\(components.month ?? 0)"
    }
}
