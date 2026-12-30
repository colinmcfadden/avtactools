import CoreNetwork
import Synchronization
import Testing

@testable import CoreAuth

/// An `AuthApi` that keeps what it was asked and answers as told; `hold` keeps every call waiting until `release`.
final class FakeAuthApi: AuthApi, Sendable {
    private let state = Mutex<(calls: [String], failure: Error?, held: Bool, waiters: [CheckedContinuation<Void, Never>])>(
        ([], nil, false, []))

    var calls: [String] { state.withLock { $0.calls } }
    func fail(with error: Error?) { state.withLock { $0.failure = error } }
    func hold() { state.withLock { $0.held = true } }
    func release() {
        let waiters = state.withLock { s in
            s.held = false
            defer { s.waiters = [] }
            return s.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    private func answer(_ call: String) async throws {
        let held = state.withLock { s in
            s.calls.append(call)
            return s.held
        }
        if held {
            await withCheckedContinuation { continuation in
                let still = state.withLock { s in
                    if s.held { s.waiters.append(continuation) }
                    return s.held
                }
                if !still { continuation.resume() }
            }
        }
        if let failure = state.withLock({ $0.failure }) { throw failure }
    }

    func login(email: String, password: String) async throws { try await answer("login \(email) \(password)") }
    func signInWithGoogle(idToken: String) async throws { try await answer("google \(idToken)") }
    func register(name: String, email: String) async throws { try await answer("register \(name) \(email)") }
    func verifyEmail(token: String, password: String) async throws { try await answer("verify \(token) \(password)") }
    func resendVerification(email: String) async throws { try await answer("resend \(email)") }
    func forgotPassword(email: String) async throws { try await answer("forgot \(email)") }
    func resetPassword(token: String, password: String) async throws { try await answer("reset \(token) \(password)") }
    func requestMilCode(email: String) async throws { try await answer("mil \(email)") }
    func verifyMilCode(_ code: String) async throws { try await answer("code \(code)") }
}

/// Seconds that pass only when a test says so.
final class Ticks: Sendable {
    private let state = Mutex<[CheckedContinuation<Void, Never>]>([])
    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] _ in
            await withCheckedContinuation { c in state.withLock { $0.append(c) } }
            try Task.checkCancellation()
        }
    }
    /// Lets one second pass for whatever is waiting on one.
    func tick() async {
        for _ in 0..<50 {
            if let next = state.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                next.resume()
                for _ in 0..<5 { await Task.yield() }
                return
            }
            await Task.yield()
        }
    }
}

let refusal = ApiError(status: 401, code: "invalid_credentials", message: "Invalid email or password.")
let longPassword = "correct horse battery staple"

/// Android's `AuthViewModelTest`, case for case.
@MainActor
struct AuthFlowTests {
    let api = FakeAuthApi()
    let ticks = Ticks()
    var flow: AuthFlow { _flow }
    private let _flow: AuthFlow

    init() { _flow = AuthFlow(api: api, sleep: ticks.sleep) }

    @Test func signingInSendsTheTrimmedAddressAndThePasswordAsTyped() async {
        flow.signIn(email: "  pilot@example.com ", password: " pass word ")
        await flow.settle()
        #expect(api.calls == ["login pilot@example.com  pass word "])
        #expect(flow.error == nil && !flow.busy)
    }

    @Test func aMistakeOnTheDeviceIsCaughtBeforeTheServerIsAsked() async {
        flow.signIn(email: "pilot", password: "x")
        #expect(flow.error != nil)
        flow.signIn(email: "pilot@example.com", password: "")
        #expect(flow.error == "Enter your password.")
        await flow.settle()
        #expect(api.calls.isEmpty)
    }

    @Test func anOldShortPasswordStillGoesToTheServerWhichDecides() async {
        flow.signIn(email: "pilot@example.com", password: "short")
        await flow.settle()
        #expect(api.calls == ["login pilot@example.com short"])
    }

    @Test func aRefusalIsShownInTheServersWordsAndTheButtonComesBack() async {
        api.fail(with: refusal)
        flow.signIn(email: "pilot@example.com", password: "wrong")
        await flow.settle()
        #expect(flow.error == "Invalid email or password.")
        #expect(flow.errorDetail?.contains("401") == true)
        #expect(!flow.busy)
    }

    @Test func theDetailGoesWithTheError() async {
        api.fail(with: refusal)
        flow.signIn(email: "pilot@example.com", password: "wrong")
        await flow.settle()
        flow.dismissError()
        #expect(flow.error == nil && flow.errorDetail == nil)
        flow.signIn(email: "pilot@example.com", password: "wrong")
        await flow.settle()
        flow.signIn(email: "bad", password: "x")  // a local refusal replaces it, with no detail of its own
        #expect(flow.errorDetail == nil)
    }

    @Test func noSignalIsExplainedNotBlamedOnThePassword() async {
        api.fail(with: ApiError.network("offline", requestMayHaveBeenSent: false))
        flow.signIn(email: "pilot@example.com", password: "pw")
        await flow.settle()
        #expect(flow.error == "There is no connection to the server. Check your signal and try again.")
    }

    @Test func aSecondTapWhileARequestIsOutDoesNothing() async {
        api.hold()
        flow.signIn(email: "pilot@example.com", password: "pw")
        flow.signIn(email: "pilot@example.com", password: "pw")
        #expect(flow.busy)
        api.release()
        await flow.settle()
        #expect(api.calls.count == 1)
    }

    @Test func aGoogleSignInThatWasDismissedIsNotAnErrorOneThatFailedIs() async {
        flow.google(.cancelled)
        #expect(flow.error == nil && api.calls.isEmpty)
        flow.google(.failed("Google said no."))
        #expect(flow.error == "Google said no.")
        flow.google(.token("id-token"))
        await flow.settle()
        #expect(api.calls == ["google id-token"])
    }

    @Test func registeringGoesToCheckYourInboxWithTheAddressAndAWait() async {
        flow.register(name: " Test Pilot ", email: " new@example.com ")
        await flow.settle()
        #expect(api.calls == ["register Test Pilot new@example.com"])
        #expect(flow.route == .checkEmail(email: "new@example.com"))
        #expect(flow.resendCooldownSeconds == AuthFlow.resendSeconds)
    }

    @Test func aNameAndAnAddressAreBothNeeded() async {
        flow.register(name: " ", email: "new@example.com")
        #expect(flow.error != nil)
        flow.register(name: "Pilot", email: "nope")
        #expect(flow.error != nil)
        await flow.settle()
        #expect(api.calls.isEmpty)
    }

    @Test func aFailedRegistrationStaysOnTheForm() async {
        flow.open(.register)
        api.fail(with: ApiError(status: 400, message: "No."))
        flow.register(name: "Pilot", email: "new@example.com")
        await flow.settle()
        #expect(flow.route == .register)
        #expect(flow.error == "No.")
    }

    @Test func aLinkCannotBeAskedForAgainUntilTheWaitIsOverThenItCan() async {
        flow.register(name: "Pilot", email: "new@example.com")
        await flow.settle()
        flow.resend(email: "new@example.com")
        await flow.settle()
        #expect(api.calls.count == 1)  // still waiting
        for _ in 0..<AuthFlow.resendSeconds { await ticks.tick() }
        await flow.settleCooldown()
        #expect(flow.resendCooldownSeconds == 0)
        flow.resend(email: "new@example.com")
        await flow.settle()
        #expect(api.calls.last == "resend new@example.com")
        #expect(flow.notice?.contains("eligible") == true)
        #expect(flow.resendCooldownSeconds == AuthFlow.resendSeconds)
        flow.cancel()
    }

    @Test func followingTheVerificationLinkAndChoosingAPasswordCompletesIt() async {
        flow.open(.verify(token: "tok"))
        flow.verify(password: longPassword, confirmation: longPassword)
        await flow.settle()
        #expect(api.calls == ["verify tok \(longPassword)"])
        #expect(flow.completed)
    }

    @Test func aWeakOrMismatchedPasswordIsCaughtOnTheDevice() async {
        flow.open(.verify(token: "tok"))
        flow.verify(password: "short", confirmation: "short")
        #expect(flow.error != nil)
        flow.verify(password: longPassword, confirmation: longPassword + "!")
        #expect(flow.error != nil)
        await flow.settle()
        #expect(api.calls.isEmpty)
    }

    @Test func aLinkThatIsNoLongerGoodSaysSoAndIsNotMarkedComplete() async {
        flow.open(.verify(token: "old"))
        api.fail(with: ApiError(status: 400, message: ""))
        flow.verify(password: longPassword, confirmation: longPassword)
        await flow.settle()
        #expect(flow.error == "This verification link is invalid or has expired.")
        #expect(!flow.completed)
    }

    @Test func verifyingOrResettingWithNoLinkOpenDoesNothing() async {
        flow.verify(password: longPassword, confirmation: longPassword)
        flow.reset(password: longPassword, confirmation: longPassword)
        await flow.settle()
        #expect(api.calls.isEmpty)
    }

    @Test func askingForAResetLinkSaysTheSameThingForEveryAddress() async {
        flow.open(.forgot)
        flow.forgot(email: " someone@example.com ")
        await flow.settle()
        #expect(api.calls == ["forgot someone@example.com"])
        #expect(flow.resetRequested)
    }

    @Test func resettingUsesTheLinksTokenAndTheNewPassword() async {
        flow.open(.reset(token: "r1"))
        flow.reset(password: longPassword, confirmation: longPassword)
        await flow.settle()
        #expect(api.calls == ["reset r1 \(longPassword)"])
        #expect(flow.completed)
    }

    @Test func anExpiredResetLinkOffersNoCompletion() async {
        flow.open(.reset(token: "r1"))
        api.fail(with: ApiError(status: 400, message: ""))
        flow.reset(password: longPassword, confirmation: longPassword)
        await flow.settle()
        #expect(flow.error == "This reset link is invalid or has expired.")
        #expect(!flow.completed)
    }

    @Test func backGoesToTheSignInFromAnywhereAndSaysWhenThereIsNowhereToGo() {
        #expect(!flow.back())
        flow.open(.forgot)
        #expect(flow.back())
        #expect(flow.route == .signIn)
    }

    @Test func movingToAnotherScreenClearsWhatTheLastOneSaidAndKeepsTheAddress() async {
        api.fail(with: refusal)
        flow.signIn(email: "pilot@example.com", password: "pw")
        await flow.settle()
        flow.open(.forgot)
        #expect(flow.error == nil && flow.notice == nil)
        #expect(flow.email == "pilot@example.com")
    }

    @Test func aMessageFromOutsideIsShownOnTheSignIn() {
        flow.notify("Your session has ended. Sign in again.")
        #expect(flow.notice == "Your session has ended. Sign in again.")
    }

    @Test func aFinishedStepDoesNotStayFinishedWhenThePersonComesBack() async {
        flow.open(.reset(token: "r1"))
        flow.reset(password: longPassword, confirmation: longPassword)
        await flow.settle()
        flow.open(.signIn)
        flow.open(.reset(token: "r2"))
        #expect(!flow.completed)
    }

    @Test func aScreenThatGoesAwayWhileARequestIsOutLeavesNoErrorBehind() async {
        api.hold()
        api.fail(with: refusal)
        flow.signIn(email: "pilot@example.com", password: "pw")
        flow.cancel()
        api.release()
        await flow.settle()
        #expect(flow.error == nil && !flow.busy)
    }
}

/// Android's `AffiliationViewModelTest`.
@MainActor
struct AffiliationFlowTests {
    let api = FakeAuthApi()
    let flow: AffiliationFlow

    init() { flow = AffiliationFlow(api: api) }

    @Test func itStartsByAskingForAMilAddress() { #expect(flow.step == .email) }

    @Test func anAddressAlreadyPendingGoesStraightToTheCode() {
        flow.start(with: "pending@army.mil")
        #expect(flow.step == .code && flow.email == "pending@army.mil")
    }

    @Test func nothingPendingLeavesItAtTheAddress() {
        flow.start(with: nil)
        flow.start(with: "  ")
        #expect(flow.step == .email)
    }

    @Test func anAddressThatIsNotMilitaryIsRefusedOnTheDevice() async {
        flow.sendCode("me@gmail.com")
        await flow.settle()
        #expect(flow.error != nil && api.calls.isEmpty)
    }

    @Test func aCodeIsSentToTheTrimmedAddressAndTheCodeStepSaysWhereItWent() async {
        flow.sendCode("  me@army.mil ")
        await flow.settle()
        #expect(api.calls == ["mil me@army.mil"])
        #expect(flow.step == .code && flow.email == "me@army.mil" && flow.notice != nil)
    }

    @Test func aRefusalFromTheServerKeepsThePersonWhereTheyWere() async {
        api.fail(with: ApiError(status: 429, message: "Slow down."))
        flow.sendCode("me@army.mil")
        await flow.settle()
        #expect(flow.step == .email && flow.error == "Slow down.")
    }

    @Test func aCodeIsSentInCapitalsAsTheServersAlphabetIs() async {
        flow.verify(" ab12cd ")
        await flow.settle()
        #expect(api.calls == ["code AB12CD"])
    }

    @Test func noCodeIsNoRequest() async {
        flow.verify("  ")
        await flow.settle()
        #expect(flow.error != nil && api.calls.isEmpty)
    }

    @Test func aWrongCodeSaysSoAndCanBeTriedAgain() async {
        api.fail(with: ApiError(status: 400, message: ""))
        flow.verify("WRONG1")
        await flow.settle()
        #expect(flow.error == "That code is invalid or has expired.")
        api.fail(with: nil)
        flow.verify("RIGHT1")
        await flow.settle()
        #expect(flow.error == nil && api.calls.count == 2)
    }

    @Test func resendingGoesToTheSameAddressAndADifferentAddressStartsOver() async {
        flow.sendCode("me@army.mil")
        await flow.settle()
        flow.resend()
        await flow.settle()
        #expect(api.calls == ["mil me@army.mil", "mil me@army.mil"])
        flow.useDifferentAddress()
        #expect(flow.step == .email)
    }

    @Test func resendingWithNoAddressDoesNothing() async {
        flow.resend()
        await flow.settle()
        #expect(api.calls.isEmpty)
    }
}
