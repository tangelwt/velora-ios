import Foundation
import ChatXCore

/// What the user is entitled to right now.
public struct Entitlements: Sendable, Equatable {

    public let tier: Tier
    public let activeSubscriptionId: String?
    public let firstPurchaseUsed: Bool       // Requirement 8.4.4
    public let plusFirstMonthExpiresAt: Date?
    public let plusTrialExpiresAt: Date?
    public let renewalDate: Date?

    public init(
        tier: Tier,
        activeSubscriptionId: String? = nil,
        firstPurchaseUsed: Bool = false,
        plusFirstMonthExpiresAt: Date? = nil,
        plusTrialExpiresAt: Date? = nil,
        renewalDate: Date? = nil
    ) {
        self.tier = tier
        self.activeSubscriptionId = activeSubscriptionId
        self.firstPurchaseUsed = firstPurchaseUsed
        self.plusFirstMonthExpiresAt = plusFirstMonthExpiresAt
        self.plusTrialExpiresAt = plusTrialExpiresAt
        self.renewalDate = renewalDate
    }

    public static let free = Entitlements(tier: .free)
}
