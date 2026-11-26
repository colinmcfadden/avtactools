import CoreDocuments
import CoreFormats
import CoreJS
import CoreModel
import CorePlanning
import CoreSync
import CoreTesting
import Foundation
import Testing

@MainActor
func routeRig() -> (sync: SyncRepository, repository: RouteRepository) {
    let ids = CountingIds()
    let sync = SyncRepository(store: ObservedSyncStore(InMemorySyncStore()), ids: ids, clock: { "2026-11-26T12:00:00Z" })
    return (sync, RouteRepository(sync: sync, newId: { ids.newUuid() }))
}

/// The saved sets of routes and the open one (Android's `RouteRepositoryTest`, `RouteSessionTest`, `RouteSketchingTest`).
@MainActor
@Suite struct RouteDocumentsTests {
    @Test func aSetKeepsWhatANewerReleaseWroteThroughASave() async throws {
        let r = routeRig()
        let data = try JSONTree.parse(
            ##"{"version":1,"routes":[{"id":"sketch-1","name":"ALPHA","color":"#2563eb","points":[{"id":"p1","lat":34.6,"lon":-84.2,"kind":"amps","ptType":"turn","name":".SP","later":true}],"newField":3}],"layout":"x"}"##
        ).objectValue!
        try await r.sync.create(.route, name: "SET", data: data, uuid: "set-1")
        let session = RouteSession.routes(r.repository, wait: ManualWait().wait)
        #expect(try await session.open("set-1"))
        session.edit("Rename route") {
            $0.mapRoute("sketch-1") {
                var x = $0; x.name = "BRAVO"; return x
            }
        }
        try await session.flush()
        let saved = try #require(try await r.sync.record(.route, "set-1")?.data)
        #expect(saved["layout"]?.stringValue == "x")
        #expect(saved["routes"]?[0]?["name"]?.stringValue == "BRAVO")
        #expect(saved["routes"]?[0]?["newField"] == .number(3))
        #expect(saved["routes"]?[0]?["points"]?[0]?["later"] == .bool(true))
    }

    @Test func aSetDeletedElsewhereWhileOpenIsKeptUnderANewIdentity() async throws {
        let r = routeRig()
        let created = try await r.repository.create(name: "SET")
        let session = RouteSession.routes(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        try await r.repository.delete(created.id)
        session.edit("Rename") {
            var s = $0; s.name = "KEPT"; return s
        }
        try await session.flush()
        let kept = try #require(session.active)
        #expect(kept.id != created.id)
        #expect(try await r.sync.record(.route, kept.id)?.name == "KEPT")
    }

    @Test func listsRenamesAndDuplicates() async throws {
        let r = routeRig()
        let route = SketchRoute(
            id: "sketch-1", name: "A", color: "#2563eb",
            points: [
                RoutePoint(id: "p1", lat: 1, lon: 2, ele: nil, role: "start"),
                RoutePoint(id: "p2", lat: 1.1, lon: 2.1, ele: nil, role: "waypoint"),
            ])
        let set = try await r.repository.create(name: "SET", routes: [route])
        try await r.repository.rename(set.id, to: "RENAMED")
        let copy = try #require(try await r.repository.duplicate(set.id, name: "RENAMED 2"))
        let list = try await r.repository.summaries()
        #expect(list.map(\.name) == ["RENAMED", "RENAMED 2"])
        #expect(list.first?.routeCount == 1)
        #expect(list.first?.pointCount == 2)
        #expect(try await r.repository.open(copy)?.routes == [route])
    }

    @Test func aDrawnRouteIsOneUndoStepWithTheWebsNamesAndColours() async throws {
        let r = routeRig()
        let set = try await r.repository.create(name: "SET")
        let session = RouteSession.routes(r.repository, wait: ManualWait().wait)
        try await session.open(set.id)
        let mode = DrawingMode()
        let sketch = RouteSketching(session: session, mode: mode)
        #expect(sketch.start() == nil)
        #expect(mode.refusal(.boundary) == "Finish or cancel the route first.")
        #expect(sketch.addPoint(LatLon(lat: 34.6, lon: -84.2)))
        #expect(!sketch.addPoint(LatLon(lat: .nan, lon: 1)))
        #expect(sketch.finish() == .refused("A route needs at least 2 points."))
        #expect(sketch.addPoint(LatLon(lat: 34.61, lon: -84.21)))
        let steps = session.undoDepth
        guard case .done(let id) = sketch.finish() else {
            Issue.record("a route is made")
            return
        }
        #expect(session.undoDepth == steps + 1)
        #expect(sketch.draft == nil && mode.held == nil)
        let route = try #require(session.active?.route(id))
        #expect(route.name == "ROUTE 1")
        #expect(route.id.hasPrefix("sketch-"))
        // The next takes the next colour and the next number; a name typed is upper-cased.
        _ = sketch.start()
        sketch.addPoint(LatLon(lat: 34.6, lon: -84.2))
        sketch.addPoint(LatLon(lat: 34.62, lon: -84.22))
        guard case .done(let second) = sketch.finish(name: " hawk ") else {
            Issue.record("a second route")
            return
        }
        let both = try #require(session.active)
        #expect(both.route(second)?.name == "HAWK")
        #expect(both.route(second)?.color != both.route(id)?.color)
        // A draft on a set that is no longer the open one is dropped.
        _ = sketch.start()
        sketch.dropDraftNotOn("another")
        #expect(sketch.draft == nil && mode.held == nil)
    }

    @Test func theOpenSetsAreKeptByIdOnlyAndNeverAPacksItem() {
        let store = InMemoryIdListStore(["a", "pack:p:i", "a", "b"])
        let open = OpenRouteSets(store: store)
        #expect(open.ids == ["a", "b"])
        open.add("pack:p:j")
        open.add("c")
        open.add("a")
        open.remove("b")
        #expect(open.ids == ["a", "c"])
        #expect(store.kept == ["a", "c"])
    }

    @Test func aMovedPointForgetsTheGroundFetchedForItsOldPlace() {
        var route = SketchRoute(
            id: "r", name: "A", color: "#2563eb",
            points: [
                RoutePoint(id: "p1", lat: 1, lon: 2, ele: nil, role: "start"),
                RoutePoint(id: "p2", lat: 1.1, lon: 2.1, ele: nil, role: "waypoint"),
            ])
        route.elevations = route.elevations.setting("p1", 1200).setting("p2", 1300)
        let set = RouteSet(id: "s", name: "S", routes: [route])
        let moved = set.withPointMoved("r", "p1") { LatLon(lat: $0.lat + 0.01, lon: $0.lon) }
        #expect(moved.routes[0].points[0].lat == 1.01)
        #expect(moved.routes[0].elevations["p1"] == nil)
        #expect(moved.routes[0].elevations["p2"] == 1300)
        #expect(set.withPointMoved("r", "nope") { $0 } == set)
    }
}

/// A mission kept as its `.msnx` file: opened from it, and saved by writing the change back into it (Android's `RouteRepositoryMissionTest`).
@MainActor
@Suite struct MissionDocumentsTests {
    @Test func aMovedPointIsWrittenIntoTheFileItCameFrom() async throws {
        let r = routeRig()
        let bytes = try Fixtures.bytes("msnx/sketch-two-routes.msnx")
        let mission = try MsnxReader.read(bytes)
        var n = 0
        let routes = MissionRoutes.toMissionSketchRoutes(mission, colors: []) {
            defer { n += 1 }
            return "m-\(n)"
        }
        let kept = try await r.repository.createMission(
            RouteSet(id: "mission-1", name: "MISSION", routes: routes), fileName: "MISSION.msnx", bytes: bytes)
        #expect(kept.mission == MissionLink(fileName: "MISSION.msnx"))
        #expect(try await r.repository.summaries().first?.isMission == true)

        let session = RouteSession.routes(r.repository, wait: ManualWait().wait)
        #expect(try await session.open("mission-1"))
        let route = try #require(session.active?.routes.first)
        let point = try #require(RouteCalc.planPoints(route.points).first)
        session.edit("Move point") { $0.withPointMoved(route.id, point.id!) { LatLon(lat: $0.lat + 0.01, lon: $0.lon) } }
        try await session.flush()

        let stored = try #require(try await r.repository.missionFile("mission-1"))
        #expect(stored != bytes)
        let reread = try MsnxReader.read(stored)
        let moved = try #require(reread.routes.first?.points.first { $0.name == point.name })
        #expect(abs(moved.lat - (point.lat + 0.01)) < 1e-6)
        // A rename touches only the name.
        try await r.repository.rename("mission-1", to: "RENAMED")
        #expect(try await r.repository.missionFile("mission-1") == stored)
    }
}

@MainActor
@Suite struct MissionImportTests {
    @Test func aMissionIsKeptWithItsFileAndOpened() async throws {
        let w = routeWorkspace()
        let extent = await w.importMission(fileName: "goat_sucker.MSNX", bytes: try Fixtures.bytes("msnx/sketch-two-routes.msnx"))
        #expect(extent != nil)
        let set = try #require(w.session.active)
        #expect(set.name == "GOAT_SUCKER")
        #expect(set.mission == MissionLink(fileName: "goat_sucker.MSNX"))
        #expect(w.pointAction() == .mission)
        #expect(w.library.first?.isMission == true)
        // A file that is not a mission says so, and nothing is kept.
        #expect(await w.importMission(fileName: "x.msnx", bytes: Data("not a zip".utf8)) == nil)
        #expect(w.error != nil)
        #expect(w.library.count == 1)
    }

    @Test func routesFromAGpxBecomeANewSetOfTheirOwn() async throws {
        let w = routeWorkspace()
        let text = """
            <gpx version="1.1"><rte><name>EAGLE</name><rtept lat="34.5" lon="-84.2"><name>A</name></rtept>\
            <rtept lat="34.6" lon="-84.3"><name>B</name></rtept></rte></gpx>
            """
        let file = try RouteFiles.read(Data(text.utf8), fileName: "eagle.gpx")
        #expect(await w.importRoutes(file, name: "") != nil)
        let set = try #require(w.session.active)
        #expect(set.name == "EAGLE")
        #expect(set.mission == nil)
        #expect(set.routes.first?.points.count == 2)
        // A name taken is kept both ways.
        _ = await w.importRoutes(file, name: "eagle")
        #expect(w.session.active?.name == "EAGLE 2")
    }
}
