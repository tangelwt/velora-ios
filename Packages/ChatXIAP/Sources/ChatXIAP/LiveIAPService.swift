import Foundation
import StoreKit
import ChatXCore

/// 真实的 StoreKit 2 实现。Phase 1.4 上架前必须用这个替换 `MockIAPService`。
///
/// 核心保证：
/// - **服务端权益是事实**：本地从 `Transaction.currentEntitlements` 算出来的 tier
///   只是缓存，回到 Phase 2 把 Vapor 后端起来后，所有服务端校验 JWS 后才发请求。
/// - **永不丢失购买**：构造时立刻启动 `Transaction.updates` listener task，
///   每条新交易（购买、续订、退款、家庭共享、跨设备恢复）先交给上层持久化
///   服务端校验请求，再由上层 finish。
/// - **首购权益**：从 `Transaction.all` 历史里查是否买过任意订阅产品（含 trial），
///   完整实现 Requirement 8.4.2。
/// - **消耗品余额**：消耗品交易收到后立即写入 `packBalances`，并按 transaction ID
///   去重，避免重试时重复发放。
///
/// **App Store Connect 配置要求**：
/// 必须在 ASC 后台建好以下产品 ID（与 `IAPProductCatalog` 对应）：
/// - 自动续订订阅：velora.pro.monthly / velora.pro.yearly
/// - 消耗品：velora.pack.coin.{tiny,small,medium,large,whale,legend}
/// - 永久解锁：velora.outfit.rose_afterglow / velora.outfit.velvet_night / velora.story.first_date
///
/// 第一次跑通建议：
/// 1. 在 ASC 配好产品并通过审核（沙盒测试不需要"通过"，只需要"等待审核"状态即可可购）
/// 2. 在设备 Settings > App Store > Sandbox Account 登录沙盒账号
/// 3. 用 Xcode 自带的 `Configuration.storekit` 也可以直接调试，无需 ASC
public final actor LiveIAPService: IAPService {

    /// Grant/balance state persisted in the Keychain so it survives relaunch
    /// AND reinstall — see LiveIAPStateStore for why this must not live in
    /// memory or UserDefaults (new-user gift farming / never-expiring trial).
    private var state = LiveIAPStateStore.load()
    private var updatesTask: Task<Void, Never>? = nil
    private var pendingTransactions: [UInt64: Transaction] = [:]
    private let appAccountTokenProvider: @Sendable () -> UUID?

    private func persist() {
        LiveIAPStateStore.save(state)
    }

    private let updatesContinuation: AsyncStream<VerifiedTransaction>.Continuation
    public nonisolated let transactionUpdates: AsyncStream<VerifiedTransaction>

    public init(
        appAccountToken: UUID? = nil,
        appAccountTokenProvider: (@Sendable () -> UUID?)? = nil
    ) {
        self.appAccountTokenProvider = appAccountTokenProvider ?? { appAccountToken }
        var continuation: AsyncStream<VerifiedTransaction>.Continuation!
        let stream = AsyncStream<VerifiedTransaction> { c in continuation = c }
        self.transactionUpdates = stream
        self.updatesContinuation = continuation

        // Listener deliberately NOT started here: no billing activity
        // before the age gate + third-party AI consent. ChatXAppMain
        // calls start() once both gates pass; unfinished transactions
        // are redelivered by StoreKit, so nothing is lost by waiting.
    }

    /// Start the Transaction.updates listener (background renewals,
    /// Ask to Buy, family sharing). Idempotent.
    public func start() async {
        guard updatesTask == nil else { return }
        await startTransactionListener()
    }

    deinit {
        updatesTask?.cancel()
        updatesContinuation.finish()
    }

    // MARK: - IAPService

    public func products() async throws -> [IAPProduct] {
        let allIds: Set<String> = [
            IAPProductCatalog.proMonthly,
            IAPProductCatalog.proYearly,
            IAPProductCatalog.coinPackTiny,
            IAPProductCatalog.coinPackSmall,
            IAPProductCatalog.coinPackMedium,
            IAPProductCatalog.coinPackLarge,
            IAPProductCatalog.coinPackWhale,
            IAPProductCatalog.coinPackLegend
        ]
        let storeProducts = try await Product.products(for: allIds)
        var products: [IAPProduct] = []
        products.reserveCapacity(storeProducts.count)
        for product in storeProducts {
            // An introductory offer existing in App Store Connect does not
            // mean this Apple Account may still use it. Only surface its
            // price/trial when StoreKit says the account is eligible;
            // otherwise the paywall must describe the ordinary paid terms.
            let eligibleForIntroOffer: Bool
            if let subscription = product.subscription {
                eligibleForIntroOffer = await subscription.isEligibleForIntroOffer
            } else {
                eligibleForIntroOffer = false
            }
            products.append(IAPProduct(
                id: product.id,
                displayName: product.displayName,
                displayPrice: product.displayPrice,
                price: product.price,
                introductoryDisplayPrice: eligibleForIntroOffer
                    ? product.subscription?.introductoryOffer?.displayPrice
                    : nil,
                introductoryTrialPeriod: eligibleForIntroOffer
                    ? Self.freeTrialPeriodText(product)
                    : nil,
                kind: kind(for: product)
            ))
        }
        return products
    }

    public func purchase(productId: String) async throws -> PurchaseResult {
        let products = try await Product.products(for: [productId])
        guard let product = products.first else {
            print("[LiveIAP] no product returned for id: \(productId)")
            return .productUnavailable
        }

        let result: Product.PurchaseResult
        do {
            if let appAccountToken = appAccountTokenProvider() {
                result = try await product.purchase(options: [.appAccountToken(appAccountToken)])
            } else {
                result = try await product.purchase()
            }
        } catch {
            // .userCancelled 不会抛错，所以这里到达多半是网络/系统问题。
            // 以前这里 return .verificationFailed，把"设备禁用了内购""没登录
            // App Store 账号""网络不通"全压成一句 "Purchase verification
            // failed."，界面上看不出真因，控制台的 print 也只有连着 Xcode 才
            // 看得见。改成抛出带原因的错误，让 UI 直接说人话。
            // storefront 一并带出来：productUnavailable 的官方含义是"商品在当前
            // storefront 不可售"，而 storefront 由实际生效的 App Store 账号决定，
            // 光看"设置里登录的是哪个沙盒账号"推不出来，必须实测。
            let storefront = await Storefront.current?.countryCode
            print("[LiveIAP] purchase threw: \(error) | storefront: \(storefront ?? "nil")")
            throw IAPPurchaseFailure(underlying: error, storefront: storefront, sweptTransactions: 0)
        }

        switch result {
        case .success(let verification):
            switch verification {
            case .verified(let transaction):
                return .success(recordVerifiedTransaction(transaction, jws: verification.jwsRepresentation))
            case .unverified:
                // App Store 签名验证失败，绝对不发权益
                return .verificationFailed
            }

        case .userCancelled:
            return .userCancelled

        case .pending:
            // Ask to Buy / SCA：等家长批准或额外验证。最终交易会从 Transaction.updates 进来。
            return .pending

        @unknown default:
            return .verificationFailed
        }
    }

    public func restore() async throws {
        // StoreKit 2 推荐用 AppStore.sync()，让系统重新拉一次 receipt
        try await AppStore.sync()
        // sync 之后所有恢复的交易会通过 Transaction.updates 进来
    }

    public func currentTransactions() async -> [VerifiedTransaction] {
        var result: [UInt64: VerifiedTransaction] = [:]
        for await verification in Transaction.currentEntitlements {
            guard case .verified(let transaction) = verification else { continue }
            applyPurchaseBenefits(transaction)
            pendingTransactions[transaction.id] = transaction
            result[transaction.id] = VerifiedTransaction(from: transaction, jws: verification.jwsRepresentation)
        }
        for await verification in Transaction.unfinished {
            guard case .verified(let transaction) = verification else { continue }
            applyPurchaseBenefits(transaction)
            pendingTransactions[transaction.id] = transaction
            result[transaction.id] = VerifiedTransaction(from: transaction, jws: verification.jwsRepresentation)
        }
        return Array(result.values)
    }

    public func finish(transactionId: UInt64) async {
        guard let transaction = pendingTransactions.removeValue(forKey: transactionId) else { return }
        await transaction.finish()
    }

    public func entitlements() async -> Entitlements {
        // 从 currentEntitlements 计算最高 tier 和最近一次订阅信息
        var highest: Tier = .free
        var activeSubId: String? = nil
        var renewalDate: Date? = nil

        for await result in Transaction.currentEntitlements {
            guard case .verified(let txn) = result else { continue }

            // 判断这笔交易此刻是否仍然有效（订阅未过期、未退款）
            if let revoke = txn.revocationDate, revoke <= .now { continue }
            if let exp = txn.expirationDate, exp <= .now { continue }

            let tier = tierForProductId(txn.productID)
            if tier.rank > highest.rank {
                highest = tier
                activeSubId = txn.productID
                renewalDate = txn.expirationDate
            }
        }

        // 历史里只要曾经买过任意订阅，firstPurchaseUsed = true
        let priorIds = await collectPriorSubscriptionIds()
        let firstPurchaseUsed = !FirstPurchaseEligibility.isEligible(productIds: priorIds)

        if highest != .free {
            grantMonthlyCoinsIfNeeded(tier: highest, date: .now)
        }

        // Single-tier model (2026-07-16): the new-user trial grants the merged
        // Pro tier so trial users experience the actual product being sold.
        // The stored property keeps its legacy "plusTrial" name.
        if let trialExpiry = state.plusTrialExpiresAt, trialExpiry > .now, highest < .pro {
            highest = .pro
        }

        return Entitlements(
            tier: highest,
            activeSubscriptionId: activeSubId,
            firstPurchaseUsed: firstPurchaseUsed,
            plusFirstMonthExpiresAt: nil,
            plusTrialExpiresAt: state.plusTrialExpiresAt,
            renewalDate: renewalDate
        )
    }

    /// "7 days" for a free-trial introductory offer; nil when the product has
    /// no offer or the offer is a paid one (pay-up-front / pay-as-you-go),
    /// since only a genuine free trial may be described as free.
    private static func freeTrialPeriodText(_ product: Product) -> String? {
        guard let offer = product.subscription?.introductoryOffer,
              offer.paymentMode == .freeTrial else { return nil }
        let count = offer.period.value
        let unit: String
        switch offer.period.unit {
        case .day:   unit = count == 1 ? "day" : "days"
        case .week:  unit = count == 1 ? "week" : "weeks"
        case .month: unit = count == 1 ? "month" : "months"
        case .year:  unit = count == 1 ? "year" : "years"
        @unknown default: return nil
        }
        return "\(count) \(unit)"
    }

    public func isFirstPurchaseEligible() async -> Bool {
        let priorIds = await collectPriorSubscriptionIds()
        return FirstPurchaseEligibility.isEligible(productIds: priorIds)
    }

    /// Welcome Energy only. The automatic no-card Pro trial was removed on
    /// 2026-07-29 (owner decision): Velora now uses App Store introductory
    /// offers, where the free trial is part of a real subscription and a
    /// payment method is required. During such a trial StoreKit reports the
    /// user as subscribed, so the existing entitlement path already grants
    /// Pro — no trial-specific code is needed. Granting a second, card-free
    /// trial here would hand Pro to everyone who installs.
    ///
    /// `plusTrialExpiresAt` is intentionally left untouched so accounts that
    /// already hold a trial keep it until it lapses naturally.
    public func activateNewUserBenefits(now: Date) async {
        guard !state.newUserBenefitsActivated else { return }
        state.newUserBenefitsActivated = true
        state.packBalances[IAPProductCatalog.coinBucket, default: 0] += IAPProductCatalog.welcomeCoinGrant
        persist()
    }

    // MARK: - Helpers

    /// 后台 listener，处理 Apple 异步推过来的交易（续订、退款、跨设备恢复、Ask to Buy 通过）。
    private func startTransactionListener() async {
        let task = Task { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                switch result {
                case .verified(let transaction):
                    _ = await self.recordVerifiedTransaction(transaction, jws: result.jwsRepresentation)
                case .unverified(let transaction, _):
                    // A transaction that cannot be verified must not grant
                    // anything. It is safe to finish because there is no
                    // trusted payload to deliver to the Gateway.
                    await transaction.finish()
                }
            }
        }
        self.updatesTask = task
    }

    private func rememberPending(_ transaction: Transaction) {
        pendingTransactions[transaction.id] = transaction
    }

    /// Keeps StoreKit's transaction unfinished until AppEntitlements has either
    /// received server confirmation or durably queued its signed payload for a
    /// retry. If the app terminates before that happens, StoreKit returns the
    /// unfinished transaction on the next launch instead of losing a consumable.
    private func recordVerifiedTransaction(_ transaction: Transaction, jws: String) -> VerifiedTransaction {
        rememberPending(transaction)
        applyPurchaseBenefits(transaction)
        let verified = VerifiedTransaction(from: transaction, jws: jws)
        updatesContinuation.yield(verified)
        return verified
    }

    /// 消耗品交易会同时从 purchase result 和 Transaction.updates 抵达；必须
    /// 按 transaction ID 去重后才可写入本地余额。订阅 tier 仍由
    /// entitlements() 实时计算，不在这里写。
    private func applyPurchaseBenefits(_ txn: Transaction) {
        guard state.markTransactionProcessed(txn.id) else { return }
        let tier = tierForProductId(txn.productID)
        if tier != .free {
            grantFirstSubscriptionBonusIfNeeded(tier: tier)
            grantMonthlyCoinsIfNeeded(tier: tier, date: txn.purchaseDate)
        }
        if let grant = IAPProductCatalog.creditGrant(for: txn.productID) {
            state.packBalances[grant.bucket, default: 0] += grant.count
        }
        persist()
    }

    /// 拉历史里所有订阅类产品 ID（用于首购权益判断 Property 23）。
    private func collectPriorSubscriptionIds() async -> [String] {
        var ids: [String] = []
        for await result in Transaction.all {
            if case .verified(let txn) = result {
                if IAPProductCatalog.anySubscription.contains(txn.productID) {
                    ids.append(txn.productID)
                }
            }
        }
        return ids
    }

    /// Velora sells one paid tier: Pro.
    private func tierForProductId(_ id: String) -> Tier {
        switch id {
        case IAPProductCatalog.proMonthly, IAPProductCatalog.proYearly:
            return .pro
        default:
            return .free
        }
    }

    private func grantFirstSubscriptionBonusIfNeeded(tier: Tier) {
        guard !state.firstSubscriptionBonusGranted else { return }
        state.firstSubscriptionBonusGranted = true
        guard tier == .pro else { return }
        state.packBalances[IAPProductCatalog.coinBucket, default: 0] += IAPProductCatalog.proFirstSubscriptionBonusCoins
        persist()
    }

    private func grantMonthlyCoinsIfNeeded(tier: Tier, date: Date) {
        let amount: Int
        switch tier {
        case .free: return
        case .pro: amount = IAPProductCatalog.proMonthlyCoins
        }
        let key = monthlyGrantKey(tier: tier, date: date)
        guard !state.monthlyCoinGrantKeys.contains(key) else { return }
        state.monthlyCoinGrantKeys.insert(key)
        state.packBalances[IAPProductCatalog.coinBucket, default: 0] += amount
        persist()
    }

    private func monthlyGrantKey(tier: Tier, date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month], from: date)
        return "\(tier.rawValue)-\(components.year ?? 0)-\(components.month ?? 0)"
    }

    /// QA helper：读消耗品余额。
    public func packBalance(for bucket: String) async -> Int {
        state.packBalances[bucket] ?? 0
    }

    /// QA helper：消耗一次余额（图片/视频生成完后调用）。
    /// 返回是否成功扣减（余额不足返回 false）。
    @discardableResult
    public func consumePack(bucket: String, count: Int = 1) async -> Bool {
        let current = state.packBalances[bucket] ?? 0
        guard current >= count else { return false }
        state.packBalances[bucket] = current - count
        persist()
        return true
    }

    private nonisolated func kind(for product: Product) -> IAPProduct.Kind {
        switch product.type {
        case .autoRenewable: return .autoRenewable
        case .nonRenewable:  return .nonRenewing
        case .consumable:    return .consumable
        case .nonConsumable: return .consumable   // 我们没有非消耗品，但映射成 consumable 不影响
        default:             return .consumable
        }
    }
}

// MARK: - Tier ranking

private extension Tier {
    /// 用于比较哪个 tier 更高（free < plus < pro）。
    var rank: Int {
        switch self {
        case .free: return 0
        case .pro:  return 1
        }
    }
}

// MARK: - Purchase failure with a readable cause

/// Wraps whatever `product.purchase()` threw so the real reason reaches the
/// user instead of being flattened into `.verificationFailed`.
///
/// A thrown purchase almost never means "the receipt signature is bad" — it
/// means the sheet never got to open: purchases disabled by Screen Time, no
/// App Store / sandbox account signed in on the device, or no route to the
/// store. Those need three different fixes, so they must not share one string.
public struct IAPPurchaseFailure: LocalizedError {
    public let underlying: any Error
    /// Country code of the App Store the device is actually talking to, e.g.
    /// "USA" / "CHN". Decides whether a `productUnavailable` means "wrong
    /// region" or something else entirely, so it is shown alongside the reason.
    public let storefront: String?
    /// How many stale unfinished transactions had to be cleared right before
    /// this attempt. Non-zero means the store was in the state that blocks the
    /// purchase sheet entirely, and retrying now should work.
    public let sweptTransactions: Int

    public init(underlying: any Error, storefront: String? = nil, sweptTransactions: Int = 0) {
        self.underlying = underlying
        self.storefront = storefront
        self.sweptTransactions = sweptTransactions
    }

    public var errorDescription: String? {
        let reason = Self.describe(underlying)
        var context: [String] = []
        if let storefront { context.append("store: \(storefront)") }
        context.append("swept: \(sweptTransactions)")
        return "\(reason) [\(context.joined(separator: ", "))]"
    }

    static func describe(_ error: any Error) -> String {
        if let storeKitError = error as? StoreKitError {
            switch storeKitError {
            case .userCancelled:
                return "cancelled"
            case .networkError(let urlError):
                return "can't reach the App Store — \(urlError.localizedDescription)"
            case .systemError(let systemError):
                return "system error — \(systemError.localizedDescription)"
            case .notAvailableInStorefront:
                return "not sold in this App Store region"
            case .notEntitled:
                return "this Apple Account isn't entitled to buy it"
            case .unsupported:
                return "in-app purchases aren't supported on this device"
            case .unknown:
                return "StoreKit unknown error — usually no App Store / sandbox account signed in on this device"
            @unknown default:
                return "StoreKit error: \(storeKitError)"
            }
        }
        if let purchaseError = error as? Product.PurchaseError {
            switch purchaseError {
            case .purchaseNotAllowed:
                return "in-app purchases are turned off on this device (Screen Time > Content & Privacy > In-App Purchases)"
            case .productUnavailable:
                return "the App Store won't sell this product right now"
            case .ineligibleForOffer:
                return "not eligible for the intro offer"
            case .invalidOfferIdentifier, .invalidOfferPrice, .invalidOfferSignature, .missingOfferParameters:
                return "the promotional offer is misconfigured"
            case .invalidQuantity:
                return "invalid quantity"
            default:
                // Not @unknown default: the SDK carries cases beyond the ones
                // named above, and they all just need their raw value shown.
                return "purchase error: \(purchaseError)"
            }
        }
        return String(describing: error)
    }
}

// MARK: - Bridging StoreKit Transaction to VerifiedTransaction

private extension VerifiedTransaction {
    init(from txn: Transaction, jws: String) {
        let environment: StoreTransactionEnvironment
        switch txn.environment {
        case .xcode:
            environment = .xcode
        case .sandbox:
            environment = .sandbox
        case .production:
            environment = .production
        default:
            environment = .unknown
        }

        self.init(
            transactionId: txn.id,
            productId: txn.productID,
            originalTransactionId: txn.originalID,
            purchaseDate: txn.purchaseDate,
            expirationDate: txn.expirationDate,
            revocationDate: txn.revocationDate,
            jws: jws,
            environment: environment
        )
    }
}
