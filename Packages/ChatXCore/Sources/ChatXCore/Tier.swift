import Foundation

/// The user's current entitlement tier.
///
/// Single-tier model (owner decision 2026-07-15): Velora sells exactly one
/// paid plan, Pro. The retired `plus` case is gone — it survived only in the
/// display layer, which mapped it to "Pro" while every permission check
/// demanded a strict `.pro`, so a legacy-Plus account showed "Pro Plan" on the
/// profile screen and was refused by voice/chat at the same time.
///
/// Derived from StoreKit 2 transactions and consumable IAP balances (Requirement 8.1).
/// The Gateway is always the authoritative source; the App's local `Tier` is a cache
/// that is reconciled on every `Transaction.updates` event.
public enum Tier: String, Sendable, Codable, Comparable, CaseIterable {
    case free
    case pro

    public var rank: Int {
        switch self {
        case .free: return 0
        case .pro:  return 1
        }
    }

    public static func < (lhs: Tier, rhs: Tier) -> Bool {
        lhs.rank < rhs.rank
    }

    /// Maps a server-supplied tier string onto the current model. Legacy
    /// accounts still carrying `"plus"` resolve to `.pro`, since Plus was
    /// merged into Pro rather than discontinued — anything unrecognised is
    /// treated as no entitlement.
    public static func fromServer(_ raw: String) -> Tier {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "pro", "plus": return .pro
        default:            return .free
        }
    }

    /// User-facing tier label per region (Requirement 7.1.3 vocabulary).
    public func displayLabel(region: Region) -> String {
        switch (self, region) {
        case (.free, .cn): return "Velora Free"
        case (.pro,  .cn): return "Velora Pro"
        case (.free, .global): return "Velora Free"
        case (.pro,  .global): return "Velora Pro"
        }
    }
}
