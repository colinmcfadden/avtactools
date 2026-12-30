import CoreNetwork
import Foundation
import Observation

/// The sign-in screens' state and what each action does: Android's `AuthViewModel`, rule for rule. What is typed lives in the screens
/// (a password is not kept here); this is the flow: which screen, whether a request is out, what it said. Signing in does not navigate:
/// the session it makes is what the shell reacts to.
@MainActor @Observable
public final class AuthFlow {
    public private(set) var route: AuthRoute = .signIn
    /// A request is in flight: the button shows progress and takes no second tap.
    public private(set) var busy = false
    /// What went wrong, in words for a person. Cleared by the next action and by `dismissError`.
    public private(set) var error: String?
    /// What went wrong in a developer's words (`detail`); shown only by debug builds. Cleared with the error.
    public private(set) var errorDetail: String?
    public private(set) var notice: String?
    /// The address the person last gave, carried between screens (sign-up → check your inbox → resend).
    public private(set) var email = ""
    /// Seconds until another verification email may be asked for.
    public private(set) var resendCooldownSeconds = 0
    /// The step the route was for is done: the address is verified, or the password is changed.
    public private(set) var completed = false
    /// A password-reset link was asked for.
    public private(set) var resetRequested = false

    /// The server sends one verification link a minute per address; asking sooner would be answered with silence.
    public static let resendSeconds = 60

    private let api: any AuthApi
    private let sleep: @Sendable (Duration) async throws -> Void
    private var cooldown: Task<Void, Never>?
    private var work: Task<Void, Never>?

    public init(api: any AuthApi, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.api = api
        self.sleep = sleep
    }

    // MARK: Moving around

    public func open(_ route: AuthRoute) {
        self.route = route
        error = nil
        errorDetail = nil
        notice = nil
        completed = false
        resetRequested = false
        switch route {
        case .checkEmail(let address): email = address
        case .resend(let address): if !AuthValidation.isBlank(address) { email = address }
        default: break
        }
    }

    /// Back from any screen goes to the sign-in; false when there is nowhere to go.
    @discardableResult
    public func back() -> Bool {
        if route == .signIn { return false }
        open(.signIn)
        return true
    }

    public func dismissError() {
        error = nil
        errorDetail = nil
    }

    /// A message from outside for the sign-in screen: "Your session expired."
    public func notify(_ text: String?) { notice = text }

    // MARK: Actions

    public func signIn(email: String, password: String) {
        if let problem = AuthValidation.emailError(email) ?? (password.isEmpty ? "Enter your password." : nil) { return fail(problem) }
        let address = AuthValidation.trimmed(email)
        run("Unable to sign in. Check your credentials.", email: address) { api in try await api.login(email: address, password: password) }
    }

    public func signInWithGoogle(idToken: String) {
        run("Google sign-in could not be completed.") { api in try await api.signInWithGoogle(idToken: idToken) }
    }

    /// What Google's sheet came back with: a token is sent, a dismissal is not an error, a failure is.
    public func google(_ result: IdentityResult) {
        switch result {
        case .token(let token): signInWithGoogle(idToken: token)
        case .cancelled: break
        case .failed(let message): fail(message)
        }
    }

    public func register(name: String, email: String) {
        if let problem = AuthValidation.nameError(name) ?? AuthValidation.emailError(email) { return fail(problem) }
        let address = AuthValidation.trimmed(email)
        let who = AuthValidation.trimmed(name)
        run("We could not create the account.", email: address) { api in
            try await api.register(name: who, email: address)
        } then: {
            self.route = .checkEmail(email: address)
            self.startCooldown(Self.resendSeconds)
        }
    }

    public func verify(password: String, confirmation: String) {
        guard case .verify(let token) = route else { return }
        if let problem = AuthValidation.newPasswordError(password) ?? AuthValidation.confirmationError(password, confirmation) {
            return fail(problem)
        }
        run("This verification link is invalid or has expired.") { api in
            try await api.verifyEmail(token: token, password: password)
        } then: {
            self.completed = true
        }
    }

    public func resend(email: String) {
        if let problem = AuthValidation.emailError(email) { return fail(problem) }
        if resendCooldownSeconds > 0 { return }
        let address = AuthValidation.trimmed(email)
        run("A new verification link could not be requested.", email: address) { api in
            try await api.resendVerification(email: address)
        } then: {
            self.notice = "If that account is eligible, a new verification link is on its way."
            self.startCooldown(Self.resendSeconds)
        }
    }

    public func forgot(email: String) {
        if let problem = AuthValidation.emailError(email) { return fail(problem) }
        let address = AuthValidation.trimmed(email)
        run("The reset request could not be completed.", email: address) { api in
            try await api.forgotPassword(email: address)
        } then: {
            self.resetRequested = true
        }
    }

    public func reset(password: String, confirmation: String) {
        guard case .reset(let token) = route else { return }
        if let problem = AuthValidation.newPasswordError(password) ?? AuthValidation.confirmationError(password, confirmation) {
            return fail(problem)
        }
        run("This reset link is invalid or has expired.") { api in
            try await api.resetPassword(token: token, password: password)
        } then: {
            self.completed = true
        }
    }

    /// The screen went away: what is out is let go, and leaves no error behind.
    public func cancel() {
        work?.cancel()
        cooldown?.cancel()
    }

    /// Waits for the request that is out, for tests.
    public func settle() async { await work?.value }

    // MARK: Plumbing

    private func fail(_ message: String) {
        error = message
        errorDetail = nil
        notice = nil
    }

    private func run(
        _ fallback: String, email address: String? = nil, _ call: @escaping @Sendable (any AuthApi) async throws -> Void,
        then done: @escaping @MainActor () -> Void = {}
    ) {
        if busy { return }  // a second tap while one is out does nothing
        busy = true
        error = nil
        errorDetail = nil
        notice = nil
        if let address { email = address }
        let api = self.api
        work = Task {
            defer { self.busy = false }
            do {
                try await call(api)
                if Task.isCancelled { return }
                done()
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                self.error = describe(error, fallback: fallback)
                self.errorDetail = detail(error)
            }
        }
    }

    private func startCooldown(_ seconds: Int) {
        cooldown?.cancel()
        resendCooldownSeconds = seconds
        let sleep = self.sleep
        cooldown = Task {
            while self.resendCooldownSeconds > 0 {
                do { try await sleep(.seconds(1)) } catch { return }
                self.resendCooldownSeconds = max(0, self.resendCooldownSeconds - 1)
            }
        }
    }

    /// Waits for the cooldown to run out, for tests.
    public func settleCooldown() async { await cooldown?.value }
}

public enum AffiliationStep: Sendable, Equatable { case email, code }

/// The `.mil` gate: any `.mil` address clears it, by a code emailed to it (AGENTS.md §2). Clearing it changes the stored user, which is
/// what the shell reacts to; nothing here navigates. Android's `AffiliationViewModel`.
@MainActor @Observable
public final class AffiliationFlow {
    public private(set) var step: AffiliationStep = .email
    /// The `.mil` address a code was sent to.
    public private(set) var email = ""
    public private(set) var busy = false
    public private(set) var error: String?
    public private(set) var notice: String?

    private let api: any AuthApi
    private var work: Task<Void, Never>?

    public init(api: any AuthApi) { self.api = api }

    /// An address the account already has pending goes straight to the code step, as the web does.
    public func start(with pending: String?) {
        if let pending, !AuthValidation.isBlank(pending), step == .email, email.isEmpty {
            step = .code
            email = pending
        }
    }

    public func sendCode(_ address: String) {
        if let problem = AuthValidation.milEmailError(address) { return fail(problem) }
        let to = AuthValidation.trimmed(address)
        run("Couldn't send a code. Check the address and try again.", { api in try await api.requestMilCode(email: to) }) {
            self.step = .code
            self.email = to
            self.notice = "A code was sent. Check your .mil inbox."
        }
    }

    public func resend() {
        let to = email
        if AuthValidation.isBlank(to) { return }
        run("Couldn't resend the code. Try again shortly.", { api in try await api.requestMilCode(email: to) }) {
            self.notice = "A new code was sent to \(to)."
        }
    }

    public func verify(_ code: String) {
        if let problem = AuthValidation.codeError(code) { return fail(problem) }
        let typed = AuthValidation.trimmed(code).uppercased()
        run("That code is invalid or has expired.", { api in try await api.verifyMilCode(typed) })
    }

    public func useDifferentAddress() {
        step = .email
        error = nil
        notice = nil
    }

    public func dismissError() { error = nil }

    public func settle() async { await work?.value }

    private func fail(_ message: String) {
        error = message
        notice = nil
    }

    private func run(
        _ fallback: String, _ call: @escaping @Sendable (any AuthApi) async throws -> Void, then done: @escaping @MainActor () -> Void = {}
    ) {
        if busy { return }
        busy = true
        error = nil
        notice = nil
        let api = self.api
        work = Task {
            defer { self.busy = false }
            do {
                try await call(api)
                done()
            } catch {
                if error is CancellationError { return }
                self.error = describe(error, fallback: fallback)
            }
        }
    }
}
