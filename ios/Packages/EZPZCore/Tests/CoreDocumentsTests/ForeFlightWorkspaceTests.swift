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

    /// While a mission pack is open the mission is the pack's, never the person's own LZ/PZs, which are set aside.
    @Test func anOpenMissionPackIsTheMission() async throws {
        let lz = try await workspace()
        _ = try #require(await lz.newAt(LatLon(lat: 34.6, lon: -84.2)))
        let (ff, _) = hub(lz, routeWorkspace())
        let data = try JSONTree.parse(
            #"{"target":{"lat":34.7,"lon":-84.3,"mgrs":"16S GD 1 1"},"status":"analyzed","graphics":{},"analysis":{}}"#)
        let routes = try JSONTree.parse(##"{"version":1,"routes":[{"id":"r1","name":"R","color":"#ff0000","points":[]}]}"##)
        ff.openPack = {
            .init(
                name: "OP DK",
                items: [
                    .init(id: "pack:p:a", kind: "lz", name: "LZ ROBIN", data: data),
                    .init(id: "pack:p:b", kind: "route", name: "ROUTES 1", data: routes),
                ])
        }
        #expect(ff.defaultName == "OP DK")
        let mission = await ff.mission(name: ff.defaultName)
        #expect(mission["lzs"]?.arrayValue?.elements.map { $0["name"]?.stringValue } == ["LZ ROBIN"])
        #expect(mission["routeSets"]?.arrayValue?.elements.map { $0["name"]?.stringValue } == ["ROUTES 1"])
        ff.documents = { [.init(id: .pack("p", item: "d"), name: "OPORD", detail: "6 pages")] }
        ff.documentPdf = { _ in Data("%PDF-1.4".utf8) }
        await ff.refresh()
        #expect(ff.places.map(\.name) == ["LZ ROBIN"])
        ff.ticked = [.pack("p", item: "d")]
        let file = try #require(await ff.send(name: "OP DK"))
        let paths = try Archive(data: file.bytes, accessMode: .read).map(\.path)
        #expect(paths.contains { $0.hasPrefix("OP DK/navdata/") && $0.hasSuffix("OPORD.PDF") })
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

    @Test func eachAnalysedLzTakesItsCardOnItsWaypoint() async throws {
        let lz = try await workspace()
        _ = await lz.newAt(LatLon(lat: 34.7, lon: -84.3))  // not analysed: no card
        _ = await lz.newAt(LatLon(lat: 34.6, lon: -84.2))
        lz.analyze()
        await settle { lz.analysis.status == .idle }
        #expect(lz.rename("LZ HAWK") == nil)
        let (ff, _) = hub(lz, routeWorkspace())
        await ff.refresh()
        #expect(ff.cardCount == 0)  // nobody to draw one
        var drawn: [String] = []
        ff.drawCard = { diagram, form in
            drawn.append(diagram.name)
            return Data("%PDF \(form.label) \(form.name)".utf8)
        }
        await ff.refresh()
        #expect(ff.cardCount == 1)
        let file = try #require(await ff.send(name: "OP DK"))
        #expect(drawn == ["LZ HAWK"] && ff.leftOut == nil && ff.doing == nil)
        let archive = try Archive(data: file.bytes, accessMode: .read)
        let card = try #require(archive.first { $0.path.hasSuffix(".PDF") })
        var bytes = Data()
        _ = try archive.extract(card) { bytes.append($0) }
        #expect(String(decoding: bytes, as: UTF8.self) == "%PDF LZ HAWK")
        // Its name begins with its waypoint's, which is how ForeFlight attaches it.
        let mission = await ff.mission(name: "OP DK")
        let waypoint = try #require(ContentPack.waypoints(mission, lzs: true, routes: true, points: true).first { $0.lz == 1 })
        #expect(card.path == "OP DK/navdata/\(waypoint.name)LZ card.PDF")

        // Without the LZ/PZs there is no waypoint to put it on, and nothing is drawn.
        ff.choices.pack.lzs = false
        _ = await ff.send(name: "OP DK")
        #expect(drawn.count == 1)
    }

    @Test func aCardThatCannotBeDrawnIsLeftOutAndSaid() async throws {
        let lz = try await workspace()
        _ = await lz.newAt(LatLon(lat: 34.6, lon: -84.2))
        lz.analyze()
        await settle { lz.analysis.status == .idle }
        let (ff, _) = hub(lz, routeWorkspace())
        ff.retryAfter = .zero
        var asked = 0
        ff.drawCard = { _, _ in
            asked += 1
            throw CocoaError(.fileReadUnknown)
        }
        let file = try #require(await ff.send(name: "OP DK"))
        #expect(ff.leftOut == "Left out of the pack: LZ/PZ 1's card: its map could not be drawn.")
        #expect(asked == 3)
        #expect(try !Archive(data: file.bytes, accessMode: .read).contains { $0.path.hasSuffix(".PDF") })
        // A refusal that passes costs nothing.
        ff.drawCard = { _, _ in
            asked += 1
            if asked < 5 { throw CocoaError(.fileReadUnknown) }
            return Data("%PDF".utf8)
        }
        _ = await ff.send(name: "OP DK")
        #expect(ff.leftOut == nil && asked == 5)
    }

    @Test func choicesKeptBeforeCardsWereOfferedKeepTheRest() throws {
        let old = Data(#"{"pack":{"routes":false,"lzs":true,"measures":true,"grid":true,"points":false},"threats":false}"#.utf8)
        let read = try JSONDecoder().decode(ForeFlightWorkspace.Choices.self, from: old)
        #expect(read.cards && !read.threats && read.pack.grid && !read.pack.routes)
    }
}
