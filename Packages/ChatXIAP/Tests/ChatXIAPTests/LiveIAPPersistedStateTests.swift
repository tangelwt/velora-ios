import XCTest
@testable import ChatXIAP

final class LiveIAPPersistedStateTests: XCTestCase {

    func test_previousStateDecodesWithoutProcessedTransactionIDs() throws {
        let data = Data("""
        {
          "packBalances": { "coin": 500 },
          "newUserBenefitsActivated": true,
          "firstSubscriptionBonusGranted": false,
          "plusTrialExpiresAt": null,
          "monthlyCoinGrantKeys": ["pro-2026-08"]
        }
        """.utf8)

        let state = try JSONDecoder().decode(LiveIAPPersistedState.self, from: data)

        XCTAssertEqual(state.packBalances["coin"], 500)
        XCTAssertNil(state.processedTransactionIDs)
    }

    func test_processedTransactionIsGrantedOnlyOnce() throws {
        var state = LiveIAPPersistedState()

        XCTAssertTrue(state.markTransactionProcessed(42))
        XCTAssertFalse(state.markTransactionProcessed(42))
        XCTAssertTrue(state.processedTransactionIDs?.contains(42) == true)

        let restored = try JSONDecoder().decode(
            LiveIAPPersistedState.self,
            from: JSONEncoder().encode(state)
        )
        XCTAssertTrue(restored.processedTransactionIDs?.contains(42) == true)
    }
}
