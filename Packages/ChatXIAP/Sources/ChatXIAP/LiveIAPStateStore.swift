import Foundation
import Security

/// Locally-granted IAP state that must survive both app relaunches and
/// app reinstalls.
///
/// Why Keychain and not UserDefaults: UserDefaults lives in the app container
/// and is wiped on uninstall — persisting this state there would let users
/// farm the one-time new-user Energy gift by
/// deleting and reinstalling the app, and an in-memory-only version (the
/// original bug) even reset the trial timer on every cold launch, making the
/// trial effectively permanent. Keychain items survive app deletion on the
/// same device.
///
/// This is device-level protection only. A determined user with multiple
/// devices/Apple IDs can still get one gift per device — true once-per-account
/// enforcement needs a server-side record and can be added when the account
/// system is ready.
struct LiveIAPPersistedState: Codable {
    var packBalances: [String: Int] = [:]
    var newUserBenefitsActivated = false
    var firstSubscriptionBonusGranted = false
    var plusTrialExpiresAt: Date? = nil
    var monthlyCoinGrantKeys: Set<String> = []
    /// Optional so state written before this field existed still decodes and
    /// retains its existing balance.
    var processedTransactionIDs: Set<UInt64>? = nil

    /// StoreKit can surface the same verified transaction through both the
    /// direct purchase result and `Transaction.updates`. Consumables must only
    /// grant their local balance once, even though delivery is retried.
    mutating func markTransactionProcessed(_ transactionID: UInt64) -> Bool {
        var processed = processedTransactionIDs ?? []
        guard processed.insert(transactionID).inserted else { return false }
        processedTransactionIDs = processed
        return true
    }
}

public enum LiveIAPStateStore {
    private static let service = "black.velora.app.iap"
    private static let account = "live_state_v1"

    static func load() -> LiveIAPPersistedState {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let state = try? JSONDecoder().decode(LiveIAPPersistedState.self, from: data) else {
            return LiveIAPPersistedState()
        }
        return state
    }

    public static func deleteAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func save(_ state: LiveIAPPersistedState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
