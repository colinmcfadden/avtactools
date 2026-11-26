import CoreModel
import CoreNetwork
import CorePlanning
import Foundation

/// The two server calls route planning makes: `ApiClient` in the app, a stand-in in tests.
public protocol PlanningApi: Sendable {
    func elevations(_ points: [LatLon]) async throws -> [Double?]
    func routeWinds(_ points: [WindQuestion]) async throws -> [(id: String, wind: PointWindDto)]
}

extension ApiClient: PlanningApi {
    public func elevations(_ points: [LatLon]) async throws -> [Double?] {
        try await elevations(points.map { LatLonPoint($0.lat, $0.lon) })
    }
}

/// What fetching something for a route came to: a line for the person (what was found), or why not, in words.
public enum PlanningOutcome: Equatable, Sendable {
    case done(String)
    case failed(String)
}

/// The two things a route asks the server for (Android's `RoutePlanning`): ground elevations, so altitudes read AGL and MSL and true
/// airspeed is worked out at the density altitude, and the wind at each named point (the latest observation, or the forecast for a
/// time ahead). Each is *fetched data*, not a planning decision: it lands in the route it was asked for through `RouteSession.update`,
/// so it is no step to undo, and it goes to that route even if another set was opened while the server answered.
///
/// **What was fetched for a place lands only on a point still there.** An answer takes seconds, and meanwhile the point can be moved
/// or taken away: the ground fetched for the place it left would measure its altitudes from the wrong ground. So each value is kept
/// only for a point at the place it was asked for, in each version of the set, and the person is told how many moved. A wind is the
/// same: once a plan value nothing marks it as fetched. **Not like the web**, which keeps whatever answers under the point's id.
///
/// With no connection the route is as it was and the person is told in the app's words, never the server's.
@MainActor
public final class RoutePlanning {
    let api: PlanningApi
    let session: RouteSession
    /// The device's zone, for turning a wall-clock time into the instant the weather service is asked about.
    var zone: () -> TimeZone = { .current }

    public init(api: PlanningApi, session: RouteSession) {
        self.api = api
        self.session = session
    }

    /// Fetches the wind at each named point of `routeId` in the open set `setId` and merges it into the route's plan.
    public func fetchWinds(setId: String, routeId: String) async -> PlanningOutcome {
        guard let route = open(setId)?.route(routeId) else { return .failed("That route is no longer open.") }
        guard let request = RouteWinds.request(route) else { return .failed("The route has no named points.") }
        let here = zone()
        let questions = request.points.map { q in
            WindQuestion(id: q.id, lat: q.lat, lon: q.lon, time: q.localTime.map { RouteWinds.instantText($0, here) })
        }
        let found: [(id: String, wind: PointWindDto)]
        do {
            found = try await api.routeWinds(questions)
        } catch is CancellationError {
            return .failed("The winds were not fetched.")
        } catch {
            return .failed(Self.reason(error, "winds"))
        }
        if found.isEmpty { return .done("No reporting stations were found near this route.") }
        let winds = OrderedMap(
            found.map { ($0.id, PointWind(dirTrue: Double($0.wind.dirTrue), speedKts: $0.wind.speedKts, tempC: $0.wind.tempC)) })
        let asked = Self.askedAt(request.amps)
        let moved = movedSince(setId, routeId, asked).intersection(found.map(\.id))
        if moved.count == found.count { return .failed(Self.everyPointMoved("winds")) }
        let applied =
            (try? await session.update(setId) { set in
                set.mapRoute(routeId) { r in
                    var r = r
                    r.plan = RouteWinds.merge(r.plan, Self.stillAt(r, asked), winds)
                    return r
                }
            }) ?? false
        if !applied { return .failed("That route is no longer here.") }
        let landed = found.filter { !moved.contains($0.id) }
        var sources: [(String, Int)] = []
        for w in landed {
            if let i = sources.firstIndex(where: { $0.0 == w.wind.source }) {
                sources[i].1 += 1
            } else {
                sources.append((w.wind.source, 1))
            }
        }
        let line =
            "\(landed.count) \(landed.count == 1 ? "point" : "points") · " + sources.map { "\($0.1) \($0.0)" }.joined(separator: ", ")
        return .done(moved.isEmpty ? line : line + "." + Self.movedWords(moved.count))
    }

    /// Fetches the ground elevation at each named point of `routeId` and keeps those the server could read with the route.
    public func fetchElevations(setId: String, routeId: String) async -> PlanningOutcome {
        guard let route = open(setId)?.route(routeId) else { return .failed("That route is no longer open.") }
        let amps = RouteElevations.points(route)
        if amps.isEmpty { return .failed("The route has no named points.") }
        let feet: [Double?]
        do {
            feet = try await api.elevations(amps.map { LatLon(lat: $0.lat, lon: $0.lon) })
        } catch is CancellationError {
            return .failed("The elevations were not fetched.")
        } catch {
            return .failed(Self.reason(error, "elevations"))
        }
        let found = RouteElevations.byPoint(amps, feet)
        if found.isEmpty { return .failed("The elevation service could not read the ground here.") }
        let asked = Self.askedAt(amps)
        let moved = movedSince(setId, routeId, asked).intersection(found.keys)
        if moved.count == found.count { return .failed(Self.everyPointMoved("ground elevations")) }
        let applied =
            (try? await session.update(setId) { set in
                set.mapRoute(routeId) { r in
                    let here = Set(Self.stillAt(r, asked).compactMap(\.id))
                    let kept = found.filter { key, _ in here.contains(key) }
                    if kept.isEmpty { return r }
                    var r = r
                    for (key, value) in kept { r.elevations = r.elevations.setting(key, value) }
                    return r
                }
            }) ?? false
        if !applied { return .failed("That route is no longer here.") }
        let landed = found.count - moved.count
        let line =
            landed == amps.count ? "Ground elevations for \(landed) points." : "Ground elevations for \(landed) of \(amps.count) points."
        return .done(line + Self.movedWords(moved.count))
    }

    private func open(_ setId: String) -> RouteSet? {
        guard let set = session.active, set.id.utf16.elementsEqual(setId.utf16) else { return nil }
        return set
    }

    // Each named point asked about, by id, and the place it was asked for.
    static func askedAt(_ points: [RoutePoint]) -> [String: LatLon] {
        var out: [String: LatLon] = [:]
        for p in points { if let id = p.id { out[id] = LatLon(lat: p.lat, lon: p.lon) } }
        return out
    }

    // The points of `route` still where they were asked about, in the route's order: what fetched data may land on.
    static func stillAt(_ route: SketchRoute, _ asked: [String: LatLon]) -> [RoutePoint] {
        route.points.filter { p in
            guard let id = p.id, let at = asked[id] else { return false }
            return at.lat == p.lat && at.lon == p.lon
        }
    }

    // The points asked about that the set showing now has elsewhere, or not at all. None when another set shows by now: the route is
    // changed as its stored record has it, and what moved there is not said.
    private func movedSince(_ setId: String, _ routeId: String, _ asked: [String: LatLon]) -> Set<String> {
        guard let route = open(setId)?.route(routeId) else { return [] }
        return Set(asked.keys).subtracting(Self.stillAt(route, asked).compactMap(\.id))
    }

    static func movedWords(_ count: Int) -> String {
        switch count {
        case 0: ""
        case 1: " One point moved or went while they were fetched, so it has none from this fetch."
        default: " \(count) points moved or went while they were fetched, so they have none from this fetch."
        }
    }

    static func everyPointMoved(_ what: String) -> String {
        "Every point moved or went while the \(what) were fetched, so none were kept. Fetch them again."
    }

    static func reason(_ error: Error, _ what: String) -> String {
        guard let e = error as? ApiError else { return "The \(what) could not be fetched. Try again in a moment." }
        switch e.kind {
        case .network: return "There is no connection to the server, so the \(what) could not be fetched."
        case .sessionEnded: return "Sign in again to fetch the \(what)."
        case .rateLimited: return "Too many requests. Wait a moment and try again."
        default: return "The \(what) could not be fetched. Try again in a moment."
        }
    }
}
