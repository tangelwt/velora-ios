import Foundation
import ChatXCore
import ChatXCompliance

/// Composition root for the App. Selects CN vs Global service adapters at compile
/// time per Requirement 9.2. Phase 0: only the compliance and core types are wired;
/// concrete service adapters arrive in Phase 1 alongside the Vapor backend.
public final class DependencyContainer: Sendable {

    public let compliance: ComplianceProfileService
    public let region: Region

    public init(
        compliance: ComplianceProfileService = InMemoryComplianceProfileService(),
        region: Region = .current
    ) {
        self.compliance = compliance
        self.region = region
    }

    /// Default app-wide container. Replace in tests with an alternative composition.
    public static let live = DependencyContainer()
}
