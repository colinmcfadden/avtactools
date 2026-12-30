import CoreDocuments
import CoreModel
import CoreNetwork
import CorePlanning
import Foundation
import Testing

/// Stands in for the server's two planning calls. `onAsk` runs while the answer is out, to move a point meanwhile.
final class StubPlanning: PlanningApi, @unchecked Sendable {
    var winds: Result<[(id: String, wind: PointWindDto)], Error> = .success([])
    var feet: Result<[Double?], Error> = .success([])
    var onAsk: (@MainActor () -> Void)?
    var asked: [WindQuestion] = []

    func elevations(_ points: [LatLon]) async throws -> [Double?] {
        if let onAsk { await onAsk() }
        return try feet.get()
    }

    func routeWinds(_ points: [WindQuestion]) async throws -> [(id: String, wind: PointWindDto)] {
        asked = points
        if let onAsk { await onAsk() }
        return try winds.get()
    }
}

/// Winds and ground elevations fetched for a route (Android's `RoutePlanningTest`).
@MainActor
@Suite struct RoutePlanningTests {
    static let route = SketchRoute(
        id: "r", name: "A", color: "#2563eb",
        points: [
            RoutePoint(id: "p1", lat: 34.6, lon: -84.2, kind: "amps", ptType: "target", name: ".TGT"),
            RoutePoint(id: "s1", lat: 34.65, lon: -84.25, kind: "shaping"),
            RoutePoint(id: "p2", lat: 34.7, lon: -84.3, kind: "amps", ptType: "ip", name: ".RP"),
        ])

    func rig(_ api: StubPlanning) async throws -> (RoutePlanning, RouteSession, String) {
        let r = routeRig()
        let set = try await r.repository.create(name: "SET", routes: [Self.route])
        let session = RouteSession.routes(r.repository, wait: ManualWait().wait)
        _ = try await session.open(set.id)
        return (RoutePlanning(api: api, session: session), session, set.id)
    }

    @Test func groundLandsOnlyOnPointsStillWhereTheyWereAskedFor() async throws {
        let api = StubPlanning()
        api.feet = .success([1200, 1300])
        let (planning, session, id) = try await rig(api)
        api.onAsk = { session.edit("Move") { $0.withPointMoved("r", "p2") { LatLon(lat: $0.lat + 0.01, lon: $0.lon) } } }
        let steps = session.undoDepth
        let outcome = await planning.fetchElevations(setId: id, routeId: "r")
        #expect(
            outcome
                == .done(
                    "Ground elevations for 1 of 2 points. One point moved or went while they were fetched, so it has none from this fetch.")
        )
        #expect(session.active?.route("r")?.elevations["p1"] == 1200)
        #expect(session.active?.route("r")?.elevations["p2"] == nil)
        #expect(session.undoDepth == steps + 1)  // the move; the fetch is no step
        // Undone, the move's step keeps what the fetch put on the point that stayed.
        _ = session.undoLast()
        #expect(session.active?.route("r")?.elevations["p1"] == 1200)
    }

    @Test func windsAreMergedAndSaidBySource() async throws {
        let api = StubPlanning()
        api.winds = .success(try recorded("route-winds", as: RouteWindsResponse.self).winds.filter { ["p1", "p2"].contains($0.id) })
        let (planning, session, id) = try await rig(api)
        #expect(await planning.fetchWinds(setId: id, routeId: "r") == .done("2 points · 1 METAR, 1 TAF"))
        #expect(api.asked.map(\.id) == ["p1", "p2"])
        #expect(session.active?.route("r")?.plan.perPoint["p2"]?.wind?.dirTrue == 300)
    }

    @Test func aFailureIsSaidInTheAppsWordsAndChangesNothing() async throws {
        let api = StubPlanning()
        api.winds = .failure(ApiError(.network(requestMayHaveBeenSent: false), status: 0, message: "Traceback…"))
        let (planning, session, id) = try await rig(api)
        let before = session.active
        #expect(
            await planning.fetchWinds(setId: id, routeId: "r")
                == .failed("There is no connection to the server, so the winds could not be fetched."))
        #expect(session.active == before)
        api.winds = .success([])
        #expect(await planning.fetchWinds(setId: id, routeId: "r") == .done("No reporting stations were found near this route."))
        #expect(await planning.fetchWinds(setId: "other", routeId: "r") == .failed("That route is no longer open."))
    }
}
