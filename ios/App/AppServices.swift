import CoreAuth
import CoreDatabase
import CoreDocuments
import CoreGeo
import CoreMap
import CoreModel
import CoreNetwork
import CoreSync
import FeatureMap
import FeatureWorkspace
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
    /// The LZ/PZs: the open set, the one on the map, its analysis, weather, tools and aircraft.
    let lz: LzWorkspace
    /// The sets of routes: the open ones, the one on the map, its routes and their plans.
    let routes: RouteWorkspace
    /// The local points: the Library's sets, this session's, and the point held.
    let points: PointsWorkspace
    let measures: MeasuresWorkspace
    /// One undo across the LZ/PZ open and the set of routes open: the last thing done, wherever it was.
    let undo: UndoAcross
    /// The map overlays brought in for this session.
    let overlays: OverlayWorkspace
    /// The files brought in, waiting for the review.
    let imports: ImportQueue
    private let mapHandler: MapHandler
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
        // Every write to the records is heard, so the panels read the Library again when a sync or another screen changes it.
        let observed = ObservedSyncStore(db.syncStore)
        engine = SyncEngine(
            api: ApiSyncApi(client: client), store: observed,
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
        let records = SyncRepository(store: observed)
        let asks = ServicesSync { Task { @MainActor in await relay.services?.sync() } }
        let repository = DiagramRepository(sync: records, requests: asks)
        let session = DiagramSession.diagrams(repository)
        lz = LzWorkspace(
            repository: repository, session: session, open: OpenDiagrams(store: DefaultsIdList("ezpz.openDiagrams")),
            analysis: AnalysisService(api: client, session: session), weather: WeatherService(api: client, cache: WeatherFileCache()),
            aircraft: AircraftProfiles(
                sync: records, store: FileMasterProfiles(), source: client, choice: DefaultsAircraftChoice(), requests: asks))
        let routeRepository = RouteRepository(sync: records, requests: asks)
        let routeSession = RouteSession.routes(routeRepository)
        routes = RouteWorkspace(
            repository: routeRepository, session: routeSession, open: OpenRouteSets(store: DefaultsIdList("ezpz.openRouteSets")),
            planning: RoutePlanning(api: client, session: routeSession), aircraft: lz.aircraft, drawing: lz.drawing)
        routes.missionTemplate = { ExportTemplates.mission() }
        let points = PointsWorkspace(
            repository: PointSetRepository(sync: records, requests: asks), views: DefaultsPointViewStore("ezpz.pointSetViews"))
        self.points = points
        routes.localNames = { MainActor.assumeIsolated { points.names } }
        measures = MeasuresWorkspace(repository: routeRepository, mode: lz.drawing)
        undo = UndoAcross(
            sources: { [lz, routes] in [lz.undoSource, routes.undoSource] },
            draft: { [lz, routes] in
                if let draft = routes.sketching.draft { return UndoDraft(points: draft.points.count) { routes.undoPoint() } }
                if let draft = lz.boundary.draft { return UndoDraft(points: draft.points.count) { lz.boundary.removeLast() } }
                return nil
            })
        overlays = OverlayWorkspace()
        imports = ImportQueue()
        mapHandler = MapHandler(lz: lz, routes: routes, points: points, measures: measures, map: map)
        map.interaction = mapHandler
        relay.services = self
        Task { [lz] in
            for await kinds in observed.changes() where kinds.contains(.lz) || kinds.contains(.aircraft) { await lz.reload() }
        }
        Task { [routes, measures] in
            for await kinds in observed.changes() where kinds.contains(.route) || kinds.contains(.mission) {
                await routes.reload()
                await measures.reload()
            }
        }
        Task { [points] in
            for await kinds in observed.changes() where kinds.contains(.pointSet) { await points.reload() }
        }
        joinImports(map)
    }

    /// What the review brings each kind in by: a mission and a route file as a set of routes opened on the map (which goes to them),
    /// points to the Library or this session, an overlay for this session.
    private func joinImports(_ map: MapStore) {
        let routes = routes
        let points = points
        let overlays = overlays
        func show(_ center: LatLon, _ span: Double) { map.fly(to: center, zoom: MapZoom.fitting(center.lat, span)) }
        imports.bringMission = { name, bytes in
            guard let extent = await routes.importMission(fileName: name, bytes: bytes) else { return false }
            show(extent.center, extent.spanMeters)
            return true
        }
        imports.bringRoutes = { file, name in
            guard let extent = await routes.importRoutes(file, name: name) else { return false }
            show(extent.center, extent.spanMeters)
            return true
        }
        imports.bringPoints = { set, name, library in await points.bringIn(set, name: name, toLibrary: library) != nil }
        imports.bringOverlay = { overlay, name in
            overlays.add(overlay, name: name)
            if let b = overlay.bounds {
                let center = LatLon(lat: (b.north + b.south) / 2, lon: (b.east + b.west) / 2)
                let span = max(b.north - b.south, (b.east - b.west) * cos(center.lat * .pi / 180)) * 111_320
                show(center, span)
            }
            return true
        }
    }

    /// Files another app opened with this one, or the person picked or dropped: read now, while the grant lasts, and held for the review.
    func bringIn(_ urls: [URL]) {
        var files: [(name: String, bytes: Data)] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > ImportQueue.maxBytes {
                imports.refusedNote = "\(url.lastPathComponent) was left out: it is over 32 MB."
                continue
            }
            if let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) { files.append((url.lastPathComponent, bytes)) }
        }
        guard !files.isEmpty else { return }
        Task { await imports.add(files) }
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

    /// Once the person is in: the LZ/PZ that was on the map comes back, and the admin's airframes are asked for quietly.
    func planningOpened() async {
        await lz.restore()
        await routes.restore()
        await measures.restore()
        await points.reload()
        await lz.aircraft.refreshQuietly()
    }

    private func signedOut() async {
        await lz.signedOut()
        await routes.signedOut()
        points.signedOut()
        measures.signedOut()
        overlays.signedOut()
        imports.signedOut()
        SharedFiles.clearAll()
        affiliation.useDifferentAddress()
        auth.open(.signIn)
    }

    func open(_ url: URL) {
        // A file another app opened with this one: never an address the auth flow reads.
        if url.isFileURL {
            bringIn([url])
            return
        }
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
