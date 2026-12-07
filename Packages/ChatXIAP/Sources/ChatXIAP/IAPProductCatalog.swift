import Foundation
import ChatXCore

/// IAP product identifiers, eligibility sets, and credit-grant rules.
///
/// **No region-specific literals live in this package.** All localized
/// titles, prices, badges and "per-month" hints have been moved to the app
/// target's `IAPLocalizedCatalog.swift`. Reason: SwiftPM packages do not
/// inherit `SWIFT_ACTIVE_COMPILATION_CONDITIONS` from the host Xcode project,
/// so a `#if REGION_CN` inside a package always picks the `#else` branch and
/// foreign-currency / foreign-language strings would leak into the CN binary.
/// Keeping the literals in the app target — which DOES see `REGION_CN` —
/// guarantees a clean CN build per Requirement 9.1, 9.3.
///
/// This package therefore only owns:
/// - product IDs (region-agnostic)
/// - eligibility logic (Property 23)
/// - coin-pack mapping
public enum IAPProductCatalog {

    // MARK: Subscription product IDs (auto-renewable)
    public static let proMonthly:  String = "velora.pro.monthly"
    public static let proYearly:   String = "velora.pro.yearly"

    // MARK: Consumable coin pack IDs (Requirement 8.5)
    public static let coinPackTiny:   String = "velora.pack.coin.tiny"
    public static let coinPackSmall:  String = "velora.pack.coin.small"
    public static let coinPackMedium: String = "velora.pack.coin.medium"
    public static let coinPackLarge:  String = "velora.pack.coin.large"
    public static let coinPackWhale:  String = "velora.pack.coin.whale"
    public static let coinPackLegend: String = "velora.pack.coin.legend"

    // MARK: Permanent unlock product IDs
    public static let outfitRoseAfterglow: String = "velora.outfit.rose_afterglow"
    public static let outfitVelvetNight:   String = "velora.outfit.velvet_night"
    public static let storyPackFirstDate:  String = "velora.story.first_date"

    // MARK: Coin costs
    public static let coinBucket = "coin"
    public static let standardImageCost = 30
    // Unified with standardImageCost (owner decision 2026-08-02): quality is
    // gated by tier/model choice (free -> flux-2-klein-9b, pro -> flux-2-pro),
    // not by charging more Energy for the same image. Was 80.
    public static let premiumImageCost = 30
    public static let video5sCost = 300
    public static let video10sCost = 600
    /// Billed per voice playback (one chat bubble).
    public static let extraTTSMessageCost = 10

    // MARK: Promotional benefits
    public static let welcomeCoinGrant = 30
    public static let newUserProTrialDays = 7
    public static let proFirstSubscriptionBonusCoins = 400
    public static let proMonthlyCoins = 600

    // MARK: Plan limits
    public static let freeDailyChatMin = 10
    public static let freeDailyChatMax = 15
    public static let freeDefaultCompanionLimit = 1
    public static let proTTSMessages = 240
    public static let proMonthlyStandardImages = 60
    /// Pro one-pool image quota (owner 2026-07-17): any quality, one number.
    public static let proMonthlyImages = 60
    public static let proMonthlyPremiumImages = 60

    // MARK: Eligibility set (Property 23)
    public static let anySubscription: Set<String> = [
        proMonthly, proYearly
    ]

    // MARK: Display info (region-neutral struct; the app target fills in the literals)

    public struct DisplayInfo: Sendable, Equatable {
        public let id: String
        public let title: String
        public let displayPrice: String
        public let strikethroughPrice: String?
        public let badge: String?

        public init(id: String, title: String, displayPrice: String,
                    strikethroughPrice: String? = nil, badge: String? = nil) {
            self.id = id
            self.title = title
            self.displayPrice = displayPrice
            self.strikethroughPrice = strikethroughPrice
            self.badge = badge
        }
    }

    // MARK: Credit grants (Requirement 8.5.1)

    public struct CreditGrant: Sendable, Equatable {
        public let bucket: String
        public let count: Int
        public init(bucket: String, count: Int) {
            self.bucket = bucket
            self.count = count
        }
    }

    public static func creditGrant(for productId: String) -> CreditGrant? {
        switch productId {
        case coinPackTiny:   return .init(bucket: coinBucket, count: 100)
        case coinPackSmall:  return .init(bucket: coinBucket, count: 500)
        case coinPackMedium: return .init(bucket: coinBucket, count: 1_200)
        case coinPackLarge:  return .init(bucket: coinBucket, count: 3_000)
        case coinPackWhale:  return .init(bucket: coinBucket, count: 8_000)
        case coinPackLegend: return .init(bucket: coinBucket, count: 16_000)
        default: return nil
        }
    }
}
