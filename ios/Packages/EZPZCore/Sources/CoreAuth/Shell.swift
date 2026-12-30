import CoreNetwork
import CoreSync
import Foundation
import Observation

/// What the shell asks of the server: `ApiClient` in the app, a fake in tests.
public protocol ShellBackend: Sendable {
    var state: AuthState { get }
    func states() -> AsyncStream<AuthState>
    func restore() async -> AuthState
    func refreshUser() async throws -> ApiUser
    func config(fresh: Bool) async throws -> AppConfig
    func logout() async -> Bool
}

extension ApiClient: ShellBackend {}

/// What the shell has the rest of the app do as sessions come and go.
public struct ShellHooks: Sendable {
    /// The device's plans are this account's: sync now, and now and then.
    public var startSyncing: @Sendable () async -> Void
    /// Signed out: stop syncing, close what is open, clear what must not stay for the next person. The plans stay.
    public var signedOut: @Sendable () async -> Void
    /// The config was read: hand its Mapbox token and charts to the map.
    public var configured: @Sendable (AppConfig) async -> Void

    public init(
        startSyncing: @escaping @Sendable () async -> Void = {}, signedOut: @escaping @Sendable () async -> Void = {},
        configured: @escaping @Sendable (AppConfig) async -> Void = { _ in }
    ) {
        self.startSyncing = startSyncing
        self.signedOut = signedOut
        self.configured = configured
    }
}

/// The app's shell: who is signed in, whose plans are on the device, what the server said of this version, and so what stands
/// between the person and the app (`gate`). Android's `AppViewModel`, as far as I2 goes (no packs, notifications or documents yet).
@MainActor @Observable
public final class AppShell {
    public private(set) var config: AppConfig?
    public private(set) var auth: AuthState = .unknown
    public private(set) var ownership: Ownership?
    /// An emailed sign-in link the app was opened with, for the sign-in screens; cleared once handled.
    public private(set) var link: AuthRoute?
    /// An invitation's token, kept until the person can open packs (`PackServices.invite`).
    public private(set) var inviteToken: String?
    /// Why the last clearing of another account's plans failed, if it did.
    public private(set) var problem: String?

    public let version: String
    let api: ApiSupport
    let backend: any ShellBackend
    let accounts: any AccountScope
    let minimum: any MinimumVersion
    let hooks: ShellHooks
    private var watching: Task<Void, Never>?
    private var configLook: Task<Void, Never>?
    private var minimumSeen: (String?, [Int]?) = (nil, nil)

    public init(
        version: String, api: ApiSupport, backend: any ShellBackend, accounts: any AccountScope, minimum: any MinimumVersion,
        hooks: ShellHooks = ShellHooks()
    ) {
        self.version = version
        self.api = api
        self.backend = backend
        self.accounts = accounts
        self.minimum = minimum
        self.hooks = hooks
        minimumSeen = (minimum.remembered, minimum.rememberedApi)
    }

    public var gate: Gate {
        gateFor(
            config: config, auth: auth, ownership: ownership, version: version, remembered: minimumSeen.0, rememberedApi: minimumSeen.1,
            api: api)
    }

    /// Whether the app may send anything now (`holdsBack`): what the sync goes by before it sends.
    public var mayGoOut: Bool { !holdsBack(version, minimum: minimumSeen.0, served: minimumSeen.1, api: api) }

    /// At launch: read the session, look at the config, and follow every change of who is signed in.
    public func start() {
        guard watching == nil else { return }
        lookAtConfig()
        watching = Task {
            let restored = await backend.restore()
            if case .signedIn = restored { _ = try? await backend.refreshUser() }
            var last: AuthState?
            for await state in backend.states() {
                // Whose plans these are is worked out once for each account that signs in, and again if the gate changes for it.
                if let last, Self.sameAccount(last, state) {
                    auth = state
                    continue
                }
                last = state
                await onAuth(state)
            }
        }
    }

    public func stop() {
        watching?.cancel()
        watching = nil
    }

    static func sameAccount(_ a: AuthState, _ b: AuthState) -> Bool {
        switch (a, b) {
        case (.signedIn(let x), .signedIn(let y)): x.id == y.id && x.accessOk == y.accessOk
        default: a == b
        }
    }

    private func onAuth(_ state: AuthState) async {
        ownership = nil
        auth = state
        guard case .signedIn(let user) = state else {
            // An invitation link waits for whoever signs in next, as the web keeps it for the tab.
            if case .signedOut = state { await hooks.signedOut() }
            return
        }
        guard user.accessOk else { return }  // held at the gate: nothing of this account is touched yet
        do {
            var owner = try await accounts.ownership(user.id)
            if owner == .unclaimed {
                try await accounts.claim(user.id)
                owner = .yours
            }
            guard auth == state else { return }  // signed out meanwhile
            ownership = owner
            if owner == .yours { await hooks.startSyncing() }
        } catch {
            problem = "This device's saved plans could not be read."
        }
    }

    /// Each time the app comes to the front: the server's word on this version may have changed, and an administrator may have let
    /// the person through the gate meanwhile.
    public func cameToFront() {
        lookAtConfig()
        if case .signedIn = auth { refreshing = Task { _ = try? await backend.refreshUser() } }
    }

    private var refreshing: Task<Void, Never>?

    private func lookAtConfig() {
        if configLookRunning { return }
        configLookRunning = true
        configLook = Task {
            await loadConfig()
            configLookRunning = false
        }
    }

    private var configLookRunning = false

    /// Asks the server for its config. Offline, nothing is blocked for want of one, and the minimum last heard stands.
    public func loadConfig() async {
        guard let fetched = try? await backend.config(fresh: true) else { return }
        minimum.remember(fetched.minAppVersion.ios, apiMajors: fetched.servedApiMajors)  // first: everything that sends goes by it
        minimumSeen = (fetched.minAppVersion.ios, fetched.servedApiMajors)
        config = fetched
        await hooks.configured(fetched)
    }

    /// The person chose to clear the other account's plans from this device and carry on with their own.
    public func clearOtherAccountsPlans() async {
        guard case .signedIn(let user) = auth else { return }
        do {
            try await accounts.wipe()
            try await accounts.claim(user.id)
            ownership = .yours
            problem = nil
            await hooks.startSyncing()
        } catch {
            problem = "The plans on this device could not be cleared."
        }
    }

    public func signOut() async { _ = await backend.logout() }

    /// An address the app was opened with: an emailed sign-in link opens its screen; an invitation is kept until the person can open
    /// packs. Anything else is ignored.
    public func open(_ url: String?) {
        if let route = AuthLinks.parse(url) { link = route }
        if let token = InviteLinks.parse(url) { inviteToken = token }
    }

    public func linkHandled() { link = nil }

    /// The invitation `token` is done with: accepted, or refused for good. One opened since stays.
    public func inviteHandled(_ token: String) { if inviteToken == token { inviteToken = nil } }

    /// Waits for the work under way, for tests.
    public func settle() async {
        await configLook?.value
        await refreshing?.value
        for _ in 0..<20 { await Task.yield() }
    }
}
