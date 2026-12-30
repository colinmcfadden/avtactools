import CoreAuth
import CoreNetwork
import DesignSystem
import SwiftUI

/// What the sign-in screen says about why the person is there: nothing when they simply have not signed in yet (Android's
/// `signedOutNotice`).
public func signedOutNotice(_ reason: SignedOutReason, code: String?) -> String? {
    switch (reason, code) {
    case (.notSignedIn, _): nil
    // Left by an earlier Android build, which signed a device out after 14 days offline; nothing does now.
    case (_, "offline_too_long"):
        "This device was offline for a long time, so you need to sign in again. Your plans on this device are kept."
    default: "Your session expired. Sign in again to continue."
    }
}

/// Launch, while the session is read.
public struct StartingScreen: View {
    @Environment(\.palette) private var palette
    public init() {}
    public var body: some View {
        Text("EZ/PZ").font(.largeTitle.weight(.bold)).foregroundStyle(palette.primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background.ignoresSafeArea())
    }
}

/// The server no longer supports this version. The way out is an update, so that is the one thing offered.
public struct UpdateRequiredScreen: View {
    let minimum: String?
    let store: URL?

    /// `store` is the App Store page, once the app is there (the owner's, docs/IOS_PLAN.md §15); until then nothing is offered.
    public init(minimum: String?, store: URL? = nil) {
        self.minimum = minimum
        self.store = store
    }

    public var body: some View {
        AuthPage {
            ScreenHeader("Update required", eyebrow: "EZ/PZ", subtitle: "This version of the app is no longer supported by the server.")
            Explanation(
                "Update to \(minimum.map { "version \($0)" } ?? "the latest version") or newer to keep using it. Your saved plans are safe "
                    + "on this device and on the server.")
            if let store {
                Link(destination: store) { Text("Open the App Store").font(.headline).frame(maxWidth: .infinity, minHeight: 50) }
            }
        }
    }
}

/// A different person has signed in on a device that holds someone else's plans. They choose; nothing is decided for them.
public struct DataConflictScreen: View {
    let email: String
    let unsyncedChanges: Int
    let problem: String?
    let onClear: () -> Void
    let onSignOut: () -> Void
    @State private var asking = false

    public init(email: String, unsyncedChanges: Int, problem: String?, onClear: @escaping () -> Void, onSignOut: @escaping () -> Void) {
        self.email = email
        self.unsyncedChanges = unsyncedChanges
        self.problem = problem
        self.onClear = onClear
        self.onSignOut = onSignOut
    }

    public var body: some View {
        AuthPage {
            ScreenHeader("Plans from another account", eyebrow: "THIS DEVICE", subtitle: "Signed in as \(email).")
            Explanation(
                "This device holds saved plans that belong to a different account. They are not shown to you and are not uploaded to yours."
            )
            if unsyncedChanges > 0 {
                Banner(
                    unsyncedChanges == 1
                        ? "1 change on this device has not reached the server. Clearing the plans loses it."
                        : "\(unsyncedChanges) changes on this device have not reached the server. Clearing the plans loses them.",
                    kind: .warning)
            }
            if let problem { Banner(problem, kind: .error) }
            // The safe choice is the prominent one: clearing loses work, so it is a deliberate second step and never the default.
            PrimaryButton(title: "Sign out", action: onSignOut)
            SecondaryButton(title: "Clear them and continue") { asking = true }
        }
        .confirmationDialog("Clear the other account's plans from this device?", isPresented: $asking, titleVisibility: .visible) {
            Button("Clear them and continue", role: .destructive, action: onClear)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
    }
}

/// The `.mil` gate: any `.mil` address clears it, by a code emailed to it (Android's `AffiliationScreen`).
public struct AffiliationScreen: View {
    let flow: AffiliationFlow
    let user: ApiUser
    let onSignOut: () -> Void
    @State private var address = ""
    @State private var code = ""
    @Environment(\.palette) private var palette

    public init(flow: AffiliationFlow, user: ApiUser, onSignOut: @escaping () -> Void) {
        self.flow = flow
        self.user = user
        self.onSignOut = onSignOut
    }

    public var body: some View {
        AuthPage {
            ScreenHeader("Verify affiliation", eyebrow: "MILITARY AFFILIATION", subtitle: "Signed in as \(user.email).")
            Explanation(
                "Access is limited to Army/DoD personnel. Verify control of a .mil email address to continue. If you can't receive mail "
                    + "there, an administrator can approve your access.")
            if let notice = flow.notice { Banner(notice, kind: .info) }
            if let error = flow.error { Banner(error, kind: .error, action: ("Dismiss", { flow.dismissError() })) }
            switch flow.step {
            case .email:
                AuthField(label: ".mil email address", text: $address, kind: .email) { flow.sendCode(address) }
                Text("Any .mil address works (army.mil, mail.mil, us.army.mil, …).").font(.footnote)
                    .foregroundStyle(palette.onSurfaceVariant)
                PrimaryButton(title: "Send verification code", busyTitle: "Sending…", busy: flow.busy) { flow.sendCode(address) }
            case .code:
                Text("Sent to \(flow.email). Expires in 30 minutes.").font(.subheadline).foregroundStyle(palette.onSurfaceVariant)
                AuthField(label: "Verification code", text: $code, kind: .code) { flow.verify(code) }
                PrimaryButton(title: "Verify .mil email", busyTitle: "Verifying…", busy: flow.busy) { flow.verify(code) }
                HStack {
                    LinkRow(title: "Resend code") { flow.resend() }
                    Spacer()
                    LinkRow(title: "Use a different address") { flow.useDifferentAddress() }
                }
            }
            Text("Waiting for an administrator? We'll tell you when your access is approved.").font(.footnote)
                .foregroundStyle(palette.onSurfaceVariant)
            SecondaryButton(title: "Sign out", action: onSignOut)
        }
        .onAppear { flow.start(with: user.milEmail) }
    }
}

/// The notices a ready app may carry over its map: maintenance, and why nothing is being sent.
public struct ReadyBanners: View {
    let maintenance: String?
    let tooOld: Bool
    let serverBehind: Bool

    public init(maintenance: String?, tooOld: Bool, serverBehind: Bool) {
        self.maintenance = maintenance
        self.tooOld = tooOld
        self.serverBehind = serverBehind
    }

    public static let tooOldText =
        "This version of the app is no longer supported by the server. Until you update it, your changes stay on this device and nothing is sent."
    public static let serverBehindText =
        "The server is older than this version of the app. Until it is updated, your changes stay on this device and nothing is sent."

    public var isEmpty: Bool { maintenance == nil && !tooOld && !serverBehind }

    public var body: some View {
        VStack(spacing: 8) {
            if let maintenance { Banner(maintenance, kind: .warning) }
            if tooOld { Banner(Self.tooOldText, kind: .warning) }
            if serverBehind { Banner(Self.serverBehindText, kind: .warning) }
        }
    }
}
