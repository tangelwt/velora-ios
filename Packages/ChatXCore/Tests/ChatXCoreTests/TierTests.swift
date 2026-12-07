import XCTest
@testable import ChatXCore

final class TierTests: XCTestCase {

    // Plus was retired and merged into Pro (owner decision 2026-07-15);
    // Velora sells exactly one paid plan.
    func test_ordering() {
        XCTAssertLessThan(Tier.free, Tier.pro)
        XCTAssertGreaterThan(Tier.pro, Tier.free)
    }

    func test_legacy_plus_from_server_resolves_to_pro() {
        XCTAssertEqual(Tier.fromServer("plus"), .pro)
        XCTAssertEqual(Tier.fromServer("pro"), .pro)
        XCTAssertEqual(Tier.fromServer("PRO"), .pro)
        XCTAssertEqual(Tier.fromServer("anything else"), .free)
    }

    func test_property_6_tier_gate_via_rank() {
        // For all (tier, requiredTier), allowed iff tier.rank >= requiredTier.rank.
        for tier in Tier.allCases {
            for required in Tier.allCases {
                let allowed = tier.rank >= required.rank
                XCTAssertEqual(allowed, tier >= required, "tier=\(tier) required=\(required)")
            }
        }
    }

    func test_display_labels() {
        XCTAssertEqual(Tier.free.displayLabel(region: .cn),     "Velora Free")
        XCTAssertEqual(Tier.pro.displayLabel(region: .cn),      "Velora Pro")
        XCTAssertEqual(Tier.free.displayLabel(region: .global), "Velora Free")
        XCTAssertEqual(Tier.pro.displayLabel(region: .global),  "Velora Pro")
    }
}
