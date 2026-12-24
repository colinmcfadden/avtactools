import CoreModel
import Foundation

/// What can be done to the routes of a set beyond editing one route: joining two into one. The web's `routeSetOps.js`, held to
/// contracts/fixtures/routes/combine.json. Moving a route to another set is the workspace's (which set a route is in is not part of
/// the route).
public enum RouteSetOps {
    /// About a metre: two points put on the same local point, or one snapped onto the other, not two taps near each other.
    static let samePlaceDeg = 1e-5

    /// Whether the second route begins where the first ends, so the two share that point once joined.
    public static func meet(_ first: SketchRoute, _ second: SketchRoute) -> Bool {
        guard let end = first.points.last, let start = second.points.first else { return false }
        return abs(end.lat - start.lat) <= samePlaceDeg && abs(end.lon - start.lon) <= samePlaceDeg
    }

    /// Why two routes cannot be joined, in words, or nil when they can.
    public static func whyNot(_ first: SketchRoute?, _ second: SketchRoute?) -> String? {
        guard let first, let second else { return "That route is no longer here." }
        if first.id == second.id { return "A route cannot be joined to itself." }
        return nil
    }

    /// Two routes as one: `second`'s points after `first`'s, in the order each was drawn. The one route is `first` grown longer (its
    /// id, name, colour and whether it is shown), and `second` is no more (the caller takes it out of its set).
    ///
    /// - Where `second` begins on `first`'s last point, that place is one point of the route, `first`'s.
    /// - Every point keeps its type and name; one that started `second` is a waypoint once something comes before it.
    /// - The plan is `first`'s. Each of `second`'s named points that flew `second`'s own altitude, speed or wind takes it as its own
    ///   where `first`'s differs (not the point `second` started at, unless the two meet: the leg to it is `first`'s to fly). One point
    ///   holds the clock: `first`'s if it has one, else `second`'s.
    /// - A point of `second` whose id `first` already has gets a new one from `newPointId`, its plan values and ground with it.
    public static func combine(
        _ first: SketchRoute, _ second: SketchRoute, newPointId: () -> String = { UUID().uuidString.lowercased() }
    ) -> SketchRoute {
        let meets = meet(first, second)
        var taken = Set(first.points.compactMap(\.id))
        let added: [(was: String?, point: RoutePoint)] = second.points.dropFirst(meets ? 1 : 0).map { point in
            var copy = point
            if let id = point.id, taken.contains(id) { copy.id = newPointId() }
            if let id = copy.id { taken.insert(id) }
            if !first.points.isEmpty, point.role == "start" { copy.role = "waypoint" }
            return (point.id, copy)
        }

        let planA = first.plan
        let planB = second.plan
        var perPoint = planA.perPoint
        let firstHasClock = perPoint.values.contains { !($0.clock ?? "").isEmpty }
        for (index, item) in added.enumerated() where item.point.kind == "amps" {
            var own = item.was.flatMap { planB.perPoint[$0] } ?? PointOverride()
            if meets || index > 0 {
                if own.altitude == nil, planB.altitude != planA.altitude { own.altitude = planB.altitude }
                if own.airspeed == nil, planB.airspeed != planA.airspeed { own.airspeed = planB.airspeed }
                if own.wind == nil, let wind = planB.wind, wind != planA.wind { own.wind = wind }
            }
            if firstHasClock { own.clock = nil }
            if own != PointOverride(), let id = item.point.id { perPoint[id] = own }
        }
        // The clock `second` kept at the point the two share goes to that point, which is `first`'s.
        if meets, !firstHasClock, let startId = second.points[0].id, let clock = planB.perPoint[startId]?.clock, !clock.isEmpty,
            let shared = first.points.last?.id
        {
            var entry = perPoint[shared] ?? PointOverride()
            entry.clock = clock
            perPoint[shared] = entry
        }

        var elevations = first.elevations
        for item in added {
            guard let was = item.was, let id = item.point.id, let feet = second.elevations[was], elevations[id] == nil else { continue }
            elevations[id] = feet
        }

        var one = first
        one.points = first.points + added.map(\.point)
        one.plan.perPoint = perPoint
        one.elevations = elevations
        return one
    }
}
