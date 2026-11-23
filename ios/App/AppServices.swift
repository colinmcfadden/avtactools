import CoreAuth
import CoreDatabase
import CoreMap
import CoreNetwork
import CoreSync
import FeatureMap
import Foundation
import UIKit

/// What the app is made of below its screens, made once at launch: the API client over the Keychain's session, the GRDB database in
/// Application Support (excluded from backup, as Android's `allowBackup=false`), the sync engine over both, and the shell that decides
/// what stands between the person and the app (AGENTS.md §17, *The shell's rules*).
@MainActor @Observable
final class AppServices {
    let client: ApiClient
    let database: AppDatabase
    let engine: SyncEngine
    let shell: AppShell
    let auth: AuthFlow
    let affiliation: AffiliationFlow
    /// The database could not be opened where it lives, so this launch keeps its plans in memory only.
    let databaseProblem: Bool
    private(set) var lastSync: SyncReport?
    private var syncing = false

    init(map: MapStore) {
        client = ApiClient(
            base: AppInfo.apiRoot, transport: URLSessionTransport(),
            clientInfo: ClientInfo.ios(version: AppInfo.version, build: Int(AppInfo.build)) ?? ClientInfo.ios(
                version: "0.0.0", build: nil)!,
            sessions: KeychainSessionStore())
        var problem = false
        let db: AppDatabase
        do { db = try AppDatabase(path: try Self.databasePath()) } catch {
            problem = true
            db = try! AppDatabase()  // in memory: planning still opens, and the person is told nothing is kept
        }
        database = db
        databaseProblem = problem
        engine = SyncEngine(
            api: ApiSyncApi(client: client), store: db.syncStore,
            deviceLabel: UIDevice.current.userInterfaceIdiom == .pad ? "this iPad" : "this iPhone")
        let api = ClientAuthApi(client)
        auth = AuthFlow(api: api)
        affiliation = AffiliationFlow(api: api)
        let support = ApiSupport(AppInfo.apiMajors) ?? ApiSupport([1])!
        let relay = Relay()
        shell = AppShell(
            version: AppInfo.version, api: support, backend: client, accounts: db.accountScope, minimum: StoredMinimumVersion(),
            hooks: ShellHooks(
                startSyncing: { await relay.services?.sync() },
                signedOut: { await relay.services?.signedOut() },
                configured: { config in await map.configure(mapboxToken: config.mapbox.publicToken, charts: Self.charts(config)) }))
        relay.services = self
    }

    func start() { shell.start() }

    /// The shell's hooks reach the services through this, made before the services are: a closure cannot capture `self` in `init`.
    @MainActor private final class Relay {
        weak var services: AppServices?
    }

    /// The app came to the front: the server's word on this version may have changed, and there may be changes to bring in.
    func cameToFront() {
        shell.cameToFront()
        if case .ready = shell.gate { Task { await sync() } }
    }

    /// One sync at a time, and none while the app may send nothing (below the minimum, or an API in common with nobody).
    func sync() async {
        guard !syncing, shell.mayGoOut, case .ready = shell.gate else { return }
        syncing = true
        defer { syncing = false }
        lastSync = await engine.sync()
    }

    private func signedOut() {
        affiliation.useDifferentAddress()
        auth.open(.signIn)
    }

    func open(_ url: URL) {
        shell.open(url.absoluteString)
        if let link = shell.link {
            auth.open(link)
            shell.linkHandled()
        }
    }

    /// `Application Support/ezpz.sqlite`, its folder kept out of iCloud and device backups.
    private static func databasePath() throws -> String {
        var folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "Database", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder.appending(path: "ezpz.sqlite").path
    }

    /// The charts' live build from the config, or none where it cannot be drawn (`VfrLive.of` decides).
    nonisolated static func charts(_ config: AppConfig) -> VfrLive? {
        guard let vfr = config.charts?.vfr else { return nil }
        return VfrLive.of(
            root: AppInfo.apiRoot.absoluteString, build: vfr.build, tiles: vfr.tiles, coverage: vfr.coverage, tileSize: vfr.tileSize,
            minZoom: vfr.minZoom, maxZoom: vfr.maxZoom, effective: vfr.effective, expires: vfr.expires, bounds: vfr.bounds,
            fallback: vfr.fallback)
    }
}
