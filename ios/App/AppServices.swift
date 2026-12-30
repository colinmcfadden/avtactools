import CoreAuth
import CoreDatabase
import CoreDocuments
import CoreGeo
import CoreMap
import CoreMissionPacks
import CoreModel
import CoreNetwork
import CoreSync
import FeatureMap
import FeatureWorkspace
import Foundation
import SwiftUI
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
    /// The threats: the sets open on the map, their masks, the form, and their files.
    let threats: ThreatsWorkspace
    /// One undo across the LZ/PZ open and the set of routes open: the last thing done, wherever it was.
    let undo: UndoAcross
    /// The map overlays brought in for this session.
    let overlays: OverlayWorkspace
    /// Send to ForeFlight: the open mission as one content pack.
    let foreFlight: ForeFlightWorkspace
    /// The mission as one picture, made by the server from the pieces drawn here.
    let missionOverlay: MissionOverlayMaker
    /// The files brought in, waiting for the review.
    let imports: ImportQueue
    /// The mission packs: the engine, the open pack in the editors, and their screens.
    let packs: PackServices
    /// The documents: the Library's, the open pack's, and their files on this device.
    let documents: DocumentsWorkspace
    /// The last phase and pack gate told, by whichever window told it.
    @ObservationIgnored private var phase: ScenePhase?
    @ObservationIgnored private var packGate: PackServices.Gate?
    /// The one window the plan is in (`PlanningWindow`).
    var planningWindow: UUID?
    private let mapHandler: MapHandler
    /// The database could not be opened where it lives, so this launch keeps its plans in memory only.
    let databaseProblem: Bool
    private(set) var lastSync: SyncReport?
    private var syncing = false
    /// Asked for while one ran: it goes again, since what asked may have come too late for it.
    private var syncAgain = false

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
        let relay = Hook()
        shell = AppShell(
            version: AppInfo.version, api: support, backend: client, accounts: db.accountScope, minimum: StoredMinimumVersion(),
            hooks: ShellHooks(
                startSyncing: { await relay.services?.sync() },
                signedOut: { await relay.services?.signedOut() },
                configured: { config in
                    await map.configure(mapboxToken: config.mapbox.publicToken, charts: Self.charts(config))
                    await MainActor.run { relay.services?.documents.converts = config.services.documentConversion }
                }))
        let records = SyncRepository(store: observed)
        let asks = ServicesSync { Task { @MainActor in await relay.services?.sync() } }
        // The packs' engine comes before the editors, whose sessions send a pack's items to its stores and the rest to the Library.
        func has(_ features: String...) -> @Sendable () async -> Bool {
            { await MainActor.run { features.allSatisfy { relay.services?.shell.auth.user?.hasFeature($0) == true } } }
        }
        let keeper = LibraryPackKeeper(
            store: observed, keepsBriefs: has("mission_brief"), keepsThreats: has("threats", "cloud_save"))
        let packEngine = PackEngine(
            api: ApiPackApi(client), store: db.packStore, keeper: keeper, requestBackgroundDrain: { asks.requestSync() })
        let packItems = PackWorkspace.Stores(engine: packEngine, store: db.packStore)
        let repository = DiagramRepository(sync: records, requests: asks)
        let session = DiagramSession.diagrams(repository, packs: packItems.lz)
        lz = LzWorkspace(
            repository: repository, session: session, open: OpenDiagrams(store: DefaultsIdList("ezpz.openDiagrams")),
            analysis: AnalysisService(api: client, session: session), weather: WeatherService(api: client, cache: WeatherFileCache()),
            aircraft: AircraftProfiles(
                sync: records, store: FileMasterProfiles(), source: client, choice: DefaultsAircraftChoice(), requests: asks))
        let routeRepository = RouteRepository(sync: records, requests: asks)
        let routeSession = RouteSession.routes(routeRepository, packs: packItems.routes)
        routes = RouteWorkspace(
            repository: routeRepository, session: routeSession, open: OpenRouteSets(store: DefaultsIdList("ezpz.openRouteSets")),
            planning: RoutePlanning(api: client, session: routeSession), aircraft: lz.aircraft, drawing: lz.drawing)
        lz.shownRoutes = { [routes] in routes.session.active?.routes ?? [] }
        routes.missionTemplate = { ExportTemplates.mission() }
        let points = PointsWorkspace(
            repository: PointSetRepository(sync: records, requests: asks), views: DefaultsPointViewStore("ezpz.pointSetViews"))
        self.points = points
        routes.localNames = { MainActor.assumeIsolated { points.names } }
        measures = MeasuresWorkspace(
            repository: routeRepository, mode: lz.drawing, packSession: .routes(routeRepository, packs: packItems.measures))
        let threatStore = ThreatStore(
            vault: SealedThreatVault(url: Self.threatFile(), key: { ThreatKey.read() }),
            library: ThreatSetRepository(sync: records, requests: asks), open: OpenDiagrams(store: DefaultsIdList("ezpz.openThreatSets")))
        let threatDisplay = ThreatDisplay(
            rings: DefaultsIdList("ezpz.threatRingsOff"), masks: DefaultsIdList("ezpz.threatMasksOff"))
        threats = ThreatsWorkspace(
            store: threatStore, masks: ThreatMasks(api: client, store: threatStore, display: threatDisplay), display: threatDisplay,
            api: client,
            writeThs: { threats, now in
                guard let template = ExportTemplates.threats() else { throw CocoaError(.fileNoSuchFile) }
                return try ThsWriter.build(threats, now: now, template: template)
            })
        packs = PackServices(
            client: client,
            workspace: PackWorkspace(
                engine: packEngine, keeper: keeper, stores: packItems, lz: lz, routes: routes, measures: measures, threats: threatStore,
                threatsOn: { relay.services?.shell.auth.user?.hasFeature("threats") == true }), keeper: keeper, records: records,
            sync: { asks.requestSync() }, upload: { await relay.services?.upload($0) ?? Uploaded(ran: false) })
        documents = DocumentsWorkspace(
            api: ApiDocumentApi(client), sync: records, requests: asks,
            files: DocumentFiles(dir: Self.documentsFolder(), source: ApiDocumentFileSource(client)))
        undo = UndoAcross(
            sources: { [lz, routes] in [lz.undoSource, routes.undoSource] },
            draft: { [lz, routes] in
                if let draft = routes.sketching.draft { return UndoDraft(points: draft.points.count) { routes.undoPoint() } }
                if let draft = lz.boundary.draft { return UndoDraft(points: draft.points.count) { lz.boundary.removeLast() } }
                return nil
            })
        overlays = OverlayWorkspace()
        foreFlight = ForeFlightWorkspace(lz: lz, routes: routes, measures: measures, points: points, threats: threats)
        foreFlight.drawCard = { [lz] diagram, form in
            guard let t = diagram.target else { throw CocoaError(.featureUnsupported) }
            let target = LatLon(lat: t.lat, lon: t.lon)
            let area = CaptureArea(
                around: target, scale: CaptureArea.scale(around: target, holding: DiagramGeometry.boundary(diagram)))
            let picture = try await CardCapture.picture(of: map, area: area, lz: lz.cardContent(of: diagram))
            guard let page = LzCardPdf.draw(form, jpeg: picture.jpeg) else { throw CocoaError(.fileReadCorruptFile) }
            return page
        }
        missionOverlay = MissionOverlayMaker(api: client)
        imports = ImportQueue()
        mapHandler = MapHandler(lz: lz, routes: routes, points: points, measures: measures, threats: threats, map: map)
        map.interaction = mapHandler
        mapHandler.pointing = { [packs] in packs.point($0) }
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
        Task { [threats] in
            for await kinds in observed.changes() where kinds.contains(.threatSet) { await threats.reload() }
        }
        Task { [documents] in
            for await kinds in observed.changes() where kinds.contains(.document) { await documents.reload() }
        }
        joinImports(map)
        joinDocuments(map)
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
        let threats = threats
        imports.threatsPlace = { threats.offered ? (threats.store.saves ? .library : .device) : nil }
        imports.bringThreats = { brought, name in
            guard threats.bringIn(brought, name: name) != nil else { return false }
            if let (center, span) = Self.extent(brought) { show(center, span) }
            return true
        }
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

    /// Where threats lie and how much ground to show for them, in metres: their own spread and the longest of their rings.
    nonisolated static func extent(_ threats: [Threat]) -> (LatLon, Double)? {
        let lats = threats.map(\.lat)
        let lons = threats.map(\.lon)
        guard let south = lats.min(), let north = lats.max(), let west = lons.min(), let east = lons.max() else { return nil }
        let center = LatLon(lat: (south + north) / 2, lon: (west + east) / 2)
        let spread = max(north - south, (east - west) * cos(center.lat * .pi / 180)) * 111_320
        let reach = threats.flatMap(\.radars).map(\.rangeNmi).max() ?? 0
        return (center, spread + 2 * reach * 1_852)
    }

    /// Takes the map to a set of threats just opened.
    func show(threatSet id: String, on map: MapStore) {
        guard let set = threats.store.sets.first(where: { $0.id == id }), let (center, span) = Self.extent(set.entries.map(\.threat))
        else { return }
        map.fly(to: center, zoom: MapZoom.fitting(center.lat, span))
    }

    /// Files another app opened with this one, or the person picked or dropped: read now, while the grant lasts, and held for the review.
    func bringIn(_ urls: [URL], prefer: ImportDestination? = nil) {
        var files: [(name: String, bytes: Data)] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                // A copy the system put in our inbox for this: read, it goes, so nothing about a mission waits there to be backed up.
                if url.pathComponents.contains("Inbox") { try? FileManager.default.removeItem(at: url) }
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > ImportQueue.maxBytes {
                imports.refusedNote = "\(url.lastPathComponent) was left out: it is over 32 MB."
                continue
            }
            if let bytes = try? Data(contentsOf: url, options: []) { files.append((url.lastPathComponent, bytes)) }
        }
        guard !files.isEmpty else { return }
        Task { await imports.add(files, prefer: prefer) }
    }

    func start() { shell.start() }

    /// The shell's hooks reach the services through this, made before the services are: a closure cannot capture `self` in `init`.
    @MainActor private final class Hook {
        weak var services: AppServices?
    }

    /// The app came to the front: the server's word on this version may have changed, and there may be changes to bring in.
    func phaseIs(_ now: ScenePhase) {
        guard now != phase else { return }
        phase = now
        if now == .active { cameToFront() }
        if now == .background { wentToBack() }
    }

    func gateIs(_ gate: PackServices.Gate) {
        guard gate != packGate else { return }
        packGate = gate
        packs.apply(gate)
    }

    func cameToFront() {
        shell.cameToFront()
        SharedFiles.clearPast()
        packs.foreground(true)
        // A pack paused for the account's sake is asked again.
        packs.apply(PackServices.gate(shell))
        if case .ready = shell.gate { Task { await sync() } }
    }

    /// The app went to the back, where the system may end it without warning: what is open is written now, a pack's items into its queue.
    func wentToBack() {
        let task = UIApplication.shared.beginBackgroundTask()
        Task {
            await lz.flush()
            await routes.flush()
            try? await packs.workspace.flushOpen()
            await threats.store.flush()
            packs.foreground(false)
            if case .ready = shell.gate { await sync() }
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// The Library in a line, for the switcher.
    var libraryTally: String {
        let lines = measures.ids
        let counts = [
            (lz.library.count, "LZ/PZ"), (routes.library.count { !lines.contains($0.uuid) }, "route set"),
            (points.library.count, "point set"),
        ].filter { $0.0 > 0 }
        let words = counts.map { $0.1 == "LZ/PZ" ? "\($0.0) LZ/PZ" : PackPanelWords.count($0.0, $0.1) }.joined(separator: " · ")
        return words.isEmpty ? "Your own plans, on every device you sign in on" : words
    }

    /// One sync at a time, and none while the app may send nothing (below the minimum, or an API in common with nobody). The packs' edits
    /// go first: what a pack refused becomes a record of the Library's, which then goes up with it.
    func sync() async {
        guard !syncing else {
            syncAgain = true
            return
        }
        guard shell.mayGoOut, case .ready = shell.gate else { return }
        syncing = true
        defer { syncing = false }
        repeat {
            syncAgain = false
            await packs.drain()
            lastSync = await engine.sync()
        } while syncAgain && shell.mayGoOut && shell.auth.user != nil
    }

    /// Sends the Library's waiting changes for `user` before one of its items is copied into a pack; one already running is waited for.
    private func upload(_ user: Int) async -> Uploaded {
        for _ in 0..<40 {
            guard shell.auth.user?.id == user, shell.mayGoOut, case .ready = shell.gate else { return Uploaded(ran: false) }
            let report = await engine.send()
            if !report.skipped { return Uploaded(ran: true, report: report) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return Uploaded(ran: false)
    }

    /// Once the person is in: the LZ/PZ that was on the map comes back, and the admin's airframes are asked for quietly.
    func planningOpened() async {
        await lz.restore()
        await routes.restore()
        await measures.restore()
        await points.reload()
        await threatsAllowed()
        await documentsAllowed()
        await lz.aircraft.refreshQuietly()
    }

    /// What a shortcut asked for, for the map's screen to do.
    enum Asked: Equatable {
        case mission
        case route(RouteWorkspace.OpenRoute)
    }
    var asked: Asked?

    /// Waits until the person is in, for a shortcut that may have started the app; what stands in the way, in words.
    func readyForShortcut() async throws {
        shell.start()
        for _ in 0..<150 where shell.gate == .starting { try await Task.sleep(for: .milliseconds(100)) }
        guard case .ready = shell.gate else { throw ShortcutError.notReady }
        guard mayExport else { throw ShortcutError.noExports }
    }

    var mayExport: Bool { shell.auth.user?.hasFeature("exports") == true }

    /// The open LZ/PZ's card picture, round its target, drawn from what the map shows.
    func cardPicture(scale: Double, of map: MapStore) async throws -> CardPicture {
        guard let target = lz.session.active?.target else { throw CocoaError(.featureUnsupported) }
        return try await CardCapture.picture(
            of: map, area: CaptureArea(around: LatLon(lat: target.lat, lon: target.lon), scale: scale))
    }

    /// What the account may do with threats, for the frame to ask again when it changes.
    var threatFeatures: [Bool] {
        shell.auth.user.map { [$0.hasFeature("threats"), $0.hasFeature("cloud_save")] } ?? []
    }

    /// Whose threats these are, and what that account may do with them: once the person is in, and again when an admin changes it.
    func threatsAllowed() async {
        guard let user = shell.auth.user else { return }
        await threats.opened(
            account: String(user.id), threats: user.hasFeature("threats"), cloudSave: user.hasFeature("cloud_save"))
    }

    private func signedOut() async {
        await packs.signedOut()
        await lz.signedOut()
        await routes.signedOut()
        points.signedOut()
        measures.signedOut()
        await threats.signedOut()
        await documents.signedOut()
        overlays.signedOut()
        missionOverlay.signedOut()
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

    /// Where an account that cannot save threats keeps them, sealed (`SealedThreatVault` keeps it out of backups).
    private static func threatFile() -> URL {
        let folder =
            (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return folder.appending(path: "Threats", directoryHint: .isDirectory).appending(path: "threats.bin")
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
