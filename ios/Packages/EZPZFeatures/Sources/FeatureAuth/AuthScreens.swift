import CoreAuth
import DesignSystem
import SwiftUI

/// The sign-in screens, one for each of `AuthFlow`'s routes (Android's `AuthContent`, screen for screen). Signing in does not navigate:
/// the session it makes is what the shell reacts to.
public struct AuthScreens: View {
    let flow: AuthFlow
    let google: (any GoogleSignInProvider)?
    let server: String?

    /// `google` is offered only when the build has the iOS Google client id the owner makes; `server` is shown by debug builds.
    public init(flow: AuthFlow, google: (any GoogleSignInProvider)? = nil, server: String? = nil) {
        self.flow = flow
        self.google = google
        self.server = server
    }

    public var body: some View {
        AuthPage {
            switch flow.route {
            case .signIn: SignInScreen(flow: flow, google: google)
            case .register: RegisterScreen(flow: flow)
            case .checkEmail(let email): CheckEmailScreen(flow: flow, email: email)
            case .verify(let token): NewPasswordScreen(flow: flow, token: token, verifying: true)
            case .resend(let email): ResendScreen(flow: flow, initial: email)
            case .forgot: ForgotScreen(flow: flow)
            case .reset(let token): NewPasswordScreen(flow: flow, token: token, verifying: false)
            }
            AuthFoot(server: server)
        }
        .animation(.default, value: flow.route)
        .onDisappear { flow.cancel() }
    }
}

/// The flow's error and notice, where every screen shows them.
struct FlowMessages: View {
    let flow: AuthFlow
    var body: some View {
        if let notice = flow.notice { Banner(notice, kind: .info) }
        if let error = flow.error {
            Banner(error, kind: .error, detail: debugDetail(flow.errorDetail), action: ("Dismiss", { flow.dismissError() }))
        }
    }
}

/// A developer's words for a failure, shown only by debug builds.
func debugDetail(_ detail: String?) -> String? {
    #if DEBUG
        return detail.map { "Last failure: \($0)" }
    #else
        return nil
    #endif
}

struct SignInScreen: View {
    let flow: AuthFlow
    let google: (any GoogleSignInProvider)?
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        ScreenHeader("Sign in", eyebrow: "ACCOUNT ACCESS", subtitle: "Continue to the mission planning workspace.")
        FlowMessages(flow: flow)
        AuthField(label: "Email address", text: $email, kind: .email)
        AuthField(label: "Password", text: $password, kind: .password) { flow.signIn(email: email, password: password) }
        PrimaryButton(title: "Sign in", busyTitle: "Signing in…", busy: flow.busy) { flow.signIn(email: email, password: password) }
        LinkRow(title: "Forgot password?") { flow.open(.forgot) }
        if let google {
            SecondaryButton(title: "Continue with Google", enabled: !flow.busy) {
                Task { flow.google(await google.requestToken()) }
            }
        }
        LinkRow(prompt: "Need an account?", title: "Create account") { flow.open(.register) }
            .onAppear { if email.isEmpty { email = flow.email } }
    }
}

extension ScreenHeader {
    init(_ title: String, eyebrow: String? = nil, subtitle: String? = nil) {
        self.init(title: title, eyebrow: eyebrow, subtitle: subtitle)
    }
}

struct RegisterScreen: View {
    let flow: AuthFlow
    @State private var name = ""
    @State private var email = ""

    var body: some View {
        ScreenHeader("Create account", eyebrow: "ACCOUNT ACCESS", subtitle: "We'll email a link to set your password.")
        FlowMessages(flow: flow)
        AuthField(label: "Full name", text: $name, kind: .name)
        AuthField(label: "Email address", text: $email, kind: .email) { flow.register(name: name, email: email) }
        PrimaryButton(title: "Register with email", busyTitle: "Creating account…", busy: flow.busy) {
            flow.register(name: name, email: email)
        }
        LinkRow(prompt: "Already registered?", title: "Sign in") { flow.open(.signIn) }
            .onAppear { if email.isEmpty { email = flow.email } }
    }
}

struct CheckEmailScreen: View {
    let flow: AuthFlow
    let email: String

    var body: some View {
        ScreenHeader("Check your inbox", eyebrow: "EMAIL VERIFICATION")
        Explanation(
            "We sent an account verification link to \(AuthValidation.maskEmail(email)). Follow that link before signing in.")
        Explanation("Verification links expire for your security. Check spam or junk mail if it does not arrive shortly.")
        FlowMessages(flow: flow)
        SecondaryButton(
            title: flow.resendCooldownSeconds > 0 ? "Resend available in \(flow.resendCooldownSeconds)s" : "Resend activation link",
            enabled: flow.resendCooldownSeconds == 0 && !flow.busy
        ) { flow.resend(email: email) }
        PrimaryButton(title: "Return to sign in") { flow.open(.signIn) }
    }
}

struct ResendScreen: View {
    let flow: AuthFlow
    let initial: String
    @State private var email = ""

    var body: some View {
        ScreenHeader("Request a new link", eyebrow: "EMAIL VERIFICATION")
        Explanation("Enter the email used to register. For privacy, the response is the same whether or not an eligible account exists.")
        FlowMessages(flow: flow)
        AuthField(label: "Email address", text: $email, kind: .email) { flow.resend(email: email) }
        PrimaryButton(
            title: flow.resendCooldownSeconds > 0 ? "Resend available in \(flow.resendCooldownSeconds)s" : "Resend verification email",
            busy: flow.busy, enabled: flow.resendCooldownSeconds == 0
        ) { flow.resend(email: email) }
        LinkRow(title: "Return to sign in") { flow.open(.signIn) }
            .onAppear { if email.isEmpty { email = initial.isEmpty ? flow.email : initial } }
    }
}

struct ForgotScreen: View {
    let flow: AuthFlow
    @State private var email = ""

    var body: some View {
        ScreenHeader("Forgot password", eyebrow: "ACCOUNT RECOVERY")
        if flow.resetRequested {
            Banner(
                "If an account matches \(AuthValidation.maskEmail(flow.email)), a password-reset link has been sent.", kind: .success)
            PrimaryButton(title: "Return to sign in") { flow.open(.signIn) }
        } else {
            Explanation("Enter your account email and we will send a time-limited reset link.")
            FlowMessages(flow: flow)
            AuthField(label: "Email address", text: $email, kind: .email) { flow.forgot(email: email) }
            PrimaryButton(title: "Send reset link", busyTitle: "Sending reset link…", busy: flow.busy) { flow.forgot(email: email) }
            LinkRow(title: "Return to sign in") { flow.open(.signIn) }
                .onAppear { if email.isEmpty { email = flow.email } }
        }
    }
}

/// Choosing a password from an emailed link: activating the account, or resetting its password.
struct NewPasswordScreen: View {
    let flow: AuthFlow
    let token: String
    let verifying: Bool
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        if flow.completed {
            ScreenHeader(verifying ? "Email verified" : "Password updated", eyebrow: verifying ? "EMAIL VERIFICATION" : "ACCOUNT RECOVERY")
            Banner(
                verifying
                    ? "Your account is active. Sign in to continue to the planner."
                    : "Your new password is active. Sign in to continue to the planner.", kind: .success)
            PrimaryButton(title: "Continue to sign in") { flow.open(.signIn) }
        } else if token.isEmpty {
            ScreenHeader(
                verifying ? "Activate account" : "Set new password", eyebrow: verifying ? "EMAIL VERIFICATION" : "ACCOUNT RECOVERY")
            Banner(verifying ? "This verification link is incomplete." : "This password-reset link is incomplete.", kind: .error)
            PrimaryButton(title: "Request a new link") { flow.open(verifying ? .resend(email: "") : .forgot) }
            LinkRow(title: "Return to sign in") { flow.open(.signIn) }
        } else {
            ScreenHeader(
                verifying ? "Activate account" : "Set new password", eyebrow: verifying ? "EMAIL VERIFICATION" : "ACCOUNT RECOVERY",
                subtitle: verifying ? "Complete registration with a secure passphrase." : nil)
            Explanation("Use a password of at least \(AuthValidation.passwordMinLength) characters. A passphrase works well.")
            FlowMessages(flow: flow)
            AuthField(label: verifying ? "Password" : "New password", text: $password, kind: .newPassword)
            AuthField(label: verifying ? "Confirm password" : "Confirm new password", text: $confirmation, kind: .newPassword) { go() }
            PrimaryButton(
                title: verifying ? "Activate account" : "Update password", busyTitle: verifying ? "Activating…" : "Updating password…",
                busy: flow.busy, action: go)
            if verifying { LinkRow(title: "Request a new link") { flow.open(.resend(email: "")) } }
            LinkRow(title: "Return to sign in") { flow.open(.signIn) }
        }
    }

    private func go() {
        if verifying {
            flow.verify(password: password, confirmation: confirmation)
        } else {
            flow.reset(password: password, confirmation: confirmation)
        }
    }
}
