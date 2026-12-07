import XCTest
import ChatXCore
@testable import ChatXCompliance

final class ComplianceProfileServiceTests: XCTestCase {

    func test_default_initial_is_lite() async {
        let svc = InMemoryComplianceProfileService()
        let p = await svc.current
        XCTAssertEqual(p, .lite)
    }

    func test_refresh_updates_cache() async throws {
        let svc = InMemoryComplianceProfileService(fetcher: { .strict })
        try await svc.refresh()
        let p = await svc.current
        XCTAssertEqual(p, .strict)
    }

    func test_refresh_failure_keeps_existing_value() async {
        struct Boom: Error {}
        let svc = InMemoryComplianceProfileService(initial: .strict, fetcher: { throw Boom() })
        do { try await svc.refresh(); XCTFail("expected throw") } catch {}
        let p = await svc.current
        XCTAssertEqual(p, .strict, "previous cached value retained on failure")
    }

    // MARK: Property 24 — lite gating skip

    func test_property_24_lite_skips_strict_only_calls() {
        // Pure check: ComplianceGate.whenStrict returns nil under lite, value under strict.
        XCTAssertNil   (ComplianceGate.whenStrict(.lite,   { 42 }))
        XCTAssertEqual (ComplianceGate.whenStrict(.strict, { 42 }), 42)
        XCTAssertTrue  (ComplianceGate.isStrictOnlyDisabled(profile: .lite))
        XCTAssertFalse (ComplianceGate.isStrictOnlyDisabled(profile: .strict))
    }
}
