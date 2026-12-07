import XCTest
import ChatXCore
import ChatXNetworking
@testable import ChatXAppKit

final class DrawImageQuotaPolicyTests: XCTestCase {

    func test_monthly_standard_image_limits_match_subscription_policy() {
        XCTAssertEqual(DrawImageQuotaPolicy(tier: .free).monthlyLimit(for: .standard), 0)
        XCTAssertEqual(DrawImageQuotaPolicy(tier: .plus).monthlyLimit(for: .standard), 0)
        XCTAssertEqual(DrawImageQuotaPolicy(tier: .pro).monthlyLimit(for: .standard), 60)
    }

    func test_monthly_premium_image_limits_match_subscription_policy() {
        XCTAssertEqual(DrawImageQuotaPolicy(tier: .free).monthlyLimit(for: .hd), 0)
        XCTAssertEqual(DrawImageQuotaPolicy(tier: .plus).monthlyLimit(for: .hd), 0)
        XCTAssertEqual(DrawImageQuotaPolicy(tier: .pro).monthlyLimit(for: .hd), 60)
    }

    func test_cost_authorization_switches_to_coin_bucket_after_monthly_allowance() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var pro = DrawImageQuotaPolicy(tier: .pro)
        for index in 0..<30 {
            pro.recordGeneration(at: now.addingTimeInterval(TimeInterval(index)), quality: .standard)
        }
        for index in 30..<60 {
            pro.recordGeneration(at: now.addingTimeInterval(TimeInterval(index)), quality: .hd)
        }

        let proAuth = pro.costAuthorization(for: .hd, now: now)
        XCTAssertEqual(proAuth.tier, "pro")
        XCTAssertEqual(proAuth.creditBucket, "premium_image_coin")
    }

    func test_old_month_usage_does_not_reduce_current_month_allowance() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var policy = DrawImageQuotaPolicy(tier: .pro)
        policy.recordGeneration(at: now.addingTimeInterval(-40 * 24 * 60 * 60), quality: .standard)

        XCTAssertEqual(policy.remaining(for: .standard, now: now), 60)
    }
}
