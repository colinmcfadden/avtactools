import CoreDocuments
import CoreJS
import CoreModel
import CorePlanning
import CoreSync
import Testing

/// An open LZ/PZ that has been analysed, with the editing state round it.
@MainActor
struct Editing {
    let session: DiagramSession
    let mode = DrawingMode()
    let placement: GraphicPlacement
    let editor: GraphicsEditor
    let boundary: BoundaryDrawing

    init() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "LZ/PZ 1")
        session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        session.setQuietly {
            DiagramOps.afterAnalysis(
                $0, .object(["detectedLZ": .array(square.map { p in .array(p.map { .number($0) }) })]))
        }
        let aircraft = AircraftProfiles(
            sync: r.sync, store: InMemoryMasterProfileStore(), source: StubMaster([]), choice: InMemoryAircraftChoice())
        var tick: Int64 = 1_700_000_000_000
        placement = GraphicPlacement(
            session: session, aircraft: aircraft, drawing: mode,
            clock: {
                tick += 1; return tick
            })
        editor = GraphicsEditor(session: session, aircraft: aircraft, placement: placement)
        boundary = BoundaryDrawing(session: session, mode: mode)
    }
}

@MainActor
@Suite struct EditingTests {
    @Test func aModesPlacementsAreOneStepAndCancelTakesThemAllBack() async throws {
        let e = try await Editing()
        #expect(e.placement.begin(.helicopter) == nil)
        e.placement.place(at: LatLon(lat: 34.6, lon: -84.2))
        e.placement.place(at: LatLon(lat: 34.6, lon: -84.2))
        #expect(e.session.active?.graphics.helicopters.count == 2)
        #expect(e.session.undoDepth == 1)
        // Two at one place are nudged apart: the second is clear of the first.
        let craft = e.session.active!.graphics.helicopters.compactMap(PlanningGraphics.Aircraft.of)
        #expect(craft[0].at != craft[1].at)
        #expect(e.boundary.start() == "Finish or cancel the placement first.")
        e.placement.cancel()
        #expect(e.session.active?.graphics.helicopters.isEmpty == true)
        #expect(e.session.undoDepth == 0)
        #expect(e.mode.held == nil)
    }

    @Test func theHeldGraphicIsNudgedNamedAndDeleted() async throws {
        let e = try await Editing()
        e.editor.place(.helicopter, at: LatLon(lat: 34.6, lon: -84.2))
        let held = try #require(e.editor.inspector)
        #expect(held.kind == .helicopter)
        #expect(held.name == "")
        e.editor.nudge(northFt: 100, eastFt: 0)
        #expect(e.editor.rows.first?.grid != held.grid)
        #expect(e.editor.setAircraftName("  chalk 1 ") == nil)
        #expect(e.editor.inspector?.title == "CHALK 1 · UH-60L")
        #expect(e.editor.setAircraftName(String(repeating: "A", count: 21)) != nil)
        e.editor.rotate(by: 15)
        #expect(e.editor.inspector?.rotation == 15)
        e.editor.delete()
        #expect(e.editor.inspector == nil)
        #expect(e.session.active?.graphics.helicopters.isEmpty == true)
        e.editor.undo()
        #expect(e.session.active?.graphics.helicopters.count == 1)
    }

    @Test func theStandardDoghousesAreListedAndTheirFieldsChecked() async throws {
        let e = try await Editing()
        let doghouses = e.editor.rows.filter { $0.kind == .doghouse }
        #expect(doghouses.count == 2)
        let feeds = doghouses.map { d -> String? in
            e.editor.select(d.ref)
            return e.editor.inspector?.doghouse?.feeds
        }
        #expect(Set(feeds) == ["Sets the landing heading on the LZ card", "Sets the takeoff heading on the LZ card"])
        e.editor.select(doghouses[feeds.firstIndex(of: "Sets the landing heading on the LZ card")!].ref)
        #expect(e.editor.setDoghouseTime("nonsense") == "Enter a time as minutes and seconds, such as 03+20.")
        #expect(e.editor.setDoghouseTime("3+20") == nil)
        e.editor.setRotation(270)
        #expect(e.session.active?.flightData["landing_hdg"]?.stringValue == "270°")
    }

    @Test func aBoundaryIsDrawnAsOneStepAndNeedsThreeCorners() async throws {
        let e = try await Editing()
        #expect(e.boundary.startWouldClearAnalysis)
        #expect(e.boundary.start() == nil)
        #expect(e.session.active?.status != .analyzed)
        e.boundary.add(LatLon(lat: 34.61, lon: -84.21))
        e.boundary.add(LatLon(lat: 34.61, lon: -84.19))
        #expect(e.boundary.finish() == "A boundary needs at least 3 points.")
        #expect(!e.boundary.add(LatLon(lat: .nan, lon: 0)))
        e.boundary.add(LatLon(lat: 34.59, lon: -84.19))
        #expect(e.boundary.finish() == nil)
        #expect(e.session.active?.analysis.customLZ.arrayValue?.count == 3)
        #expect(e.mode.held == nil)
        e.session.undoLast()
        e.session.undoLast()
        #expect(e.session.active?.status == .analyzed)  // starting can be taken back
    }
}
