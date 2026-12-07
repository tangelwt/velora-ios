import Foundation
import ChatXIAP

/// Region-specific display data for the paywall.
///
/// **Why this lives in the app target, not in ChatXIAP.**
/// SwiftPM packages do NOT inherit the host project's
/// `SWIFT_ACTIVE_COMPILATION_CONDITIONS`, so a `#if REGION_CN` placed inside a
/// package always evaluates the `#else` branch — meaning USD/English literals
/// would be linked into the CN-Release binary even though we tell the compiler
/// to exclude them. The app target *does* see `REGION_CN`, so the `strings(1)`
/// audit on the CN .ipa stays clean per Requirements 9.1, 9.3.
///
/// Phase 1.4 will swap these placeholders for live `Product.displayPrice`
/// values returned by StoreKit 2; until then, these literals power the mock
/// paywall and onboarding upsell screens.
enum IAPLocalizedCatalog {

    /// Auto-renewable subscriptions to surface in the paywall picker.
    ///
    /// Velora has one paid subscription tier: Pro.
    static var subscriptions: [IAPProductCatalog.DisplayInfo] {
        #if REGION_CN
        return [
            .init(id: IAPProductCatalog.proMonthly,  title: "Pro 月卡",  displayPrice: "¥38"),
            .init(id: IAPProductCatalog.proYearly,   title: "Pro 年卡",  displayPrice: "¥368",
                  strikethroughPrice: "¥456", badge: "限时 8 折")
        ]
        #else
        return [
            .init(id: IAPProductCatalog.proMonthly,  title: "Velora Pro monthly",  displayPrice: "$14.99"),
            .init(id: IAPProductCatalog.proYearly,   title: "Velora Pro yearly",   displayPrice: "$119.99",
                  strikethroughPrice: "$179.88", badge: "Best value")
        ]
        #endif
    }

    /// Consumable packs (Requirement 8.5).
    static var packs: [IAPProductCatalog.DisplayInfo] {
        #if REGION_CN
        return [
            .init(id: IAPProductCatalog.coinPackTiny,   title: "能量小瓶 · 100",     displayPrice: "¥12"),
            .init(id: IAPProductCatalog.coinPackSmall,  title: "能量中瓶 · 500",     displayPrice: "¥45"),
            .init(id: IAPProductCatalog.coinPackMedium, title: "能量大瓶 · 1,200",   displayPrice: "¥88"),
            .init(id: IAPProductCatalog.coinPackLarge,  title: "能量豪华瓶 · 3,000", displayPrice: "¥188"),
            .init(id: IAPProductCatalog.coinPackWhale,  title: "能量超级瓶 · 8,000", displayPrice: "¥398"),
            .init(id: IAPProductCatalog.coinPackLegend, title: "能量传说瓶 · 16,000", displayPrice: "¥698")
        ]
        #else
        return [
            .init(id: IAPProductCatalog.coinPackTiny,   title: "Energy Spark · 100", displayPrice: "$1.49"),
            .init(id: IAPProductCatalog.coinPackSmall,  title: "Energy Cell · 500", displayPrice: "$5.99"),
            .init(id: IAPProductCatalog.coinPackMedium, title: "Energy Core · 1,200", displayPrice: "$11.99"),
            .init(id: IAPProductCatalog.coinPackLarge,  title: "Energy Reactor · 3,000", displayPrice: "$24.99"),
            .init(id: IAPProductCatalog.coinPackWhale,  title: "Energy Surge · 8,000", displayPrice: "$54.99"),
            .init(id: IAPProductCatalog.coinPackLegend, title: "Energy Nova · 16,000", displayPrice: "$99.99")
        ]
        #endif
    }

    /// Permanent unlocks: outfits and story packs.
    static var permanentUnlocks: [IAPProductCatalog.DisplayInfo] {
        []
    }

    /// "Average per-month" hint shown beneath yearly products on the paywall picker.
    static func perMonthHint(for productId: String) -> String? {
        #if REGION_CN
        switch productId {
        case IAPProductCatalog.proYearly:  return "平均 ¥30.7/月"
        default:                           return nil
        }
        #else
        switch productId {
        case IAPProductCatalog.proYearly:  return "≈ $10.00/month"
        default:                           return nil
        }
        #endif
    }

    /// Pre-built `MockIAPService` catalog so the paywall mock can list products
    /// without each call site re-passing the four properties.
    static var mockCatalog: MockIAPService.LocalizedCatalog {
        .init(
            subscriptions: subscriptions,
            packs: packs,
            permanentUnlocks: permanentUnlocks
        )
    }
}
