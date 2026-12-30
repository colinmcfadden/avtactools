import CoreDocuments
import CoreJS
import CoreMap
import CoreModel
import CoreNetwork
import CorePlanning
import CoreSync
import Foundation
import Testing

@MainActor
func workspace() async throws -> LzWorkspace {
    let r = rig()
    let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
    let terrain = try recorded("terrain-analysis", as: TerrainAnalysis.self)
    let defaults = UserDefaults(suiteName: "lz-\(UUID().uuidString)")!
    return LzWorkspace(
        repository: r.repository, session: session, open: OpenDiagrams(store: InMemoryIdListStore()),
        analysis: AnalysisService(
            api: StubTerrain(field: .success(FieldAnalysis(suggestedLz: square, elevation: "1730")), slope: .success(terrain)),
            session: session),
        weather: WeatherService(
            api: StubWeather(.success(try recorded("weather", as: WeatherReportDto.self))), cache: InMemoryWeatherCache()),
        aircraft: AircraftProfiles(
            sync: r.sync, store: InMemoryMasterProfileStore(), source: StubMaster([]), choice: InMemoryAircraftChoice()),
        defaults: defaults)
}

@MainActor
@Suite struct LzWorkspaceTests {
    @Test func aNewLzPzAtTheCrosshairIsOpenAndAnalysedWithItsTiles() async throws {
        let w = try await workspace()
        let made = try #require(await w.newAt(LatLon(lat: 34.6, lon: -84.2)))
        #expect(made.name == "LZ/PZ 1")
        #expect(w.openList.map(\.id) == [made.id])
        #expect(!w.activeSaved)
        w.analyze()
        await settle { w.analysis.status == .idle && w.summary?.slope != .measuring }
        let tiles = try #require(w.summary)
        #expect(tiles.capacity >= 0)
        #expect(tiles.elevation == "1730")
        if case .measured = tiles.slope {} else { Issue.record("the slope is measured after the analysis") }
        #expect(w.rename("LZ/PZ 4") == LzNames.madeUpRefused)
        #expect(w.rename("hawk") == nil)
        #expect(w.activeSaved)
    }

    @Test func aRoutesLegInStandsInForTheLandingDoghouseAndNothingIsWritten() async throws {
        let w = try await workspace()
        _ = try #require(await w.newAt(LatLon(lat: 34.6, lon: -84.2)))
        w.analyze()
        await settle { w.analysis.status == .idle && w.summary?.slope != .measuring }
        let saved = try #require(w.session.active)
        #expect(saved.graphics.doghouses.count == 2 && w.summary?.landingLeg == nil)
        func point(_ id: String, _ lat: Double, _ lon: Double) -> RoutePoint {
            RoutePoint(id: id, lat: lat, lon: lon, kind: "amps", ptType: "turn", name: ".\(id)")
        }
        var route = SketchRoute(
            id: "r", name: "ROUTE 2", color: "#ff0000", points: [point("RP", 34.6, -84.3), point("TGT", 34.6, -84.2)])
        w.shownRoutes = { [route] in [route] }
        #expect(w.summary?.landingLeg == "From ROUTE 2, RP to TGT")
        let flown = w.flown(saved)
        #expect(flown.graphics.doghouses.count == 1)
        #expect(Doghouses.landingHeading(flown.flightData) == 90)
        #expect(LzCardForm(flown, named: false).landDir == "090°")
        #expect(w.session.active == saved)
        // Hidden, the route gives the doghouse back.
        route.visible = false
        w.shownRoutes = { [route] in [route] }
        #expect(w.summary?.landingLeg == nil && w.flown(saved) == saved)
    }

    @Test func signingInAgainBringsTheLibraryAndTheOpenOneBack() async throws {
        let w = try await workspace()
        await w.restore()
        let made = try #require(await w.newAt(LatLon(lat: 34.6, lon: -84.2)))
        await w.signedOut()
        #expect(w.library.isEmpty && w.session.active == nil)
        await w.restore()
        #expect(w.library.map(\.id) == [made.id])
        #expect(w.session.activeId == made.id)
    }

    @Test func oneDeletedSinceIsNotOpenedNorToldOfAtSignIn() async throws {
        let w = try await workspace()
        await w.restore()
        let made = try #require(await w.newAt(LatLon(lat: 34.6, lon: -84.2)))
        await w.signedOut()
        try await w.repository.delete(made.id)  // deleted elsewhere, as a pull would
        await w.restore()
        #expect(w.session.active == nil)
        #expect(w.error == nil)
    }

    @Test func aTapHoldsPutsDownAndIsTheFramesOnNothing() async throws {
        let w = try await workspace()
        _ = await w.newAt(LatLon(lat: 34.6, lon: -84.2))
        w.analyze()
        await settle { w.analysis.status == .idle }
        let doghouse = try #require(w.editor.rows.first { $0.kind == .doghouse }?.ref)
        #expect(w.tapped(at: LatLon(lat: 34.6, lon: -84.2), graphic: doghouse, corner: nil))
        #expect(w.editor.selected == doghouse)
        #expect(w.tapped(at: LatLon(lat: 34.6, lon: -84.2), graphic: nil, corner: nil))  // puts it down
        #expect(w.editor.selected == nil)
        #expect(!w.tapped(at: LatLon(lat: 34.6, lon: -84.2), graphic: nil, corner: nil))  // the frame's
    }

    @Test func aDragIsOneStepThatFollowsTheFinger() async throws {
        let w = try await workspace()
        _ = await w.newAt(LatLon(lat: 34.6, lon: -84.2))
        w.analyze()
        await settle { w.analysis.status == .idle }
        w.editor.place(.helicopter, at: LatLon(lat: 34.6, lon: -84.2))
        let ref = try #require(w.editor.selected)
        let steps = w.session.undoDepth
        #expect(w.pressed(at: LatLon(lat: 34.6, lon: -84.2), graphic: ref, tip: false))
        w.dragged(to: LatLon(lat: 34.6001, lon: -84.2))
        w.dragged(to: LatLon(lat: 34.6002, lon: -84.2))
        w.dragEnded()
        #expect(w.session.undoDepth == steps + 1)
        let at = try #require(w.session.active?.graphics.helicopters.compactMap(PlanningGraphics.Aircraft.of).first?.at)
        #expect(abs(at.lat - 34.6002) < 1e-6)
    }

    @Test func aBackstopIsDrawnWithTwoPointsAndItsArrowRunsFromItsMiddleToTheTarget() async throws {
        let w = try await workspace()
        _ = await w.newAt(LatLon(lat: 34.6, lon: -84.2))
        #expect(w.backstop.start() != nil)  // not before the analysis
        w.analyze()
        await settle { w.analysis.status == .idle }
        #expect(w.backstop.start() == nil)
        #expect(w.boundary.start() == "Finish or cancel the backstop first.")
        #expect(w.tapped(at: LatLon(lat: 34.62, lon: -84.21), graphic: nil, corner: nil))
        #expect(w.backstop.finish() == "A backstop needs at least 2 points.")
        #expect(w.tapped(at: LatLon(lat: 34.62, lon: -84.19), graphic: nil, corner: nil))
        let steps = w.session.undoDepth
        #expect(w.backstop.toggle() == nil)  // the tool's button ends it, kept
        #expect(w.backstop.draft == nil)
        #expect(w.session.undoDepth == steps + 1)
        let saved = try #require(w.session.active?.graphics.backstops?.first)
        #expect(saved["id"]?.stringValue?.hasPrefix("bs-") == true)
        #expect(saved["arrow"] == nil)
        let arrow = try #require(Backstops.arrow(saved, target: .array([.number(34.6), .number(-84.2)])))
        #expect(arrow.onTarget)
        #expect(abs(arrow.tail.lat - 34.62) < 1e-9)
        // Started and ended with one point, nothing is kept.
        _ = w.backstop.start()
        w.backstop.add(LatLon(lat: 34.63, lon: -84.2))
        #expect(w.backstop.toggle() == nil)
        #expect(w.session.active?.graphics.backstops?.count == 1)
    }

    @Test func aBackstopsArrowMovesWholeAndItsHeadIsAimedAndPutBackOnTheTarget() async throws {
        let w = try await workspace()
        _ = await w.newAt(LatLon(lat: 34.6, lon: -84.2))
        w.analyze()
        await settle { w.analysis.status == .idle }
        _ = w.backstop.start()
        w.backstop.add(LatLon(lat: 34.62, lon: -84.21))
        w.backstop.add(LatLon(lat: 34.62, lon: -84.19))
        _ = w.backstop.finish()
        let id = try #require(w.session.active?.graphics.backstops?.first?["id"]?.stringValue)
        let ref = GraphicRef(collection: "backstops", key: id)
        // Moved whole: the tip leaves the target with it.
        #expect(w.pressed(at: LatLon(lat: 34.61, lon: -84.2), target: .backstopArrow(ref)))
        #expect(w.editor.selected == ref)
        w.dragged(to: LatLon(lat: 34.611, lon: -84.2))
        w.dragEnded()
        var arrow = try #require(w.session.active?.graphics.backstops?.first?["arrow"])
        #expect(abs((arrow["tip"]?["lat"]?.numberValue?.value ?? 0) - 34.601) < 1e-9)
        if case .backstop(let reading, let onTarget)? = w.heldExtra {
            #expect(!onTarget)
            #expect(reading?.hasSuffix(" km") == true)
        } else {
            Issue.record("the held bar reads the backstop")
        }
        w.session.undoLast()
        #expect(w.session.active?.graphics.backstops?.first?["arrow"] == nil)
        // Aimed from the target and put back on it: nothing changed, no step.
        let steps = w.session.undoDepth
        #expect(w.pressed(at: LatLon(lat: 34.6, lon: -84.2), target: .backstopTip(ref)))
        w.dragged(to: LatLon(lat: 34.605, lon: -84.2)) { _ in 100 }
        w.dragged(to: LatLon(lat: 34.6, lon: -84.2)) { place in place == LatLon(lat: 34.6, lon: -84.2) ? 5 : 100 }
        w.dragEnded()
        #expect(w.session.undoDepth == steps)
        #expect(w.session.active?.graphics.backstops?.first?["arrow"] == nil)
        // Aimed elsewhere: a tip of its own.
        #expect(w.pressed(at: LatLon(lat: 34.6, lon: -84.2), target: .backstopTip(ref)))
        w.dragged(to: LatLon(lat: 34.605, lon: -84.201)) { _ in 100 }
        w.dragEnded()
        arrow = try #require(w.session.active?.graphics.backstops?.first?["arrow"])
        #expect(arrow["tip"]?["lon"]?.numberValue?.value == -84.201)
        #expect(abs((arrow["tail"]?["lat"]?.numberValue?.value ?? 0) - 34.62) < 1e-9)
        // Too short to pick up again: the head stays where it was.
        #expect(w.pressed(at: LatLon(lat: 34.605, lon: -84.201), target: .backstopTip(ref)))
        w.dragged(to: LatLon(lat: 34.62, lon: -84.2)) { _ in 10 }
        w.dragEnded()
        #expect(w.session.active?.graphics.backstops?.first?["arrow"]?["tip"]?["lon"]?.numberValue?.value == -84.201)
        // A new backstop puts down the one held, whose handles would stand over the drawing.
        #expect(w.editor.selected == ref)
        #expect(w.toggleBackstop() == nil)
        #expect(w.backstop.draft != nil)
        #expect(w.editor.selected == nil)
    }

    @Test func theMeasurementLineIsDraggedByItsPartsAndSaved() async throws {
        let w = try await workspace()
        _ = await w.newAt(LatLon(lat: 34.6, lon: -84.2))
        #expect(!w.pressed(at: LatLon(lat: 34.6, lon: -84.2), target: .measure(.corner)))  // none before the analysis
        w.analyze()
        await settle { w.analysis.status == .idle }
        let d = try #require(w.session.active)
        let line = try #require(LzMeasure.line(d.graphics.measurements, d.analysis.detectedLZ))
        #expect(d.graphics.measurements.isEmpty)
        let steps = w.session.undoDepth
        #expect(w.pressed(at: line.lengthTip, target: .measure(.lengthTip)))
        #expect(w.editor.selected == LzHitTest.measureRef)
        let to = LatLon(lat: line.lengthTip.lat - 0.001, lon: line.lengthTip.lon)
        w.dragged(to: LatLon(lat: line.lengthTip.lat - 0.0005, lon: line.lengthTip.lon))
        w.dragged(to: to)
        w.dragEnded()
        #expect(w.session.undoDepth == steps + 1)
        let moved = try #require(LzMeasure.saved(w.session.active?.graphics.measurements ?? []))
        #expect(abs(moved.lengthTip.lat - to.lat) < 1e-6)
        #expect(moved.corner == line.corner)
        if case .measure(let length, _)? = w.heldExtra {
            #expect(length == "\(moved.lengthFt) ft")
        } else {
            Issue.record("the held bar reads the measurement")
        }
    }
}
