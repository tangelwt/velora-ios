import Foundation

/// Pure-function check that backs `IAPService.isFirstPurchaseEligible` (Property 23).
///
/// Rule: a user is first-purchase-eligible iff no transaction in their history has a
/// product ID in `IAPProductCatalog.anySubscription`. This is computed locally from
/// `Transaction.all` at App launch and on every StoreKit transaction update
/// (Requirement 8.4.2).
public enum FirstPurchaseEligibility {

    public static func isEligible(productIds priorProducts: [String]) -> Bool {
        for id in priorProducts {
            if IAPProductCatalog.anySubscription.contains(id) {
                return false
            }
        }
        return true
    }
}
