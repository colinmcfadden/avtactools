import CoreNetwork
import Foundation

/// What the sign-in screens ask of the server. Each call works or throws an `ApiError`; the screens use fixed words for success (the
/// server's answer to sign-up, resend and reset is deliberately the same for every address) and `describe` for failure. A seam, so the
/// flows are tried without a network.
public protocol AuthApi: Sendable {
    func login(email: String, password: String) async throws
    func signInWithGoogle(idToken: String) async throws
    func register(name: String, email: String) async throws
    func verifyEmail(token: String, password: String) async throws
    func resendVerification(email: String) async throws
    func forgotPassword(email: String) async throws
    func resetPassword(token: String, password: String) async throws
    func requestMilCode(email: String) async throws
    func verifyMilCode(_ code: String) async throws
}

/// `AuthApi` over the real client.
public struct ClientAuthApi: AuthApi {
    let client: ApiClient
    public init(_ client: ApiClient) { self.client = client }

    public func login(email: String, password: String) async throws { _ = try await client.login(email: email, password: password) }
    public func signInWithGoogle(idToken: String) async throws { _ = try await client.signInWithGoogle(idToken: idToken) }
    public func register(name: String, email: String) async throws { _ = try await client.register(name: name, email: email) }
    public func verifyEmail(token: String, password: String) async throws {
        _ = try await client.verifyEmail(token: token, password: password)
    }
    public func resendVerification(email: String) async throws { _ = try await client.resendVerification(email: email) }
    public func forgotPassword(email: String) async throws { _ = try await client.forgotPassword(email: email) }
    public func resetPassword(token: String, password: String) async throws {
        _ = try await client.resetPassword(token: token, password: password)
    }
    public func requestMilCode(email: String) async throws { _ = try await client.requestMilCode(email: email) }
    public func verifyMilCode(_ code: String) async throws { _ = try await client.verifyMilCode(code) }
}

/// What an identity provider's own sheet came back with.
public enum IdentityResult: Sendable, Equatable {
    /// A token for the server to verify.
    case token(String)
    /// The person closed the sheet. Not an error.
    case cancelled
    case failed(String)
}

/// Google's account sheet (the GoogleSignIn SDK in the app). Offered only when the build has the iOS Google client id the owner makes
/// (`EZPZ_GOOGLE_CLIENT_ID`), which the server must also list in `GOOGLE_CLIENT_IDS`: without one the screens do not offer Google.
public protocol GoogleSignInProvider: Sendable {
    func requestToken() async -> IdentityResult
}

/// Sign in with Apple (AuthenticationServices in the app). **A seam only**: the server has no `POST /api/auth/apple` yet, so nothing
/// offers it; it waits on that route, the Apple Team ID and the permanent bundle id (ios/README.md, *What the owner supplies*).
public protocol AppleSignInProvider: Sendable {
    func requestIdentityToken() async -> IdentityResult
}
