import XCTest
@testable import ChatXAudio

final class ListeningPermissionGateTests: XCTestCase {

    func test_disabled_by_default() {
        let gate = ListeningPermissionGate()

        XCTAssertFalse(gate.isEnabled)
    }

    func test_disabling_blocks_delayed_restart() {
        let gate = ListeningPermissionGate()
        gate.setEnabled(true)

        gate.setEnabled(false)

        XCTAssertFalse(gate.isEnabled)
    }
}
