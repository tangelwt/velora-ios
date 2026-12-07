import XCTest
@testable import ChatXIAP

final class CreditGrantTests: XCTestCase {

    func test_pack_grants_match_requirements_8_5() {
        // Requirement 8.5.1 — exact (label, grant count) pairs.
        let cases: [(String, String, Int)] = [
            (IAPProductCatalog.coinPackTiny,    "coin", 100),
            (IAPProductCatalog.coinPackSmall,   "coin", 500),
            (IAPProductCatalog.coinPackMedium,  "coin", 1_200),
            (IAPProductCatalog.coinPackLarge,   "coin", 3_000),
            (IAPProductCatalog.coinPackWhale,   "coin", 8_000),
            (IAPProductCatalog.coinPackLegend,  "coin", 16_000)
        ]
        for (id, bucket, count) in cases {
            let grant = IAPProductCatalog.creditGrant(for: id)
            XCTAssertEqual(grant?.bucket, bucket, "bucket mismatch for \(id)")
            XCTAssertEqual(grant?.count, count, "count mismatch for \(id)")
        }
    }

    func test_coin_costs_match_velora_pricing_matrix() {
        XCTAssertEqual(IAPProductCatalog.standardImageCost, 30)
        XCTAssertEqual(IAPProductCatalog.premiumImageCost, 30)
        XCTAssertEqual(IAPProductCatalog.video5sCost, 300)
        XCTAssertEqual(IAPProductCatalog.video10sCost, 600)
        XCTAssertEqual(IAPProductCatalog.extraTTSMessageCost, 10)
    }

    func test_unknown_product_yields_no_grant() {
        XCTAssertNil(IAPProductCatalog.creditGrant(for: "nope.unknown"))
        XCTAssertNil(IAPProductCatalog.creditGrant(for: IAPProductCatalog.proMonthly))
    }
}
