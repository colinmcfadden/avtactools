import CoreGeo
import CoreJS
import CoreModel
import Foundation

/// A leg of a route that flies into or out of an LZ/PZ: its route, the names of its ends as the route's doghouses write them, its true
/// course, that course as the flight data keeps a heading (`"060°"`), and how far its end at the LZ/PZ is from the target.
public struct LzLeg: Equatable, Sendable {
    public let routeId: String?
    public let routeName: String
    public let from: String
    public let to: String
    public let courseDeg: Double
    public let heading: String
    public let metres: Double

    /// What the slope tile says of a landing heading this leg gives: `"From ROUTE 2, RP to TGT"`.
    public var words: String {
        "From \(routeName.isEmpty ? "the route" : routeName)" + (from.isEmpty || to.isEmpty ? "" : ", \(from) to \(to)")
    }
}

/// The legs of the routes shown that fly into and out of an LZ/PZ, and what they do to its own doghouses (the owner, 2026-11-26): the
/// web's `lzLegs.js`, held to contracts/fixtures/routes/doghouses.json. A leg that arrives at the target stands in for the landing
/// doghouse, and one that leaves it for the takeoff doghouse: while one does, the LZ/PZ's own is not drawn and the heading is the leg's
/// true course, so the slope is judged on the course the route flies in. Nothing is written into the LZ/PZ.
///
/// A leg reaches the target where its named point there is within `reachM` of it: it arrives when that is the end it flies to and leaves
/// when it is the end it flies from, whichever end is the nearer (the one it flies to, of two as near). Of several, the one whose end is
/// nearest wins, the first of equal ones. A route hidden on the map stands in for nothing.
public struct LzLegs: Equatable, Sendable {
    /// How near the target a route's named point must be for its leg to reach the LZ/PZ, in metres.
    public static let reachM = 500.0
    public static let none = LzLegs(landing: nil, takeoff: nil)

    public let landing: LzLeg?
    public let takeoff: LzLeg?

    /// A true course as a heading the flight data keeps: whole degrees, 0 to 359, three digits and a degree sign.
    public static func headingText(_ course: Double) -> String {
        let whole = Js.round(course).truncatingRemainder(dividingBy: 360)
        return Doghouses.headingText((whole + 360).truncatingRemainder(dividingBy: 360))
    }

    public static func of(_ target: LatLon?, _ routes: [SketchRoute]) -> LzLegs {
        guard let target, target.lat.isFinite, target.lon.isFinite else { return none }
        func metres(_ p: RoutePoint) -> Double { GreatCircle.distanceNm(p.lat, p.lon, target.lat, target.lon) * 1852 }
        var landing: LzLeg?
        var takeoff: LzLeg?
        for route in routes where route.visible && route.points.allSatisfy({ $0.lat.isFinite && $0.lon.isFinite }) {
            let named = RouteCalc.planPoints(route.points)
            guard named.count >= 2 else { continue }
            let plan = RouteCalc.computeRoutePlan(route.points, route.plan, elevationsFt: route.elevations)
            for (i, leg) in plan.legs.enumerated() where i + 1 < named.count {
                guard leg.courseTrueDeg.isFinite, leg.distNm > 0 else { continue }
                let from = named[i]
                let to = named[i + 1]
                func made(_ metres: Double) -> LzLeg {
                    let a = RouteDoghouses.roofName(from.name)
                    let b = RouteDoghouses.roofName(to.name)
                    return LzLeg(
                        routeId: route.id, routeName: Js.trim(route.name), from: a.isEmpty ? RouteDoghouses.roofName(leg.fromName) : a,
                        to: b.isEmpty ? RouteDoghouses.roofName(leg.toName) : b, courseDeg: leg.courseTrueDeg,
                        heading: headingText(leg.courseTrueDeg), metres: metres)
                }
                let arriving = metres(to)
                let leaving = metres(from)
                if arriving <= leaving {
                    if arriving <= reachM, landing.map({ arriving < $0.metres }) ?? true { landing = made(arriving) }
                } else if leaving <= reachM, takeoff.map({ leaving < $0.metres }) ?? true {
                    takeoff = made(leaving)
                }
            }
        }
        return LzLegs(landing: landing, takeoff: takeoff)
    }

    /// The flight data with the headings of the legs that stand in for its doghouses.
    public func judged(_ flightData: JSONObject) -> JSONObject {
        var out = flightData
        if let landing { out = out.setting("landing_hdg", .string(landing.heading)) }
        if let takeoff { out = out.setting("takeoff_hdg", .string(takeoff.heading)) }
        return out
    }

    /// The doghouses less those a leg stands in for: the first landing and the first takeoff one, which give the flight data its headings.
    public func doghousesBeside(_ doghouses: [JSONTree]) -> [JSONTree] {
        let land = landing == nil ? nil : doghouses.firstIndex { $0.objectValue.map(Doghouses.isLanding) ?? false }
        let off = takeoff == nil ? nil : doghouses.firstIndex { $0.objectValue.map(Doghouses.isTakeoff) ?? false }
        return doghouses.enumerated().filter { $0.offset != land && $0.offset != off }.map(\.element)
    }

    /// The LZ/PZ as the routes fly it: what is drawn and judged, never what is saved.
    public func flown(_ diagram: Diagram) -> Diagram {
        guard landing != nil || takeoff != nil else { return diagram }
        var d = diagram
        d.flightData = judged(d.flightData)
        d.graphics.doghouses = doghousesBeside(d.graphics.doghouses)
        return d
    }
}
