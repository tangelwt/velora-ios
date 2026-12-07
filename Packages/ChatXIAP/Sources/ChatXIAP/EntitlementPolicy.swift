import Foundation
import ChatXCore

public enum FeatureLimit: Sendable, Equatable {
    case limited(Int)
    case unlimited
}

public enum MemoryRetention: Sendable, Equatable {
    case none
    case days(Int)
    case unlimited
}

public struct ImageAllowance: Sendable, Equatable {
    public let standardMonthly: Int
    public let premiumMonthly: Int

    public init(standardMonthly: Int, premiumMonthly: Int) {
        self.standardMonthly = standardMonthly
        self.premiumMonthly = premiumMonthly
    }
}

public enum PolicyReason: Sendable, Equatable {
    case dailyChatLimit
    case companionLimit
    case videoRequiresPaidTier
    case videoTenSecondsRequiresPro
}

public enum PolicyDecision: Sendable, Equatable {
    case allowed
    case requiresCoins(Int)
    case requiresUpgrade(requiredTier: Tier, reason: PolicyReason)
}

public enum CoinCostFeature: Sendable, Equatable {
    case standardImage
    case premiumImage
    case video5Seconds
    case video10Seconds
    case extraTTSMessage
}

public enum ImageQualityTier: Sendable, Equatable {
    case standard
    case premium
}

public struct EntitlementPolicy: Sendable, Equatable {
    public let entitlements: Entitlements

    public init(entitlements: Entitlements) {
        self.entitlements = entitlements
    }

    public var tier: Tier {
        entitlements.tier
    }

    public var companionLimit: FeatureLimit {
        switch tier {
        case .free:
            return .limited(IAPProductCatalog.freeDefaultCompanionLimit)
        case .pro:
            return .unlimited
        }
    }

    public var memoryRetention: MemoryRetention {
        switch tier {
        case .free:
            return .none
        case .pro:
            return .unlimited
        }
    }

    public var includedTTSMessages: Int {
        switch tier {
        case .free:
            return 0
        case .pro:
            return IAPProductCatalog.proTTSMessages
        }
    }

    public var imageAllowance: ImageAllowance {
        switch tier {
        case .free:
            return ImageAllowance(standardMonthly: 0, premiumMonthly: 0)
        case .pro:
            // One pool (owner 2026-07-17): 60 images/month, any quality —
            // HD is the Pro default; both fields expose the same pool.
            return ImageAllowance(
                standardMonthly: IAPProductCatalog.proMonthlyImages,
                premiumMonthly: IAPProductCatalog.proMonthlyImages
            )
        }
    }

    public func chatDecision(dailyMessagesUsed: Int) -> PolicyDecision {
        guard tier == .free else { return .allowed }
        return dailyMessagesUsed < IAPProductCatalog.freeDailyChatMax
            ? .allowed
            : .requiresUpgrade(requiredTier: .pro, reason: .dailyChatLimit)
    }

    public func companionDecision(currentCompanionCount: Int) -> PolicyDecision {
        switch companionLimit {
        case .unlimited:
            return .allowed
        case .limited(let limit):
            return currentCompanionCount < limit
                ? .allowed
                : .requiresUpgrade(requiredTier: .pro, reason: .companionLimit)
        }
    }

    /// Free/expired-Pro tier has an `includedTTSMessages` of 0 (see above), so
    /// this naturally falls through to `.requiresCoins` for them too — same
    /// pattern `imageDecision(.standard)` already used. A lapsed subscriber's
    /// coin balance is currency they already paid real money for; it must stay
    /// spendable after Pro lapses, not get frozen behind a paywall (owner
    /// decision 2026-07-31). Running out of coins still surfaces the paywall,
    /// via `confirmServerCharge`'s insufficient-balance check downstream.
    public func ttsDecision(messagesUsedThisMonth: Int) -> PolicyDecision {
        messagesUsedThisMonth < includedTTSMessages
            ? .allowed
            : .requiresCoins(coinCost(for: .extraTTSMessage))
    }

    /// Pro draws any quality from ONE monthly pool (pass the combined count).
    /// Free/expired-Pro has a monthly allowance of 0 for both qualities, so
    /// both cases fall through to `.requiresCoins` — coins already paid for
    /// stay spendable regardless of tier (owner decision 2026-07-31, see
    /// `ttsDecision`).
    public func imageDecision(quality: ImageQualityTier, imagesUsedThisMonth: Int) -> PolicyDecision {
        switch quality {
        case .standard:
            return imagesUsedThisMonth < imageAllowance.standardMonthly
                ? .allowed
                : .requiresCoins(coinCost(for: .standardImage))
        case .premium:
            return imagesUsedThisMonth < imageAllowance.premiumMonthly
                ? .allowed
                : .requiresCoins(coinCost(for: .premiumImage))
        }
    }

    public func videoDecision(durationSeconds: Int) -> PolicyDecision {
        if tier != .pro {
            return .requiresUpgrade(requiredTier: .pro, reason: .videoRequiresPaidTier)
        }

        return .requiresCoins(durationSeconds > 5 ? coinCost(for: .video10Seconds) : coinCost(for: .video5Seconds))
    }

    public func coinCost(for feature: CoinCostFeature) -> Int {
        switch feature {
        case .standardImage:
            return IAPProductCatalog.standardImageCost
        case .premiumImage:
            return IAPProductCatalog.premiumImageCost
        case .video5Seconds:
            return IAPProductCatalog.video5sCost
        case .video10Seconds:
            return IAPProductCatalog.video10sCost
        case .extraTTSMessage:
            return IAPProductCatalog.extraTTSMessageCost
        }
    }
}
