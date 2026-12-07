import Foundation

/// The compile-time region for which this binary was built.
///
/// Region detection is **compile-time** (Requirement 9.1.4). At build time, exactly one
/// of `CN-Release` / `Global-Release` is active and defines (or not) the `REGION_CN`
/// compile flag. The runtime `Region.current` value is fixed for the binary's lifetime
/// and is never derived from the user's locale, storefront, or runtime settings.
public enum Region: String, Sendable, Codable, CaseIterable {
    case cn
    case global

    /// The active region for this binary.
    public static let current: Region = {
        #if REGION_CN
        return .cn
        #else
        return .global
        #endif
    }()
}
