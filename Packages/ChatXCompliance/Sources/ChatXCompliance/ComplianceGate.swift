import Foundation
import ChatXCore

/// A small helper that's used everywhere strict-only flows must be conditionally
/// enabled (Property 24 — lite gating).
public enum ComplianceGate {

    /// Returns the value when profile is strict, otherwise nil.
    /// Used to wire UI like `if let realnameView = gate.whenStrict({ RealnameView() })`.
    public static func whenStrict<T>(_ profile: ComplianceProfile, _ make: () -> T) -> T? {
        profile == .strict ? make() : nil
    }

    /// Inverse helper for "skip when lite" assertions in tests.
    public static func isStrictOnlyDisabled(profile: ComplianceProfile) -> Bool {
        profile == .lite
    }
}
