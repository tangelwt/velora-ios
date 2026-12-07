import XCTest
@testable import ChatXIAP

final class FirstPurchaseEligibilityTests: XCTestCase {

    // Property 23: For all Transaction.all histories H, isFirstPurchaseEligible(H) == true
    // iff no t ∈ H has t.productID ∈ {pro_monthly, pro_yearly}.

    func test_empty_history_eligible() {
        XCTAssertTrue(FirstPurchaseEligibility.isEligible(productIds: []))
    }

    func test_only_consumable_history_eligible() {
        XCTAssertTrue(FirstPurchaseEligibility.isEligible(productIds: [
            IAPProductCatalog.coinPackTiny,
            IAPProductCatalog.coinPackWhale
        ]))
    }

    func test_subscription_history_not_eligible() {
        for id in IAPProductCatalog.anySubscription {
            XCTAssertFalse(
                FirstPurchaseEligibility.isEligible(productIds: [id]),
                "should be ineligible after \(id)"
            )
        }
    }

    func test_property_23_random_histories() {
        // Build random histories from the universe of product IDs and verify the predicate.
        let allProducts = [
            IAPProductCatalog.proMonthly, IAPProductCatalog.proYearly,
            IAPProductCatalog.coinPackTiny, IAPProductCatalog.coinPackLarge,
            IAPProductCatalog.coinPackWhale
        ]
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<100 {
            let length = Int.random(in: 0...8, using: &rng)
            let history = (0..<length).map { _ in allProducts.randomElement(using: &rng)! }
            let predicted = !history.contains(where: { IAPProductCatalog.anySubscription.contains($0) })
            XCTAssertEqual(FirstPurchaseEligibility.isEligible(productIds: history), predicted)
        }
    }
}
