import Foundation

public struct AppleSignInRequest: Codable, Sendable {
    public let identityToken: String
    public let authorizationCode: String

    public init(identityToken: String, authorizationCode: String) {
        self.identityToken = identityToken
        self.authorizationCode = authorizationCode
    }
}

public struct EmailSignUpRequest: Codable, Sendable {
    public let email: String
    public let passwordHash: String         // SHA-256(password || salt)
    public let saltId: String
    public let marketingOptIn: Bool

    public init(email: String, passwordHash: String, saltId: String, marketingOptIn: Bool = false) {
        self.email = email
        self.passwordHash = passwordHash
        self.saltId = saltId
        self.marketingOptIn = marketingOptIn
    }
}

public struct EmailSignInRequest: Codable, Sendable {
    public let email: String
    public let passwordHash: String
    public let saltId: String

    public init(email: String, passwordHash: String, saltId: String) {
        self.email = email
        self.passwordHash = passwordHash
        self.saltId = saltId
    }
}

public struct EmailSaltResponse: Codable, Sendable {
    public let salt: String         // base64
    public let saltId: String

    public init(salt: String, saltId: String) {
        self.salt = salt
        self.saltId = saltId
    }
}

public struct AuthSession: Codable, Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String
    public let userId: UUID
    public let state: SessionState
    public let expiresAt: Date

    public enum SessionState: String, Codable, Sendable {
        case authenticated
        case emailUnverified = "email_unverified"
    }

    public init(
        accessToken: String,
        refreshToken: String,
        userId: UUID,
        state: SessionState,
        expiresAt: Date
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.userId = userId
        self.state = state
        self.expiresAt = expiresAt
    }
}
