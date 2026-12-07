import Foundation

/// The exhaustive error category for any user-visible failure (Requirement 14.1.1).
///
/// Every Gateway response, SSE event, network failure, or client crash is mapped to
/// exactly one `AppError` value (Property 27 — error-category mapping is total and
/// deterministic). This is the surface the UI matches against.
public enum AppError: Error, Sendable, Equatable {
    case network(Network)
    case auth(Auth)
    case quota(Quota)
    case moderation(Moderation)
    case provider(Provider)
    case client(Client)
    case unknown(String)

    public enum Network: Sendable, Equatable {
        case offline
        case timeout
        case sseDropped
        case sseDroppedAfterRetry
        case slowFirstToken
    }

    public enum Auth: Sendable, Equatable {
        case invalidCredentials
        case expired
        case emailTaken
        case invalidEmailToken
        case invalidSMSCode
        case profileDisabled
        case rateLimited
        case deletedAccount
    }

    public enum Quota: Sendable, Equatable {
        case exhausted(bucket: String)
        case tierRequired(tier: Tier)
    }

    public enum Moderation: Sendable, Equatable {
        case prefilterBlocked(message: String)
        case streamBlocked(message: String)
        case postfilterBlocked(message: String)
    }

    public enum Provider: Sendable, Equatable {
        case unavailable
        case retried
        case contentPolicy
    }

    public enum Client: Sendable, Equatable {
        case malformedResponse
        case storeKitVerificationFailed
        case swiftDataMigrationFailed
    }

    /// Stable category key used in telemetry events (Requirement 12.1 `error_occurred`).
    public var categoryKey: String {
        switch self {
        case .network:    return "network"
        case .auth:       return "auth"
        case .quota:      return "quota"
        case .moderation: return "moderation"
        case .provider:   return "provider"
        case .client:     return "client"
        case .unknown:    return "unknown"
        }
    }
}
