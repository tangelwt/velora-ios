import XCTest
import ChatXCore
@testable import ChatXIAP

final class EntitlementPolicyTests: XCTestCase {

    func test_free_chat_allows_until_hard_daily_limit() {
        let policy = EntitlementPolicy(entitlements: .free)

        XCTAssertEqual(policy.chatDecision(dailyMessagesUsed: 14), .allowed)
        XCTAssertEqual(
            policy.chatDecision(dailyMessagesUsed: 15),
            .requiresUpgrade(requiredTier: .pro, reason: .dailyChatLimit)
        )
    }

    func test_companion_limits_match_subscription_tiers() {
        XCTAssertEqual(EntitlementPolicy(entitlements: .free).companionLimit, .limited(1))
        XCTAssertEqual(EntitlementPolicy(entitlements: Entitlements(tier: .pro)).companionLimit, .unlimited)
    }

    func test_memory_retention_matches_subscription_tiers() {
        XCTAssertEqual(EntitlementPolicy(entitlements: .free).memoryRetention, .none)
        XCTAssertEqual(EntitlementPolicy(entitlements: Entitlements(tier: .pro)).memoryRetention, .unlimited)
    }

    func test_tts_uses_monthly_allowance_before_coin_overage() {
        let pro = EntitlementPolicy(entitlements: Entitlements(tier: .pro))

        XCTAssertEqual(pro.ttsDecision(messagesUsedThisMonth: 239), .allowed)
        XCTAssertEqual(pro.ttsDecision(messagesUsedThisMonth: 240), .requiresCoins(10))
    }

    /// Free tier (including a lapsed Pro subscriber) has a 0 included
    /// allowance, so it pays coins from the first message rather than being
    /// hard-blocked — a coin balance was already paid for and must stay
    /// spendable regardless of subscription status (owner decision 2026-07-31).
    func test_tts_charges_coins_immediately_on_free_tier_instead_of_blocking() {
        let free = EntitlementPolicy(entitlements: .free)

        XCTAssertEqual(free.ttsDecision(messagesUsedThisMonth: 0), .requiresCoins(10))
    }

    func test_image_and_video_coin_costs_are_centralized() {
        let policy = EntitlementPolicy(entitlements: Entitlements(tier: .pro))

        XCTAssertEqual(policy.coinCost(for: .standardImage), 30)
        XCTAssertEqual(policy.coinCost(for: .premiumImage), 30)
        XCTAssertEqual(policy.coinCost(for: .video5Seconds), 300)
        XCTAssertEqual(policy.coinCost(for: .video10Seconds), 600)
        XCTAssertEqual(policy.coinCost(for: .extraTTSMessage), 10)
    }

    func test_standard_image_allowance_matches_subscription_tiers() {
        let free = EntitlementPolicy(entitlements: .free)
        let pro = EntitlementPolicy(entitlements: Entitlements(tier: .pro))

        XCTAssertEqual(free.imageAllowance, .init(standardMonthly: 0, premiumMonthly: 0))
        XCTAssertEqual(pro.imageAllowance, .init(standardMonthly: 60, premiumMonthly: 60))
    }

    func test_standard_images_use_monthly_allowance_before_coin_overage() {
        let pro = EntitlementPolicy(entitlements: Entitlements(tier: .pro))

        XCTAssertEqual(pro.imageDecision(quality: .standard, imagesUsedThisMonth: 59), .allowed)
        XCTAssertEqual(pro.imageDecision(quality: .standard, imagesUsedThisMonth: 60), .requiresCoins(30))
    }

    func test_premium_images_are_pro_only_with_monthly_allowance_then_coin_overage() {
        let pro = EntitlementPolicy(entitlements: Entitlements(tier: .pro))

        XCTAssertEqual(pro.imageDecision(quality: .premium, imagesUsedThisMonth: 59), .allowed)
        XCTAssertEqual(pro.imageDecision(quality: .premium, imagesUsedThisMonth: 60), .requiresCoins(30))
    }

    /// Same reasoning as the TTS case above: free tier's premium allowance is
    /// 0, so it pays coins immediately instead of hitting a hard Pro paywall.
    func test_premium_images_charge_coins_immediately_on_free_tier_instead_of_blocking() {
        let free = EntitlementPolicy(entitlements: .free)

        XCTAssertEqual(free.imageDecision(quality: .premium, imagesUsedThisMonth: 0), .requiresCoins(30))
    }

    func test_video_access_requires_paid_tier_and_pro_for_ten_seconds() {
        let free = EntitlementPolicy(entitlements: .free)
        let pro = EntitlementPolicy(entitlements: Entitlements(tier: .pro))

        XCTAssertEqual(
            free.videoDecision(durationSeconds: 5),
            .requiresUpgrade(requiredTier: .pro, reason: .videoRequiresPaidTier)
        )
        XCTAssertEqual(pro.videoDecision(durationSeconds: 5), .requiresCoins(300))
        XCTAssertEqual(pro.videoDecision(durationSeconds: 10), .requiresCoins(600))
    }

    func test_catalog_matches_velora_pricing_policy_contract() throws {
        let contract = try VeloraPricingContract.load()

        XCTAssertEqual(IAPProductCatalog.welcomeCoinGrant, contract.promotionalBenefits.welcomeCoins)
        XCTAssertEqual(IAPProductCatalog.newUserProTrialDays, contract.promotionalBenefits.newUserProTrialDays)
        XCTAssertEqual(IAPProductCatalog.proFirstSubscriptionBonusCoins, contract.promotionalBenefits.proFirstSubscriptionBonusCoins)
        XCTAssertEqual(IAPProductCatalog.proMonthlyCoins, contract.promotionalBenefits.proMonthlyCoins)

        XCTAssertEqual(IAPProductCatalog.freeDailyChatMin, contract.planLimits.free.dailyChatMin)
        XCTAssertEqual(IAPProductCatalog.freeDailyChatMax, contract.planLimits.free.dailyChatMax)
        XCTAssertEqual(IAPProductCatalog.freeDefaultCompanionLimit, contract.planLimits.free.companionLimit)
        XCTAssertEqual(IAPProductCatalog.proTTSMessages, contract.planLimits.pro.ttsMessages)
        XCTAssertEqual(IAPProductCatalog.proMonthlyStandardImages, contract.planLimits.pro.standardImages)
        XCTAssertEqual(IAPProductCatalog.proMonthlyPremiumImages, contract.planLimits.pro.premiumImages)

        XCTAssertEqual(IAPProductCatalog.standardImageCost, contract.coinCosts.standardImage)
        XCTAssertEqual(IAPProductCatalog.premiumImageCost, contract.coinCosts.premiumImage)
        XCTAssertEqual(IAPProductCatalog.video5sCost, contract.coinCosts.video5s)
        XCTAssertEqual(IAPProductCatalog.video10sCost, contract.coinCosts.video10s)
        XCTAssertEqual(IAPProductCatalog.extraTTSMessageCost, contract.coinCosts.extraTTSMessage)

        XCTAssertEqual(IAPProductCatalog.creditGrant(for: IAPProductCatalog.coinPackTiny)?.count, contract.coinPacks.tiny.coins)
        XCTAssertEqual(IAPProductCatalog.creditGrant(for: IAPProductCatalog.coinPackSmall)?.count, contract.coinPacks.small.coins)
        XCTAssertEqual(IAPProductCatalog.creditGrant(for: IAPProductCatalog.coinPackMedium)?.count, contract.coinPacks.medium.coins)
        XCTAssertEqual(IAPProductCatalog.creditGrant(for: IAPProductCatalog.coinPackLarge)?.count, contract.coinPacks.large.coins)
        XCTAssertEqual(IAPProductCatalog.creditGrant(for: IAPProductCatalog.coinPackWhale)?.count, contract.coinPacks.whale.coins)
        XCTAssertEqual(IAPProductCatalog.creditGrant(for: IAPProductCatalog.coinPackLegend)?.count, contract.coinPacks.legend.coins)
    }
}

private struct VeloraPricingContract: Decodable {
    struct PromotionalBenefits: Decodable {
        let welcomeCoins: Int
        let newUserProTrialDays: Int
        let proFirstSubscriptionBonusCoins: Int
        let proMonthlyCoins: Int
    }

    struct PlanLimits: Decodable {
        struct Free: Decodable {
            let dailyChatMin: Int
            let dailyChatMax: Int
            let companionLimit: Int
        }

        struct Paid: Decodable {
            let ttsMessages: Int
            let companionLimit: Int?
            let memoryDays: Int?
            let standardImages: Int
            let premiumImages: Int
        }

        let free: Free
        let pro: Paid
    }

    struct CoinCosts: Decodable {
        let standardImage: Int
        let premiumImage: Int
        let video5s: Int
        let video10s: Int
        let extraTTSMessage: Int
    }

    struct CoinPacks: Decodable {
        struct Pack: Decodable {
            let coins: Int
            let priceUSD: String
        }

        let tiny: Pack
        let small: Pack
        let medium: Pack
        let large: Pack
        let whale: Pack
        let legend: Pack
    }

    let promotionalBenefits: PromotionalBenefits
    let planLimits: PlanLimits
    let coinCosts: CoinCosts
    let coinPacks: CoinPacks

    static func load(file: StaticString = #filePath) throws -> Self {
        var directory = URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = directory.appendingPathComponent("VeloraPricingPolicy.json")
            if FileManager.default.fileExists(atPath: candidate.path) {
                let data = try Data(contentsOf: candidate)
                return try JSONDecoder().decode(Self.self, from: data)
            }
            directory.deleteLastPathComponent()
        }
        throw NSError(domain: "VeloraPricingContract", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "VeloraPricingPolicy.json was not found in package ancestors."
        ])
    }
}
