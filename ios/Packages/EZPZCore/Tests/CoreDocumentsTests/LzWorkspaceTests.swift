import CoreDocuments
import CoreJS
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
}
