import Foundation
import ChatXCore

/// Fetches and caches the active `ComplianceProfile` (Requirement 9.5).
///
/// - The profile is fetched at cold start.
/// - It is cached in memory for the launch session.
/// - Failure to fetch falls back to `.lite` (the safe default — Requirement 9.5.7/9.5.8
///   "skip strict-only behaviors when profile is lite", so defaulting lite never
///   accidentally exposes strict UI without server backing).
public protocol ComplianceProfileService: Sendable {
    var current: ComplianceProfile { get async }
    func refresh() async throws
}

/// In-memory implementation suitable for tests, previews, and the default app
/// composition before the first cold-start refresh.
public final actor InMemoryComplianceProfileService: ComplianceProfileService {

    private var cached: ComplianceProfile
    private let fetcher: @Sendable () async throws -> ComplianceProfile

    public init(
        initial: ComplianceProfile = .safeDefault,
        fetcher: @escaping @Sendable () async throws -> ComplianceProfile = { .lite }
    ) {
        self.cached = initial
        self.fetcher = fetcher
    }

    public var current: ComplianceProfile { cached }

    public func refresh() async throws {
        cached = try await fetcher()
    }

    /// Hard-set used by tests.
    public func override(_ profile: ComplianceProfile) {
        cached = profile
    }
}
