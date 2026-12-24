import CoreJS
import CoreModel
import Foundation

/// A doghouse on each leg of a route, between two of its route points, as a crew draws them on a strip map: in the roof the point the
/// leg flies to, then the leg's true course, its time, its length in km and its planned airspeed, from the route's plan
/// (`RouteCalc.computeRoutePlan`). It stands at the middle of the leg's longest straight stretch, clear of the line on the right of
/// the way it is flown, turned to that way. Every one is drawn the same size at a zoom, whatever its leg, smaller as the map zooms out
/// (the owner, 2026-12-07), down to a mark that is not meant to be read, never put away.
/// The web's `routeDoghouses.js`, held to contracts/fixtures/routes/doghouses.json.
public enum RouteDoghouses {
    /// The zoom (Leaflet's) at which, and nearer, a doghouse is drawn at full size.
    public static let fullZoom = 13.0
    /// The smallest it is drawn on the screen.
    public static let minScale = 0.1
    /// In a mission overlay's file: what is written in one still reads when ForeFlight is zoomed in on it.
    public static let minExportScale = 0.75
    /// The box's half-length along the leg and half-width across it, in points, and the gap kept between it and the line.
    public static let halfLengthPt = 58.0
    public static let halfWidthPt = 30.0
    public static let gapPt = 14.0
    static let nmToKm = 1.852

    /// What a doghouse says.
    public struct Box: Hashable, Sendable {
        public var id: String
        public var heading: String
        public var minutes: String
        public var seconds: String
        public var distance: String
        public var airspeed: String
    }

    /// One leg's doghouse: where it stands, which way it is turned (the leg's true course), how far from the line its middle stands in
    /// its own frame (x across to the right, y along it backwards), and what it says.
    public struct Doghouse: Hashable, Sendable {
        public var key: String
        public var lat: Double
        public var lon: Double
        public var rotation: Double
        public var offsetX: Double
        public var offsetY: Double
        public var box: Box
    }

    /// "CP3" for ".CP3": a point's name as its label on the map has it.
    public static func roofName(_ name: String?) -> String {
        let text = name ?? ""
        return Js.trim(text.hasPrefix(".") ? String(text.dropFirst()) : text)
    }

    /// A leg's time as the doghouse's two halves, "07" and "05" for 425 s; "--" for each with no time.
    public static func legTime(_ seconds: Double?) -> (minutes: String, seconds: String) {
        guard let seconds, seconds.isFinite else { return ("--", "--") }
        let total = Js.round(seconds)
        return (padded(String(Int64(floor(total / 60))), 2), padded(String(Int64(total.truncatingRemainder(dividingBy: 60))), 2))
    }

    /// A true course as the route panel writes it: "045".
    public static func courseText(_ degrees: Double?) -> String {
        guard let degrees, degrees.isFinite else { return "---" }
        return padded(String(Int64(Js.round(degrees))), 3)
    }

    static func padded(_ text: String, _ width: Int) -> String {
        String(repeating: "0", count: max(0, width - text.count)) + text
    }

    /// Where the box's middle stands from the line, in points in the box's own frame: on the right of the stretch it stands beside,
    /// far enough that the box, turned to the course, clears the line however far the stretch runs from the course.
    public static func sideOffset(course: Double, stretch: Double) -> (x: Double, y: Double) {
        let off = (stretch - course) * Double.pi / 180
        let reach = halfLengthPt * abs(sin(off)) + halfWidthPt * abs(cos(off)) + gapPt
        func tenths(_ value: Double) -> Double { Js.round(value * 10) / 10 + 0 }
        return (tenths(reach * cos(off)), tenths(reach * sin(off)))
    }

    /// Zoom-0 pixels back to a place: the inverse of `project0`.
    static func unproject0(_ x: Double, _ y: Double) -> (lat: Double, lon: Double) {
        (atan(sinh(Double.pi * (1 - (2 * y) / 256))) * 180 / Double.pi, (x / 256) * 360 - 180)
    }

    /// The middle of a leg's longest straight stretch (the first of equal ones), that stretch's bearing on the screen, and the leg's
    /// whole length as it is drawn, in zoom-0 pixels.
    static func placeOnLeg(_ points: ArraySlice<RoutePoint>) -> (x: Double, y: Double, bearing: Double, length: Double) {
        let pixels = points.map { GraphicScale.project0($0.lat, $0.lon) }
        var length = 0.0
        var longest = -1.0
        var at = pixels[0]
        var bearing = 0.0
        for i in pixels.indices.dropFirst() {
            let a = pixels[i - 1]
            let b = pixels[i]
            let stretch = hypot(b.x - a.x, b.y - a.y)
            length += stretch
            if stretch > longest {
                longest = stretch
                at = ((a.x + b.x) / 2, (a.y + b.y) / 2)
                bearing = atan2(b.x - a.x, a.y - b.y) * 180 / Double.pi
            }
        }
        return (at.x, at.y, bearing, length)
    }

    /// Each leg's doghouse for the routes shown (a route hidden on the map has none).
    public static func of(_ routes: [SketchRoute]) -> [Doghouse] {
        var doghouses: [Doghouse] = []
        for route in routes where route.visible {
            guard route.points.allSatisfy({ $0.lat.isFinite && $0.lon.isFinite }) else { continue }
            let ampsIndex = route.points.indices.filter { !RouteCalc.planPoints([route.points[$0]]).isEmpty }
            guard ampsIndex.count >= 2 else { continue }
            let plan = RouteCalc.computeRoutePlan(route.points, route.plan, elevationsFt: route.elevations)
            for (i, leg) in plan.legs.enumerated() where i + 1 < ampsIndex.count {
                let from = ampsIndex[i]
                let to = ampsIndex[i + 1]
                let placed = placeOnLeg(route.points[from...to])
                guard placed.length > 0 else { continue }
                let (lat, lon) = unproject0(placed.x, placed.y)
                let rotation = leg.courseTrueDeg.isFinite ? leg.courseTrueDeg : 0
                let offset = sideOffset(course: rotation, stretch: placed.bearing)
                let time = legTime(leg.timeSec)
                let speed = leg.airspeed.value
                let roof = roofName(route.points[to].name)
                doghouses.append(
                    Doghouse(
                        key: "\(route.id):\(i):\(leg.fromId ?? "undefined"):\(leg.toId ?? "undefined")",
                        lat: lat, lon: lon, rotation: rotation, offsetX: offset.x, offsetY: offset.y,
                        box: Box(
                            id: roof.isEmpty ? roofName(leg.toName) : roof,
                            heading: courseText(leg.courseTrueDeg),
                            minutes: time.minutes, seconds: time.seconds,
                            distance: leg.distNm.isFinite ? JsNumber.toFixed(leg.distNm * nmToKm, 1) : "--",
                            airspeed: speed.isFinite ? JsNumber.toText(Js.round(speed)) : "--")))
            }
        }
        return doghouses
    }

    /// How large every leg's doghouse is drawn at a map zoom (Leaflet's: MapLibre's plus one): 1 at `fullZoom` and nearer, half that two
    /// levels out, never below `min`; to a hundredth. No zoom draws it whole.
    public static func scale(zoom: Double?, min: Double = minScale) -> Double {
        guard let zoom, zoom.isFinite else { return 1 }
        return Js.round(Swift.min(1, Swift.max(min, pow(2, (zoom - fullZoom) / 2))) * 100) / 100
    }
}
