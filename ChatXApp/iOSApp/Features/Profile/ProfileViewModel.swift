import Foundation
import Observation
import ChatXCore
import ChatXIAP

/// View-model for the Profile screen. Phase 1 pulls everything from in-memory mocks;
/// Phase 1.4 wires real `IAPService.entitlements()` and `GET /v1/quota` from the Gateway.
@MainActor
@Observable
final class ProfileViewModel {

    // MARK: User
    var displayName: String = "Velora Guest"
    var avatarSeed: String = "default"

    // MARK: Subscription
    private let entitlements: AppEntitlements
    var tier: Tier { entitlements.tier }
    var renewalDate: Date? = nil
    var autoRenewing: Bool = false

    init(entitlements: AppEntitlements = .shared) {
        self.entitlements = entitlements
    }

    // MARK: Quotas (today / month) — mock values that look realistic
    struct QuotaRow: Identifiable, Hashable {
        let id: String
        let title: String
        let used: Int
        let limit: Int          // -1 means unlimited
        let resetWindow: String // "今日" / "本月"
        var isUnlimited: Bool { limit < 0 }
        var remaining: Int { isUnlimited ? Int.max : max(0, limit - used) }
    }

    var quotas: [QuotaRow] = [
        QuotaRow(id: "chat",      title: "Companion chat", used: 3,  limit: 5,   resetWindow: "Today"),
        QuotaRow(id: "image_std", title: "Private photos", used: 0,  limit: 1,   resetWindow: "Today"),
        QuotaRow(id: "video",     title: "Private clips", used: 0,  limit: 0,   resetWindow: "Today"),
        QuotaRow(id: "companion", title: "Voice moments", used: 1, limit: 3, resetWindow: "Today")
    ]

    // MARK: Pack balances (mock)
    struct PackBalance: Identifiable, Hashable {
        let id: String
        let title: String
        let count: Int
    }

    var packBalances: [PackBalance] = []

    /// Computed display: are there any pack credits?
    var hasPackBalance: Bool { !packBalances.isEmpty }

    /// 从 IAPService 异步拉真实能量余额。在 ProfileView .task 里调一次即可。
    func refreshPackBalances() async {
        let iap = DependencyContainer.live.iapService
        let coins = await iap.packBalance(for: IAPProductCatalog.coinBucket)
        var rows: [PackBalance] = []
        if coins > 0 { rows.append(.init(id: IAPProductCatalog.coinBucket, title: "Energy", count: coins)) }
        self.packBalances = rows
    }

    // MARK: Memories — placeholder count, real list in MemoryListView
    var memoriesCount: Int = 0
}
