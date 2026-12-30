import CoreNetwork
import CoreSync
import Synchronization
import Testing

@testable import CoreAuth

/// The server as the shell sees it: a session that changes when told to, and a config that answers or does not.
final class FakeBackend: ShellBackend, Sendable {
    private struct State {
        var auth: AuthState = .unknown
        var stored: AuthState
        var config: AppConfig?
        var refreshed: ApiUser?
        var listeners: [AsyncStream<AuthState>.Continuation] = []
        var log: [String] = []
    }
    private let box: Mutex<State>

    init(stored: AuthState, config: AppConfig? = AppConfig()) { box = Mutex(State(stored: stored, config: config)) }

    var log: [String] { box.withLock { $0.log } }
    var state: AuthState { box.withLock { $0.auth } }
    func serve(_ config: AppConfig?) { box.withLock { $0.config = config } }
    func onRefresh(_ user: ApiUser) { box.withLock { $0.refreshed = user } }

    func set(_ new: AuthState) {
        let listeners = box.withLock { s in
            s.auth = new
            return s.listeners
        }
        for listener in listeners { listener.yield(new) }
    }

    func states() -> AsyncStream<AuthState> {
        AsyncStream { continuation in
            let now = box.withLock { s in
                s.listeners.append(continuation)
                return s.auth
            }
            continuation.yield(now)
        }
    }

    func restore() async -> AuthState {
        let stored = box.withLock { s in
            s.log.append("restore")
            return s.stored
        }
        if state == .unknown { set(stored) }
        return state
    }

    func refreshUser() async throws -> ApiUser {
        let user = box.withLock { s in
            s.log.append("me")
            return s.refreshed
        }
        guard let user else { throw ApiError.network("no", requestMayHaveBeenSent: false) }
        set(.signedIn(user))
        return user
    }

    func config(fresh: Bool) async throws -> AppConfig {
        let config = box.withLock { s in
            s.log.append("config")
            return s.config
        }
        guard let config else { throw ApiError.network("no signal", requestMayHaveBeenSent: false) }
        return config
    }

    func logout() async -> Bool {
        box.withLock { $0.log.append("logout") }
        set(.signedOut(.notSignedIn, code: nil))
        return true
    }
}

actor FakeAccounts: AccountScope {
    var owner: Int?
    var unsynced = 0
    var wipes = 0
    init(owner: Int? = nil, unsynced: Int = 0) {
        self.owner = owner
        self.unsynced = unsynced
    }
    func ownership(_ userId: Int) -> Ownership {
        guard let owner else { return .unclaimed }
        return owner == userId ? .yours : .someoneElses(unsyncedChanges: unsynced)
    }
    func claim(_ userId: Int) { owner = userId }
    func wipe() {
        owner = nil
        unsynced = 0
        wipes += 1
    }
}

final class Calls: Sendable {
    private let list = Mutex<[String]>([])
    var all: [String] { list.withLock { $0 } }
    func add(_ call: String) { list.withLock { $0.append(call) } }
}

@MainActor
struct ShellTests {
    static let pilot = ApiUser(id: 7, email: "pilot@example.com", name: "Pilot")
    let calls = Calls()

    func shell(
        _ backend: FakeBackend, accounts: FakeAccounts = FakeAccounts(), minimum: InMemoryMinimumVersion = InMemoryMinimumVersion(),
        version: String = "0.1.0"
    ) -> AppShell {
        let calls = self.calls
        return AppShell(
            version: version, api: ApiSupport([1])!, backend: backend, accounts: accounts, minimum: minimum,
            hooks: ShellHooks(
                startSyncing: { calls.add("sync") }, signedOut: { calls.add("signed out") }, configured: { _ in calls.add("configured") }))
    }

    @Test func aLaunchReadsTheSessionClaimsAnUnclaimedDeviceAndSyncs() async {
        let backend = FakeBackend(stored: .signedIn(Self.pilot))
        backend.onRefresh(Self.pilot)
        let accounts = FakeAccounts()
        let shell = shell(backend, accounts: accounts)
        shell.start()
        await shell.settle()
        #expect(shell.gate == .ready(Self.pilot, maintenance: nil))
        #expect(await accounts.owner == 7)
        #expect(calls.all.contains("sync"))
        #expect(backend.log.contains("restore") && backend.log.contains("me"))
        shell.stop()
    }

    @Test func someoneElsesPlansAreNeitherShownNorSyncedUntilCleared() async {
        let backend = FakeBackend(stored: .signedIn(Self.pilot))
        let accounts = FakeAccounts(owner: 99, unsynced: 3)
        let shell = shell(backend, accounts: accounts)
        shell.start()
        await shell.settle()
        #expect(shell.gate == .dataBelongsToSomeoneElse(Self.pilot, unsyncedChanges: 3))
        #expect(!calls.all.contains("sync"))
        await shell.clearOtherAccountsPlans()
        #expect(shell.gate == .ready(Self.pilot, maintenance: nil))
        #expect(await accounts.wipes == 1)
        #expect(await accounts.owner == 7)
        #expect(calls.all.contains("sync"))
        shell.stop()
    }

    @Test func heldAtTheGateTouchesNothingOfTheAccountsAndAnApprovalLetsThemIn() async {
        var outside = Self.pilot
        outside.accessOk = false
        let backend = FakeBackend(stored: .signedIn(outside))
        let accounts = FakeAccounts()
        let shell = shell(backend, accounts: accounts)
        shell.start()
        await shell.settle()
        #expect(shell.gate == .needsAffiliation(outside))
        #expect(await accounts.owner == nil)
        // An administrator approves them; the app comes to the front and asks who they are.
        backend.onRefresh(Self.pilot)
        shell.cameToFront()
        await shell.settle()
        #expect(shell.gate == .ready(Self.pilot, maintenance: nil))
        #expect(await accounts.owner == 7)
        shell.stop()
    }

    @Test func anEndedSessionLeftByABackgroundRunSaysWhyAtLaunch() async {
        let backend = FakeBackend(stored: .signedOut(.sessionEnded, code: "session_expired"))
        let shell = shell(backend)
        shell.start()
        await shell.settle()
        #expect(shell.gate == .signedOut(.sessionEnded, code: "session_expired"))
        shell.stop()
    }

    @Test func signingOutRunsTheSignOutHookAndKeepsThePlans() async {
        let backend = FakeBackend(stored: .signedIn(Self.pilot))
        let accounts = FakeAccounts(owner: 7)
        let shell = shell(backend, accounts: accounts)
        shell.start()
        await shell.settle()
        await shell.signOut()
        await shell.settle()
        #expect(shell.gate == .signedOut(.notSignedIn, code: nil))
        #expect(calls.all.last == "signed out")
        #expect(await accounts.owner == 7)
        #expect(await accounts.wipes == 0)
        shell.stop()
    }

    @Test func theMinimumIsRememberedFirstAndAnUpdateComesBeforeEverything() async {
        let backend = FakeBackend(stored: .signedOut(.notSignedIn, code: nil), config: AppConfig(minAppVersion: .init(ios: "0.2.0")))
        let minimum = InMemoryMinimumVersion()
        let shell = shell(backend, minimum: minimum)
        shell.start()
        await shell.settle()
        #expect(minimum.remembered == "0.2.0")
        #expect(shell.gate == .updateRequired(minimum: "0.2.0"))
        #expect(!shell.mayGoOut)
        shell.stop()
    }

    @Test func noSignalAtLaunchOpensPlanningButTheMinimumLastHeardHoldsSendingBack() async {
        let backend = FakeBackend(stored: .signedIn(Self.pilot), config: nil)
        let shell = shell(backend, accounts: FakeAccounts(owner: 7), minimum: InMemoryMinimumVersion("0.2.0", apiMajors: [1]))
        shell.start()
        await shell.settle()
        #expect(shell.gate == .ready(Self.pilot, maintenance: nil, tooOld: true))
        #expect(!shell.mayGoOut)
        // Signal comes back with a lowered minimum.
        backend.serve(AppConfig(minAppVersion: .init(ios: "0.1.0")))
        shell.cameToFront()
        await shell.settle()
        #expect(shell.gate == .ready(Self.pilot, maintenance: nil))
        #expect(shell.mayGoOut)
        #expect(calls.all.contains("configured"))
        shell.stop()
    }

    @Test func aLinkOpensItsScreenAndAnInvitationIsKept() {
        let shell = shell(FakeBackend(stored: .signedOut(.notSignedIn, code: nil)))
        shell.open("https://ezpztac.app/?auth=reset&token=abc")
        #expect(shell.link == .reset(token: "abc"))
        shell.linkHandled()
        #expect(shell.link == nil)
        shell.open("https://ezpztac.app/?invite=" + String(repeating: "k", count: 43))
        #expect(shell.inviteToken == String(repeating: "k", count: 43))
        shell.open("https://evil.example/?auth=reset&token=x")
        #expect(shell.link == nil)
    }
}
