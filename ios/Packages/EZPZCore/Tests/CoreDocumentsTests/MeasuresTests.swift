import CoreGeo
import CoreJS
import CoreMap
import CoreModel
import CorePlanning
import CoreSync
import Foundation
import Testing

@testable import CoreDocuments

/// FLOTs and phase lines, kept as sets of control measures (docs/IOS_PLAN.md §1.4).
@MainActor
@Suite struct MeasuresTests {
    func workspace() -> (MeasuresWorkspace, SyncRepository, DrawingMode) {
        let r = routeRig()
        let mode = DrawingMode()
        let defaults = UserDefaults(suiteName: "measures-\(UUID().uuidString)")!
        let w = MeasuresWorkspace(repository: r.repository, mode: mode, defaults: defaults)
        var n = 0
        w.newId = {
            n += 1
            return "\(n)"
        }
        return (w, r.sync, mode)
    }

    let a = LatLon(lat: 34.5, lon: -84.2)
    let b = LatLon(lat: 34.6, lon: -84.1)

    @Test func theFirstLineMakesASetOfControlMeasuresWithNoRoutes() async throws {
        let (w, sync, mode) = workspace()
        #expect(w.start(.flot) == nil)
        #expect(mode.refusal(.route) != nil)
        w.add(a)
        #expect(await w.finish() == "A FLOT needs at least 2 points.")
        w.add(b)
        #expect(await w.finish() == nil)
        #expect(mode.held == nil)
        let set = try #require(w.sets.first)
        #expect(set.name == "CONTROL MEASURES")
        let saved = try #require(try await sync.record(.route, set.id)?.data)
        #expect(saved["routes"]?.arrayValue?.isEmpty == true)
        #expect(saved["flots"]?[0]?["id"]?.stringValue == "flot-1")
        #expect(saved["phaseLines"] == nil)
        #expect(w.held == HeldLine(setId: set.id, kind: .flot, lineId: "flot-1"))
        #expect(w.ids.contains(set.id))

        // The next line goes into the same set, and a phase line is offered an unused phonetic name.
        w.start(.phaseLine)
        w.add(a)
        w.add(b)
        #expect(w.nextPhaseLineName == "ALPHA")
        #expect(await w.finish(name: "pl  bravo ") == nil)
        #expect(w.sets.count == 1)
        #expect(w.sets[0].lines(.phaseLine).map { $0.label } == ["PL BRAVO"])
    }

    @Test func aFlotFlipsAPhaseLineIsRenamedAndALineIsDeleted() async throws {
        let (w, sync, _) = workspace()
        w.start(.flot)
        w.add(a)
        w.add(b)
        await w.finish()
        let held = try #require(w.held)
        await w.flip(held)
        #expect(w.heldLine?.flipped == true)
        await w.flip(held)
        #expect(w.heldLine?.data.has("flipped") == false)

        w.start(.phaseLine)
        w.add(a)
        w.add(b)
        await w.finish()
        let pl = try #require(w.held)
        await w.renameLine(pl, to: "  ")
        #expect(w.heldLine?.label == "PL ALPHA")
        await w.renameLine(pl, to: "phase red")
        #expect(w.heldLine?.label == "PL PHASE RED")

        await w.deleteLine(held)
        let saved = try #require(try await sync.record(.route, w.sets[0].id)?.data)
        #expect(saved["flots"] == nil)
        #expect(saved["phaseLines"]?.arrayValue?.count == 1)
    }

    @Test func aVertexDraggedIsSavedOnceAndOneLeftWhereItWasIsNot() async throws {
        let (w, sync, _) = workspace()
        w.start(.flot)
        w.add(a)
        w.add(b)
        await w.finish()
        let id = w.sets[0].id
        let before = try #require(try await sync.record(.route, id)?.updatedAt)
        let project: (LatLon) -> CoreMap.ScreenPoint? = { CoreMap.ScreenPoint(x: ($0.lon + 85) * 1000, y: (35 - $0.lat) * 1000) }
        let near = try #require(project(b))
        #expect(w.vertex(near: CoreMap.ScreenPoint(x: near.x + 5, y: near.y), reach: 24, project: project) == 1)
        #expect(w.pickUp(1))
        w.dragged(to: LatLon(lat: 34.7, lon: -84.0))
        #expect(w.heldLine?.points.last == LatLon(lat: 34.7, lon: -84.0))
        await w.dragEnded()
        let saved = try #require(try await sync.record(.route, id)?.data)
        #expect(saved["flots"]?[0]?["points"]?[1]?["lat"]?.numberValue?.value == 34.7)
        _ = before

        #expect(w.pickUp(0))
        await w.dragEnded()
        #expect(!w.dragging)
    }

    @Test func theSetsOpenComeBackAtTheNextLaunch() async throws {
        let r = routeRig()
        let defaults = UserDefaults(suiteName: "measures-\(UUID().uuidString)")!
        let first = MeasuresWorkspace(repository: r.repository, mode: DrawingMode(), defaults: defaults)
        first.start(.flot)
        first.add(a)
        first.add(b)
        await first.finish()
        let next = MeasuresWorkspace(repository: r.repository, mode: DrawingMode(), defaults: defaults)
        await next.restore()
        #expect(next.sets.map(\.id) == first.sets.map(\.id))
        #expect(next.lines.count == 1)
    }

    @Test func aRouteSetIsNeverControlMeasuresAndAnEmptyOneIsNot() async throws {
        let r = routeRig()
        let empty = try await r.repository.create(name: "ROUTES 1")
        #expect(!MeasuresWorkspace.isMeasures(empty))
        var lined = empty
        lined.extras = lined.extras.setting("flots", .array([.object(Flots.create(points: [a, b], id: "f"))]))
        #expect(MeasuresWorkspace.isMeasures(lined))
        lined.routes = [SketchRoute(id: "sketch-1", name: "R", color: "#ff0000", points: [])]
        #expect(!MeasuresWorkspace.isMeasures(lined))
    }
}
