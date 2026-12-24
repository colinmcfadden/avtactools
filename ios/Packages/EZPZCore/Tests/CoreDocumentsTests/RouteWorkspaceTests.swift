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

    @Test func aShortcutIsOfferedTheRoutesOfEveryOpenSet() async throws {
        let w = routeWorkspace()
        #expect(await w.openRoutes().isEmpty)
        for name in ["hawk", "dove"] {
            _ = await w.newSet(name)
            await w.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
            w.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
            w.finishDrawing()
        }
        let routes = await w.openRoutes()
        #expect(routes.map(\.set) == ["HAWK", "DOVE"])
        #expect(Set(routes.map(\.id)).count == 2)
        #expect(routes[0].link.absoluteString.hasPrefix("foreflightmobile://maps/search?q="))
        #expect(routes[0].file.fileName.hasSuffix(".gpx") && !routes[0].file.bytes.isEmpty)
    }

    @Test func signingInAgainBringsTheSetsAndTheOpenOneBack() async throws {
        let w = routeWorkspace()
        await w.restore()
        await w.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
        w.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
        w.finishDrawing()
        let id = try #require(w.session.activeId)
        await w.signedOut()
        #expect(w.library.isEmpty && w.session.active == nil)
        await w.restore()
        #expect(w.library.map(\.uuid) == [id])
        #expect(w.session.activeId == id)
    }

    @Test func oneDeletedSinceIsNotOpenedNorToldOfAtSignIn() async throws {
        let w = routeWorkspace()
        await w.restore()
        await w.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
        w.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
        w.finishDrawing()
        let id = try #require(w.session.activeId)
        await w.signedOut()
        try await w.repository.delete(id)
        await w.restore()
        #expect(w.session.active == nil)
        #expect(w.error == nil)
    }

    @Test func aSetGoesToForeFlightAsAGpxForEachRoute() async throws {
        let w = routeWorkspace()
        for _ in 0..<2 {
            await w.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
            w.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
            w.finishDrawing()
        }
        let first = try #require(w.session.active?.routes.first)
        w.renameRoute(first.id, "BLUE")
        let second = try #require(w.session.active?.routes.last)
        w.renameRoute(second.id, "BLUE")
        let files = w.shareSetEach()
        #expect(files.map(\.fileName) == ["BLUE.gpx", "BLUE 2.gpx"])
        // One route in each file.
        #expect(files.allSatisfy { String(decoding: $0.bytes, as: UTF8.self).components(separatedBy: "<rte>").count == 2 })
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

/// Routes moved between sets and joined (the web's `moveRouteToSet` and `combineRoutes`), and one undo across the documents.
@MainActor
@Suite struct RouteSetsArrangedTests {
    /// Draws a route of `n` points from `lat` into the set on the map.
    func draw(_ w: RouteWorkspace, from lat: Double, _ n: Int = 2) async {
        await w.startSketch(first: LatLon(lat: lat, lon: -84.2))
        for i in 1..<n { w.addAtCrosshair(LatLon(lat: lat + Double(i) * 0.01, lon: -84.2)) }
        w.finishDrawing()
    }

    @Test func aRouteMovedToAnotherSetIsOneStepInBoth() async throws {
        let w = routeWorkspace()
        await draw(w, from: 34.6)
        let other = try #require(w.session.activeId)
        _ = await w.saveAs("other")
        await w.newSet("hawk")
        let hawk = try #require(w.session.activeId)
        await draw(w, from: 34.7)
        await draw(w, from: 34.8)
        let routes = try #require(w.session.active?.routes)
        #expect(routes.count == 2)
        #expect(w.moveDestinations.map(\.id) == [other])

        await w.moveRoute(routes[1].id, to: .set(other))
        #expect(w.notice == "Moved \(routes[1].name) to OTHER.")
        #expect(w.session.active?.routes.map(\.id) == [routes[0].id])
        #expect(try await w.repository.read(other)?.routes.last?.id == routes[1].id)
        #expect(w.session.undoTop?.label == "Move route")

        // Undone, it is back here and gone from there; redone, the other way.
        w.undo()
        await w.settleMoves()
        #expect(w.session.active?.routes.map(\.id) == routes.map(\.id))
        #expect(try await w.repository.read(other)?.routes.count == 1)
        w.redo()
        await w.settleMoves()
        #expect(w.session.active?.routes.map(\.id) == [routes[0].id])
        #expect(try await w.repository.read(other)?.routes.count == 2)
        #expect(w.session.activeId == hawk)
    }

    @Test func aRouteMovedToANewSetMakesItOpenAndRefusesAMission() async throws {
        let w = routeWorkspace()
        await draw(w, from: 34.6)
        await draw(w, from: 34.7)
        let routes = try #require(w.session.active?.routes)
        await w.moveRoute(routes[0].id, to: .newSet("  "))
        #expect(w.error == "Give the new set a name.")
        await w.moveRoute(routes[0].id, to: .newSet("north"))
        let made = try #require(w.library.first { $0.name == "NORTH" })
        #expect(w.open.ids.contains(made.uuid))
        #expect(try await w.repository.read(made.uuid)?.routes.map(\.id) == [routes[0].id])
        #expect(w.session.active?.routes.map(\.id) == [routes[1].id])
        #expect(w.notice == "Moved \(routes[0].name) to NORTH.")
        await w.moveRoute("gone", to: .set(made.uuid))
        #expect(w.error == "That route is no longer here.")
    }

    @Test func twoRoutesJoinedAreOneAndOneStepToUndo() async throws {
        let w = routeWorkspace()
        await draw(w, from: 34.6, 3)
        await draw(w, from: 34.7, 3)
        let routes = try #require(w.session.active?.routes)
        #expect(w.whyNotCombined(routes[0].id, routes[0].id) == "A route cannot be joined to itself.")
        w.combineRoutes(routes[0].id, routes[1].id)
        let one = try #require(w.session.active?.routes)
        #expect(one.count == 1)
        #expect(one[0].id == routes[0].id)
        #expect(one[0].points.count == 6)
        #expect(w.notice == "Added \(routes[1].name) to the end of \(routes[0].name).")
        #expect(w.selection.held == RouteHeld(routeId: routes[0].id))
        w.undo()
        #expect(w.session.active?.routes.map(\.id) == routes.map(\.id))
    }

    @Test func oneUndoTakesTheLastThingDoneWhereverItWas() async throws {
        var log: [String] = []
        let a = DocumentSessionTestDouble()
        let b = DocumentSessionTestDouble()
        let across = UndoAcross(sources: { [a.source(named: "a", log: { log.append($0) }), b.source(named: "b", log: { log.append($0) })] })
        #expect(!across.canUndo && !across.canRedo)
        a.step("one")
        b.step("two")
        a.step("three")
        #expect(across.undoLabel == "three")
        #expect(across.undo() == "Undid: three")
        #expect(across.undo() == "Undid: two")
        #expect(log == ["undo a", "undo b"])
        // Redo makes again the step undone last, in order.
        #expect(across.redoLabel == "two")
        #expect(across.redo() == "Redid: two")
        #expect(across.redo() == "Redid: three")
        #expect(!across.canRedo)
        // Something new done anywhere ends the redo, as an edit in its own document would.
        _ = across.undo()
        b.step("four")
        #expect(!across.canRedo)
        // While a line is drawn, undo takes back its last point and nothing else.
        var points = 2
        let drawing = UndoAcross(
            sources: { [a.source(named: "a", log: { log.append($0) })] },
            draft: { UndoDraft(points: points) { points -= 1 } })
        #expect(drawing.undoLabel == "Remove last point" && !drawing.canRedo)
        drawing.undo()
        #expect(points == 1)
    }
}

/// A history of its own for `UndoAcross`, as a document's session keeps one.
@MainActor
final class DocumentSessionTestDouble {
    var undo: [StepMark] = []
    var redo: [StepMark] = []

    func step(_ label: String) {
        undo.append(StepMark(label: label, seq: StepOrder.next()))
        redo = []
    }

    func source(named name: String, log: @escaping (String) -> Void) -> UndoSource {
        UndoSource(
            undoTop: { self.undo.last }, redoTop: { self.redo.last },
            undo: {
                guard var step = self.undo.popLast() else { return }
                step.undoneSeq = StepOrder.next()
                self.redo.append(step)
                log("undo \(name)")
            },
            redo: {
                guard var step = self.redo.popLast() else { return }
                step.undoneSeq = nil
                self.undo.append(step)
                log("redo \(name)")
            })
    }
}
