import Foundation

/// The real (Apple-linked) account session, if signed in. Signed out
/// there is no session at all — guest-local mode is device-only and
/// never presents a bearer token.
public enum BackendAuth {
    public static var sessionUserID: String? { BackendCredentialStore.userID }
    public static var isSignedIn: Bool { sessionUserID?.isEmpty == false }
    public static var sessionInstallationID: String? { BackendCredentialStore.sessionInstallationID }

    public static var authorizationHeader: String? {
        guard let token = BackendCredentialStore.token, !token.isEmpty else { return nil }
        return "Bearer \(token)"
    }

    public static func attach(to request: inout URLRequest) {
        guard let authorizationHeader else { return }
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
    }
}
