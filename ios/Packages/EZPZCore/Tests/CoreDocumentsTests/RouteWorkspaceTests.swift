import CoreDocuments
import CoreFormats
import CoreMap
import CoreModel
import CorePlanning
import CoreSync
import CoreTesting
import Foundation
import Testing

@MainActor
func routeWorkspace() -> RouteWorkspace {
    let r = rig()
    let routes = routeRig()
    let session = RouteSession.routes(routes.repository, wait: ManualWait().wait)
    return RouteWorkspace(
        repository: routes.repository, session: session, open: OpenRouteSets(store: InMemoryIdListStore()),
        planning: RoutePlanning(api: StubPlanning(), session: session),
        aircraft: AircraftProfiles(
            sync: r.sync, store: InMemoryMasterProfileStore(), source: StubMaster([]), choice: InMemoryAircraftChoice()),
        drawing: DrawingMode(), defaults: UserDefaults(suiteName: "routes-\(UUID().uuidString)")!)
}

/// The Routes panel's logic (Android's `RoutesViewModelTest`, the parts before mission packs).
@MainActor
@Suite struct RouteWorkspaceTests {
    @Test func aSketchMakesItsSetAndAnEmptyOneGoesAgain() async throws {
        let w = routeWorkspace()
        await w.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
        let made = try #require(w.session.active)
        #expect(made.name == "SKETCHED ROUTES")
        #expect(w.sketching.draft?.points.count == 1)
        await w.cancelDrawing()
        #expect(w.session.active == nil)
        #expect(w.library.isEmpty)
        #expect(w.open.ids.isEmpty)
        // Finished, it stays and its route is held; Save names it, keeping the made-up name apart.
        await w.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
        w.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
        w.finishDrawing()
        let route = try #require(w.session.active?.routes.first)
        #expect(w.selection.held == RouteHeld(routeId: route.id))
        #expect(w.canSave)
        #expect(await w.saveAs("sketched routes 3") == RouteSetNames.madeUpRefused)
        #expect(await w.saveAs("hawk") == nil)
        #expect(w.session.active?.name == "HAWK")
        #expect(!w.canSave)
        #expect(w.notice == "Saved as HAWK.")
    }

    @Test func aPointsRoleIsChangedByThePlansRules() async throws {
        let w = routeWorkspace()
        await w.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
        w.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
        w.addAtCrosshair(LatLon(lat: 34.62, lon: -84.22))
        w.addAtCrosshair(LatLon(lat: 34.63, lon: -84.23))
        w.addAtCrosshair(LatLon(lat: 34.64, lon: -84.24))
        w.finishDrawing()
        let route = try #require(w.session.active?.routes.first)
        let named = route.points.filter { $0.kind == RoutePoint.kindAmps }
        #expect(named.count == 4)  // the attack profile: target, IP, then RP, target
        let middle = try #require(route.points.first { $0.kind != RoutePoint.kindAmps }?.id)
        // A route keeps two named points: the last two cannot only bend the line.
        #expect(w.setPointRole(route.id, named[0].id!, .shaping) == nil)
        #expect(w.setPointRole(route.id, named[1].id!, .shaping) == nil)
        #expect(w.setPointRole(route.id, named[3].id!, .shaping) == "A route needs at least two named points.")
        #expect(w.setPointRole(route.id, middle, .sp) == nil)
        let sp = try #require(w.session.active?.route(route.id)?.points.first { $0.id == middle })
        #expect(sp.ptType == "ip" && sp.name == ".SP")
        #expect(PointRoles.roleOf(kind: sp.kind, ptType: sp.ptType, name: sp.name) == .sp)
        #expect(PointRoles.nameFor(.checkpoint, ".CP3") == ".CP3")
        #expect(PointRoles.nameFor(.target, "HAWK") == "HAWK")
        #expect(PointRoles.nameFor(.target, ".LZ") == ".TGT")
    }

    @Test func aTapHoldsAPointAndADragIsOneStep() async throws {
        let w = routeWorkspace()
        await w.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
        w.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
        w.finishDrawing()
        let route = try #require(w.session.active?.routes.first)
        let point = try #require(route.points.first?.id)
        #expect(w.tapped(at: LatLon(lat: 34.6, lon: -84.2), hit: RouteHit(routeId: route.id, pointId: point)))
        #expect(w.selection.held == RouteHeld(routeId: route.id, pointId: point))
        #expect(w.tapped(at: LatLon(lat: 0, lon: 0), hit: nil))  // puts the point down
        #expect(!w.tapped(at: LatLon(lat: 0, lon: 0), hit: nil))  // the frame's
        let steps = w.session.undoDepth
        #expect(w.pressed(at: LatLon(lat: 34.6, lon: -84.2), hit: RouteHit(routeId: route.id, pointId: point)))
        w.dragged(to: LatLon(lat: 34.605, lon: -84.2))
        w.dragged(to: LatLon(lat: 34.606, lon: -84.2))
        w.dragEnded()
        #expect(w.session.undoDepth == steps + 1)
        #expect(w.session.active?.route(route.id)?.points.first?.lat == 34.606)
        #expect(w.scene.routes.first?.pins.first?.selected == true)
    }

    @Test func addPointHereGoesOnTheRouteWorkedOnOrStartsOne() async throws {
        let w = routeWorkspace()
        #expect(w.pointAction() == .startRoute)
        await w.addPointAt(LatLon(lat: 34.6, lon: -84.2))
        #expect(w.sketching.draft?.points.count == 1)
        w.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
        w.finishDrawing()
        #expect(w.pointAction() == .addTo("ROUTE 1"))
        await w.addPointAt(LatLon(lat: 34.62, lon: -84.22))
        let route = try #require(w.session.active?.routes.first)
        #expect(route.points.last?.name == ".CP")
        #expect(w.selection.held?.pointId == route.points.last?.id)
        #expect(w.notice == "Added a point to the end of ROUTE 1.")
    }

    @Test func closingTheOneOnTheMapOpensTheOneBefore() async throws {
        let w = routeWorkspace()
        let a = try #require(await w.newSet("alpha"))
        let b = try #require(await w.newSet("bravo"))
        #expect(w.openList.map(\.name) == ["ALPHA", "BRAVO"])
        await w.close(b)
        #expect(w.session.activeId == a)
        await w.delete(a)
        #expect(w.session.active == nil)
        #expect(w.library.map(\.name) == ["BRAVO"])
    }
}

@MainActor
@Suite struct RouteExportTests {
    @Test func aSetIsExportedOnTheTemplateAndSharedAsGpx() async throws {
        let w = routeWorkspace()
        w.missionTemplate = { try? Fixtures.repositoryBytes("frontend/public/msnx_template.msnx") }
        await w.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
        w.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
        w.addAtCrosshair(LatLon(lat: 34.62, lon: -84.22))
        w.finishDrawing(name: "hawk/1")
        let file = try #require(await w.exportSet())
        #expect(file.fileName == "HAWK_1.msnx")
        let read = try MsnxReader.read(file.bytes)
        #expect(read.routes.map(\.name) == ["HAWK/1"])
        let route = try #require(w.session.active?.routes.first)
        let gpx = try #require(w.shareRoute(route.id, .gpx))
        #expect(gpx.fileName.hasSuffix(".gpx"))
        #expect(String(decoding: gpx.bytes, as: UTF8.self).contains("<rtept"))
        #expect(w.foreFlightLink(route.id)?.scheme == "foreflightmobile")
    }
}
