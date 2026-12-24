import CoreDocuments
import CoreJS
import CoreModel
import CoreSync
import CoreTesting
import ForeFlight
import Foundation
import Testing
import ZIPFoundation

/// Send to ForeFlight on iOS: the open mission gathered as the web gathers it, and the pack made of it.
@MainActor
@Suite struct ForeFlightWorkspaceTests {
    private func hub(_ lz: LzWorkspace, _ routes: RouteWorkspace) -> (ForeFlightWorkspace, UserDefaults) {
        let defaults = UserDefaults(suiteName: "ff-\(UUID().uuidString)")!
        let r = routeRig()
        let points = PointsWorkspace(
            repository: PointSetRepository(sync: r.sync, newId: { UUID().uuidString }), views: InMemoryPointViewStore())
        let measures = MeasuresWorkspace(repository: r.repository, mode: DrawingMode(), defaults: defaults)
        return (ForeFlightWorkspace(lz: lz, routes: routes, measures: measures, points: points, threats: nil, defaults: defaults), defaults)
    }

    @Test func theOpenLzAndRoutesGoInAPackThatCountsItsVersions() async throws {
        let lz = try await workspace()
        let made = try #require(await lz.newAt(LatLon(lat: 34.6, lon: -84.2)))
        lz.analyze()
        await settle { lz.analysis.status == .idle }
        #expect(lz.rename("hawk") == nil)
        let routes = routeWorkspace()
        await routes.startSketch(first: LatLon(lat: 34.6, lon: -84.2))
        routes.addAtCrosshair(LatLon(lat: 34.61, lon: -84.21))
        routes.finishDrawing()
        let (ff, defaults) = hub(lz, routes)
        #expect(lz.session.active?.name == "hawk")
        #expect(ff.defaultName == "hawk")  // a named LZ/PZ names the pack

        let mission = await ff.mission(name: "OP DK")
        #expect(mission["lzs"]?.arrayValue?.first?["id"]?.stringValue == made.id)
        #expect(mission["routeSets"]?.arrayValue?.first?["routes"]?.arrayValue?.count == 1)
        await ff.refresh()
        #expect(ff.contents.lzs == 1 && ff.contents.routes == 1)

        ff.choices.pack.grid = true
        let file = try #require(await ff.send(name: "OP DK"))
        #expect(file.fileName == "OP DK.zip")
        let archive = try Archive(data: file.bytes, accessMode: .read)
        let paths = Set(archive.map(\.path))
        #expect(
            paths.contains("OP DK/manifest.json") && paths.contains("OP DK/layers/OP DK Routes.kml")
                && paths.contains("OP DK/layers/OP DK LZs.kml"))
        #expect(paths.contains("OP DK/navdata/user_waypoints.csv") && paths.contains("OP DK/layers/MGRS 16S.kml"))
        #expect(defaults.integer(forKey: "ezpz.foreflightPack.version.OP DK") == 1)
        #expect(ff.leftOut == nil)
        _ = await ff.send(name: "OP DK")
        #expect(ff.nextVersion("OP DK") == 3)
    }

    @Test func choicesAreKeptAndNothingChosenIsNothingToSend() async throws {
        let lz = try await workspace()
        _ = await lz.newAt(LatLon(lat: 34.6, lon: -84.2))
        let (ff, defaults) = hub(lz, routeWorkspace())
        let r = routeRig()
        #expect(ff.defaultName == "MISSION")  // a made-up name is no pack's name
        ff.choices.pack = ContentPack.Choices()
        ff.choices.threats = false
        #expect(await ff.send(name: "  ") == nil)
        #expect(ff.error == "There is nothing to send: choose what goes.")
        let again = ForeFlightWorkspace(
            lz: lz, routes: routeWorkspace(),
            measures: MeasuresWorkspace(repository: r.repository, mode: DrawingMode(), defaults: defaults),
            points: PointsWorkspace(
                repository: PointSetRepository(sync: r.sync, newId: { UUID().uuidString }), views: InMemoryPointViewStore()),
            threats: nil, defaults: defaults)
        #expect(again.choices.pack == ContentPack.Choices())
        #expect(!again.choices.threats)
    }

    @Test func aGridOverTooLargeAnAreaIsSaidToBeLeftOut() async throws {
        let lz = try await workspace()
        _ = await lz.newAt(LatLon(lat: 34.6, lon: -84.2))
        _ = await lz.newAt(LatLon(lat: 47.6, lon: -122.3))  // Georgia to Seattle
        let (ff, _) = hub(lz, routeWorkspace())
        ff.choices.pack.grid = true
        let file = try #require(await ff.send(name: "WIDE"))
        let archive = try Archive(data: file.bytes, accessMode: .read)
        #expect(!archive.contains { $0.path.contains("/layers/MGRS") })
        #expect(ff.leftOut?.contains("MGRS grid") == true)
    }
}
