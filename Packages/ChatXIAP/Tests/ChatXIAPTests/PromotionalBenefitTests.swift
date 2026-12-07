import XCTest
import ChatXCore
@testable import ChatXIAP

final class PromotionalBenefitTests: XCTestCase {

    func test_promotional_constants_match_velora_matrix() {
        XCTAssertEqual(IAPProductCatalog.welcomeCoinGrant, 30)
        XCTAssertEqual(IAPProductCatalog.newUserProTrialDays, 7)
        XCTAssertEqual(IAPProductCatalog.proFirstSubscriptionBonusCoins, 400)
        XCTAssertEqual(IAPProductCatalog.proMonthlyCoins, 600)
        XCTAssertEqual(IAPProductCatalog.proTTSMessages, 240)
    }

    func test_new_user_benefits_grant_welcome_coins_and_pro_trial_once() async {
        let service = MockIAPService(catalog: Self.catalog)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        await service.activateNewUserBenefits(now: now)
        await service.activateNewUserBenefits(now: now)

        let coins = await service.packBalance(for: IAPProductCatalog.coinBucket)
        let entitlements = await service.entitlements()

        XCTAssertEqual(coins, IAPProductCatalog.welcomeCoinGrant)
        // Single-tier model (2026-07-16): the new-user trial grants the merged
        // Pro tier — the tier actually sold — not the retired Plus tier.
        XCTAssertEqual(entitlements.tier, .pro)
        XCTAssertEqual(entitlements.plusTrialExpiresAt, now.addingTimeInterval(7 * 24 * 60 * 60))
    }

    func test_coin_pack_purchase_does_not_grant_first_subscription_bonus() async throws {
        let service = MockIAPService(catalog: Self.catalog)
        await service.activateNewUserBenefits(now: Date(timeIntervalSince1970: 1_800_000_000))

        _ = try await service.purchase(productId: IAPProductCatalog.coinPackTiny)
        _ = try await service.purchase(productId: IAPProductCatalog.coinPackSmall)

        let coins = await service.packBalance(for: IAPProductCatalog.coinBucket)
        XCTAssertEqual(coins, 30 + 100 + 500)
    }

    func test_pro_first_subscription_grants_larger_one_time_bonus_and_monthly_coins_once() async throws {
        let service = MockIAPService(catalog: Self.catalog)

        _ = try await service.purchase(productId: IAPProductCatalog.proMonthly)
        _ = try await service.purchase(productId: IAPProductCatalog.proMonthly)

        let coins = await service.packBalance(for: IAPProductCatalog.coinBucket)
        XCTAssertEqual(coins, IAPProductCatalog.proFirstSubscriptionBonusCoins + IAPProductCatalog.proMonthlyCoins)
    }

    private static let catalog = MockIAPService.LocalizedCatalog(
        subscriptions: [],
        packs: []
    )
}
