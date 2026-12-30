import AppIntents
import CoreAuth
import CoreDocuments
import DesignSystem
import FeatureAuth
import FeatureMap
import SwiftUI

/// The composition root (docs/IOS_PLAN.md §5): the shell's gate, and once nothing stands in the way the map and the frames over it.
/// The documents and the panels' contents join from I4.
@main
struct EZPZApp: App {
    @State private var map: MapStore
    @State private var display = DisplaySettings()
    @State private var services: AppServices
    @Environment(\.scenePhase) private var phase

    init() {
        let map = MapStore()
        _map = State(initialValue: map)
        let services = AppServices(map: map)
        _services = State(initialValue: services)
        AppDependencyManager.shared.add(dependency: services)
    }

    var body: some Scene {
        WindowGroup(id: "plan") {
            PlanningWindow { GateView(services: services, map: map, display: display) }
                .environment(services)
                .appTheme(night: display.night)
                .modifier(AppLife(services: services, phase: phase))
                .onOpenURL { services.open($0) }
                // A file or a link comes to the plan's window, never to a new one.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        // A document in a window of its own, beside the plan (iPad).
        WindowGroup(id: "document", for: DocumentKey.self) { $key in
            if let key {
                DocumentWindow(key: key, map: map).environment(services).appTheme(night: display.night)
                    // The plan's window may have been closed under this one, or not opened yet: the system brings each window back itself.
                    .modifier(AppLife(services: services, phase: phase))
                    .handlesExternalEvents(preferring: [], allowing: [])
            }
        }
        .handlesExternalEvents(matching: [])
    }
}

/// What the app does as it starts, as the way in changes, and as it comes to the front and goes to the back: the app's, whichever of its
/// windows is there to hear of it, and once however many are.
private struct AppLife: ViewModifier {
    let services: AppServices
    /// The app's, not one window's.
    let phase: ScenePhase

    func body(content: Content) -> some View {
        content
            .task { services.start() }
            .onChange(of: PackServices.gate(services.shell), initial: true) { _, gate in services.gateIs(gate) }
            .onChange(of: phase) { _, now in services.phaseIs(now) }
    }
}

/// What the shell says stands between the person and the app (`Gate`), drawn: Android's `AppRoot`.
struct GateView: View {
    let services: AppServices
    let map: MapStore
    let display: DisplaySettings

    var body: some View {
        let shell = services.shell
        switch shell.gate {
        case .starting: StartingScreen()
        case .updateRequired(let minimum): UpdateRequiredScreen(minimum: minimum)
        case .signedOut(let reason, let code):
            AuthScreens(flow: services.auth, server: AppInfo.debugServer)
                .onAppear { services.auth.notify(signedOutNotice(reason, code: code)) }
        case .needsAffiliation(let user):
            AffiliationScreen(flow: services.affiliation, user: user) { Task { await shell.signOut() } }
        case .dataBelongsToSomeoneElse(let user, let changes):
            DataConflictScreen(
                email: user.email, unsyncedChanges: changes, problem: shell.problem,
                onClear: { Task { await shell.clearOtherAccountsPlans() } }, onSignOut: { Task { await shell.signOut() } })
        case .ready(_, let maintenance, let tooOld, let serverBehind):
            RootView(map: map, display: display)
                .overlay(alignment: .bottom) {
                    let banners = ReadyBanners(maintenance: maintenance, tooOld: tooOld, serverBehind: serverBehind)
                    if !banners.isEmpty || services.databaseProblem {
                        VStack(spacing: 8) {
                            if services.databaseProblem {
                                Banner("This device's plans could not be opened, so nothing made now is kept.", kind: .error)
                            }
                            banners
                        }
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 120)
                    }
                }
        }
    }
}

/// Night mode, a device choice (Android's `DisplaySettings`), never saved with a plan or synced.
@MainActor @Observable
final class DisplaySettings {
    var night: Bool {
        didSet { UserDefaults.standard.set(night, forKey: "ezpz.night") }
    }

    init() { night = UserDefaults.standard.bool(forKey: "ezpz.night") }
}

/// What this build is, from its Info.plist, which Config/Version.xcconfig fills.
enum AppInfo {
    static var version: String { info("CFBundleShortVersionString") ?? "0.0.0" }
    static var build: String { info("CFBundleVersion") ?? "0" }

    /// The API majors this build talks, `EZPZ_API_MAJORS`.
    static var apiMajors: [Int] {
        (info("EZPZApiMajors") ?? "").split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Int($0) }
    }

    /// The server's root, `EZPZ_API_URL` (its own routes carry `/api`, as Android's `ezpz.apiUrl`).
    static var apiRoot: URL {
        info("EZPZApiURL").flatMap { URL(string: $0) } ?? URL(string: "https://prod-ezpz-api.mcfadd.in/")!
    }

    /// The server a debug build talks to, shown under the sign-in; none in a release.
    static var debugServer: String? {
        #if DEBUG
            "Server: \(apiRoot.absoluteString)"
        #else
            nil
        #endif
    }

    private static func info(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}
