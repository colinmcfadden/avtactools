import CoreDocuments
import CoreJS
import CoreMissionPacks
import CoreMissionPacksTesting
import CoreModel
import CoreNetwork
import CoreSync
import Foundation
import Testing

/// Sam B.'s device with OP DK, Colin M.'s mission pack in which Sam is an editor, open in the editors as the app has them: the workspaces
/// of the panels joined to a real `PackEngine` over `FakePackServer` (the server's rules) and the device's copy in memory (Android's
/// `PackEditorRig`). Time is a clock moved by hand: a change made here is sent once it has been still for the session's pause, and Colin's
/// changes from his own device (`theirs`) are heard when the pack is next asked what is new. `other` is a second device beside it.
@MainActor
final class PackRig {
    static let colin = PackUser(id: 1, name: "Colin M.")
    static let sam = PackUser(id: 2, name: "Sam B.")
    static let pack = "p-1"
    static let item = "lz-1"
    static let local = PackRef.localId(pack, item)
    /// The session's pause before a save, and a moment more.
    static let still = 601

    let me: PackUser
    let time: HandClock
    let server: FakePackServer
    let copy: InMemoryPackStore
    let keeper = RecordingKeeper()
    let engine: PackEngine
    let lz: LzWorkspace
    let routes: RouteWorkspace
    let measures: MeasuresWorkspace
    let threats: ThreatStore
    let threatIds = InMemoryIdListStore()
    let sync: SyncRepository
    let workspace: PackWorkspace
    let counting: CountingApi
    var threatsOn = true
    private(set) var notices: [PackNotice] = []
    private var listening: Task<Void, Never>?

    init(server: FakePackServer? = nil, me: PackUser = PackRig.sam, time: HandClock? = nil, live: String? = nil) {
        self.me = me
        let time = time ?? HandClock()
        self.time = time
        let server = server ?? FakePackServer(liveUrl: live)
        self.server = server
        server.person(Self.colin.id, Self.colin.name)
        server.person(Self.sam.id, Self.sam.name)
        let copy = InMemoryPackStore()
        self.copy = copy
        counting = CountingApi(server)
        var made = 0
        engine = PackEngine(
            api: counting, store: copy, keeper: keeper, clock: time.clock,
            newId: {
                made += 1
                return "op-\(me.id)-\(made)-\(UUID().uuidString.prefix(6))"
            })
        let env = environment()
        let stores = PackWorkspace.Stores(engine: engine, store: copy, env: env)
        let wait: @Sendable (Duration) async throws -> Void = { try await time.sleep(Int($0 / .milliseconds(1))) }
        let ids = CountingIds()
        let sync = SyncRepository(store: ObservedSyncStore(InMemorySyncStore()), ids: ids, clock: { "2026-12-30T12:00:00Z" })
        self.sync = sync
        let defaults = UserDefaults(suiteName: "pack-\(UUID().uuidString)")!
        let diagrams = DiagramRepository(sync: sync, env: env)
        let library = DiagramSession.diagrams(diagrams, packs: stores.lz, wait: wait)
        let offline = ApiError.network("No connection.", requestMayHaveBeenSent: false)
        let aircraft = AircraftProfiles(
            sync: sync, store: InMemoryMasterProfileStore(), source: StubMaster([]), choice: InMemoryAircraftChoice())
        lz = LzWorkspace(
            repository: diagrams, session: library, open: OpenDiagrams(store: InMemoryIdListStore()),
            analysis: AnalysisService(api: StubTerrain(field: .failure(offline), slope: .failure(offline)), session: library),
            weather: WeatherService(api: StubWeather(.failure(offline)), cache: InMemoryWeatherCache()), aircraft: aircraft,
            defaults: defaults)
        let sets = RouteRepository(sync: sync, newId: { ids.newUuid() })
        let session = RouteSession.routes(sets, packs: stores.routes, wait: wait)
        routes = RouteWorkspace(
            repository: sets, session: session, open: OpenRouteSets(store: InMemoryIdListStore()),
            planning: RoutePlanning(api: StubPlanning(), session: session), aircraft: aircraft, drawing: lz.drawing, defaults: defaults)
        measures = MeasuresWorkspace(
            repository: sets, mode: lz.drawing, packSession: .routes(sets, packs: stores.measures, wait: wait), defaults: defaults)
        threats = ThreatStore(
            vault: InMemoryThreatVault(), library: ThreatSetRepository(sync: sync, newId: { ids.newUuid() }),
            open: OpenDiagrams(store: threatIds), clock: { 1000 }, wait: wait)
        var on: () -> Bool = { true }
        workspace = PackWorkspace(
            engine: engine, keeper: keeper, stores: stores, lz: lz, routes: routes, measures: measures, threats: threats,
            threatsOn: { on() })
        on = { [weak self] in self?.threatsOn ?? true }
        let said = workspace.notices.values()
        listening = Task { [weak self] in for await notice in said { self?.notices.append(notice) } }
    }

    deinit { listening?.cancel() }

    /// Another device on the same server and clock.
    func other(_ who: PackUser = PackRig.colin) -> PackRig { PackRig(server: server, me: who, time: time) }

    func pack(_ uuid: String = PackRig.pack, name: String = "OP DK", _ items: [JSONObject]) throws {
        server.createPack(uuid, name, owner: Self.colin.id, members: [(Self.sam.id, "editor")])
        if !items.isEmpty { try server.elsewhere(uuid, Self.colin.id, items) }
    }

    /// Signed in with Mission Packs on.
    func start() async throws {
        try await workspace.enable(me)
        await time.settle()
    }

    func openPack(_ uuid: String = PackRig.pack) async {
        let opening = Task { await workspace.openPack(uuid) }
        await time.settle()
        #expect(await opening.value == .done)
        await time.settle()
    }

    func openItem(_ item: String = PackRig.item) async {
        #expect(await workspace.openItem(item), "opened \(item)")
        await time.settle()
    }

    /// OP DK open (with LZ HAWK in it by default), and `open` in its editor.
    func opened(_ open: String = PackRig.item, _ items: [JSONObject]? = nil) async throws {
        try pack(PackRig.pack, items ?? [Self.create(Self.item, "lz", "LZ HAWK", Self.hawk)])
        try await start()
        await openPack()
        await openItem(open)
    }

    func advance(_ ms: Int) async {
        await time.advance(ms)
        #expect(!counting.runaway, "the editor and the pack never settle")
    }

    /// `ops` made by Colin on his own device, then the pack asked at once what is new.
    func theirs(_ ops: JSONObject...) async throws {
        try server.elsewhere(Self.pack, Self.colin.id, ops)
        await hear()
    }

    func hear() async {
        engine.refresh()
        await time.settle()
        #expect(!counting.runaway, "the editor and the pack never settle")
    }

    func finish() async {
        server.finish(Self.pack, by: Self.colin.id)
        await hear()
    }

    /// Every batch this device sent, each its operations without their ids.
    var sent: [[JSONObject]] {
        counting.batches.map { batch in batch["ops"]!.arrayValue!.map { $0.objectValue!.removing("client_op_id") } }
    }
    var sentLines: [String] { sent.flatMap { $0 }.compactMap { $0["summary"]?.stringValue } }

    var doc: Diagram { lz.session.active! }
    func helicopter(_ index: Int) -> JSONTree { doc.graphics.helicopters[index] }
    func serverData(_ item: String = PackRig.item) -> JSONTree { server.data(Self.pack, item)! }
    func serverHelicopter(_ index: Int) -> JSONTree { serverData()["graphics"]!["helicopters"]!.arrayValue![index] }
    var refusals: [PackNotice] { notices.filter { if case .refused = $0 { true } else { false } } }

    func editHelicopter(_ id: Double, _ patch: String, _ coalesce: String? = nil) {
        lz.session.edit("Move", coalesce: coalesce) { DiagramOps.patchGraphic($0, "helicopters", .number(id), .object(op(patch))) }
    }

    static func create(_ item: String, _ kind: String, _ name: String, _ data: JSONObject) -> JSONObject {
        JSONObject([
            ("type", .string("item.create")), ("item", .string(item)), ("kind", .string(kind)), ("name", .string(name)),
            ("data", .object(data)),
        ])
    }

    static let hawk = op(
        """
        {"schemaVersion": 2, "status": "analyzed", "target": {"lat": 34.5, "lon": -84.1, "mgrs": "16S GC 28864 55349"},
         "mapData": {"mgrs": "16S GC 28864 55349"}, "flightData": {"landing_hdg": "090°"},
         "analysis": {"customLZ": null, "detectedLZ": [[34.5, -84.1], [34.51, -84.1], [34.51, -84.09]], "results": {"area": 1},
                      "gridElevation": "1200", "latLong": ""},
         "graphics": {"helicopters": [{"id": 101, "lat": 34.5, "lon": -84.1, "heading": 90}, {"id": 102, "lat": 34.501, "lon": -84.1, "heading": 90}],
                      "doghouses": [], "pzMarkers": [], "sectorsOfFire": [], "goArounds": [], "units": [], "measurements": [], "exportBox": null}}
        """)

    static let routeSet = op(
        """
        {"version": 1, "routes": [
          {"id": "r-1", "name": "ROUTE 1", "color": "#38bdf8", "visible": true, "points": [
            {"id": "a", "kind": "amps", "ptType": "ip", "name": ".SP", "lat": 34.5, "lon": -84.1},
            {"id": "b", "kind": "amps", "ptType": "turn", "name": ".CP1", "lat": 34.55, "lon": -84.15},
            {"id": "c", "kind": "amps", "ptType": "target", "name": ".TGT", "lat": 34.6, "lon": -84.2}]},
          {"id": "r-2", "name": "ROUTE 2", "color": "#f97316", "visible": true, "points": [
            {"id": "d", "kind": "amps", "ptType": "ip", "name": ".SP", "lat": 34.4, "lon": -84.1},
            {"id": "e", "kind": "amps", "ptType": "target", "name": ".TGT", "lat": 34.3, "lon": -84.2}]}]}
        """)
}

func op(_ text: String) -> JSONObject { try! JSONTree.parse(text).objectValue! }

/// The pack server as one device reaches it: its own batches kept, and refused past a number no test sends, so an editor and a pack that
/// never settle fail a test rather than hang it.
@MainActor
final class CountingApi: PackApi {
    let inner: FakePackServer
    private(set) var batches: [JSONObject] = []
    private(set) var runaway = false
    init(_ inner: FakePackServer) { self.inner = inner }

    func getPack(_ uuid: String, asUser: Int) async throws -> JSONObject { try await inner.getPack(uuid, asUser: asUser) }
    func events(_ uuid: String, since: Int, limit: Int, background: Bool, asUser: Int) async throws -> JSONObject {
        try await inner.events(uuid, since: since, limit: limit, background: background, asUser: asUser)
    }
    func sendOps(_ uuid: String, _ batch: JSONObject, asUser: Int) async throws -> JSONObject {
        if batches.count >= 50 {
            runaway = true
            throw ApiError.network("More than 50 batches.", requestMayHaveBeenSent: false)
        }
        batches.append(batch)
        return try await inner.sendOps(uuid, batch, asUser: asUser)
    }
    func openLive(_ liveUrl: String, _ uuid: String, asUser: Int) async -> (any PackLiveConnection)? {
        await inner.openLive(liveUrl, uuid, asUser: asUser)
    }
}
