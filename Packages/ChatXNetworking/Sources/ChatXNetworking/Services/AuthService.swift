import Foundation

public protocol AuthService: Sendable {

    // MARK: Sign-in
    func signInWithApple(identityToken: String, authorizationCode: String) async throws -> AuthSession
    func emailSignUp(email: String, password: String, marketingOptIn: Bool) async throws -> AuthSession
    func emailSignIn(email: String, password: String) async throws -> AuthSession

    // MARK: Email verification & reset
    func emailVerify(token: String) async throws
    func emailRequestPasswordReset(email: String) async throws

    // MARK: Real-name (strict-only branch — see Requirement 2.2)
    func realnameRequestSMS(phoneE164: String) async throws
    func realnameVerify(phoneE164: String, code: String) async throws

    // MARK: Lifecycle
    func deleteAccount() async throws
    func signOut() async
    var currentSession: AuthSession? { get async }
    func refreshIfNeeded() async throws -> AuthSession?
}
