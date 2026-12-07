import XCTest
import ChatXCore
@testable import ChatXAppKit

/// End-to-end smoke test for Phase 0: the entire 9-package graph compiles and
/// composes via `DependencyContainer.live`.
final class SmokeTest: XCTestCase {

    func test_dependency_container_initializes() async {
        let container = DependencyContainer.live
        let profile = await container.compliance.current
        XCTAssertEqual(profile, ComplianceProfile.lite, "default Compliance Profile should be lite")
        XCTAssertEqual(container.region, Region.current)
    }

    func test_app_info_brand_is_Velora() {
        XCTAssertEqual(AppInfo.displayName, "Velora")
    }

    func test_region_is_compile_time_constant() {
        // Two builds, one binary each: in this swift-test execution we expect Global
        // because REGION_CN is not defined for `swift test`.
        XCTAssertEqual(Region.current, .global)
    }
}
