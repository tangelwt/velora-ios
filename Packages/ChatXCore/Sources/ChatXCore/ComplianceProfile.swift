import Foundation

/// The runtime compliance profile (Requirement 9.5).
///
/// `lite` is the default for fast launch — no real-name verification, no content-moderation
/// filters, no audit logging. `strict` enables the full compliance pipeline. The profile is
/// fetched server-side at every cold start; flipping from lite to strict requires only a
/// configuration change, never an App update.
public enum ComplianceProfile: String, Sendable, Codable, CaseIterable {
    case lite
    case strict

    /// Conservative default used when the startup config call fails (Requirement 9.5.7/9.5.8
    /// "skip strict-only behaviors when profile is lite"). Defaulting to `.lite` ensures
    /// strict-only flows are never accidentally exposed without server backing.
    public static let safeDefault: ComplianceProfile = .lite
}
