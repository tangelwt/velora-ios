import Foundation
import ChatXCore

public enum StoreTransactionEnvironment: String, Sendable, Equatable {
    case xcode
    case sandbox
    case production
    case unknown
}

/// Verified StoreKit transaction surface used by the App (Design §6.1).
public struct VerifiedTransaction: Sendable, Equatable {
    public let transactionId: UInt64
    public let productId: String
    public let originalTransactionId: UInt64
    public let purchaseDate: Date
    public let expirationDate: Date?
    public let revocationDate: Date?
    public let jws: String                   // for Gateway verification
    public let environment: StoreTransactionEnvironment

    public init(
        transactionId: UInt64 = 0,
        productId: String,
        originalTransactionId: UInt64,
        purchaseDate: Date,
        expirationDate: Date? = nil,
        revocationDate: Date? = nil,
        jws: String,
        environment: StoreTransactionEnvironment = .unknown
    ) {
        self.transactionId = transactionId
        self.productId = productId
        self.originalTransactionId = originalTransactionId
        self.purchaseDate = purchaseDate
        self.expirationDate = expirationDate
        self.revocationDate = revocationDate
        self.jws = jws
        self.environment = environment
    }
}

public enum PurchaseResult: Sendable {
    case success(VerifiedTransaction)
    case userCancelled
    case pending
    case verificationFailed
    /// StoreKit returned no product for this id. Distinct from
    /// `verificationFailed`, which used to absorb this case and reported a
    /// receipt problem when the real cause is that the product does not exist
    /// in App Store Connect yet, or the device has no store connection.
    case productUnavailable
}

public protocol IAPService: Sendable {

    /// Start background transaction listening. Called once the age gate
    /// and third-party AI consent have passed — no billing listener runs
    /// before that. Idempotent.
    func start() async

    func products() async throws -> [IAPProduct]

    /// Initiate a purchase. Cancel by user does not throw; failed verification returns
    /// `.verificationFailed` so callers can log without grant (Requirement 14.5.3).
    func purchase(productId: String) async throws -> PurchaseResult

    /// Restore purchases via `AppStore.sync()` (Requirement 7.2.3).
    func restore() async throws

    /// Current entitlements derived from local transaction history. Always treat
    /// the Gateway as authoritative when in doubt.
    func entitlements() async -> Entitlements

    /// Stream of verified transactions (subscription renewals, refunds, revocations).
    var transactionUpdates: AsyncStream<VerifiedTransaction> { get }

    /// Transactions that still need server verification (including unfinished consumables).
    func currentTransactions() async -> [VerifiedTransaction]

    /// Finish only after the Gateway has accepted and persisted the signed transaction.
    func finish(transactionId: UInt64) async

    /// True iff the user has never purchased any subscription product (Requirement 8.4.2).
    func isFirstPurchaseEligible() async -> Bool

    /// Apply one-time new-user benefits, currently welcome Energy only.
    func activateNewUserBenefits(now: Date) async

    /// 读消耗品余额。bucket 来自 IAPProductCatalog.creditGrant 的 bucket（如 "coin"）。
    func packBalance(for bucket: String) async -> Int

    /// 扣减消耗品余额。返回 true = 扣减成功，false = 余额不足未扣。
    @discardableResult
    func consumePack(bucket: String, count: Int) async -> Bool
}

public struct IAPProduct: Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let displayPrice: String           // localized via StoreKit
    /// Numeric StoreKit price (same currency for all products in a
    /// storefront), for honest derived figures like yearly-vs-monthly
    /// savings. Nil for mocks that only carry display strings.
    public let price: Decimal?
    public let introductoryDisplayPrice: String?
    /// Free-trial length of the product's introductory offer, e.g. "7 days",
    /// present only when StoreKit reports this Apple Account eligible for
    /// that offer. Read at runtime so the paywall's renewal-terms copy
    /// cannot drift out of sync with the offer actually available to the
    /// user (Apple rejects a screen that misstates the trial).
    public let introductoryTrialPeriod: String?
    public let kind: Kind

    public enum Kind: String, Sendable {
        case autoRenewable
        case nonRenewing
        case consumable
    }

    public init(
        id: String,
        displayName: String,
        displayPrice: String,
        price: Decimal? = nil,
        introductoryDisplayPrice: String? = nil,
        introductoryTrialPeriod: String? = nil,
        kind: Kind
    ) {
        self.id = id
        self.displayName = displayName
        self.displayPrice = displayPrice
        self.price = price
        self.introductoryDisplayPrice = introductoryDisplayPrice
        self.introductoryTrialPeriod = introductoryTrialPeriod
        self.kind = kind
    }
}

public extension IAPService {
    /// Default no-op for mocks/previews; the live service overrides it.
    func start() async {}
}
