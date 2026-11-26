import CoreJS
import CoreModel
import Foundation

/// What a named route point is drawn as, by its AMPS type, as the web draws it (`MsnxRouteLayer`'s `createIcon`): an IP point (the SP,
/// the RP or an IP) a square, a target a triangle, and a turn point or a type this version does not know a circle.
public enum PinShape: String, Sendable, CaseIterable {
    case circle, square, triangle

    public static func of(_ ptType: String?) -> PinShape {
        switch ptType {
        case "ip": .square
        case "target": .triangle
        default: .circle
        }
    }
}

/// A point of a route as the map shows it: a named AMPS point is a `shape` in the route's colour; a shaping point only bends the line.
public struct RoutePin: Equatable, Sendable {
    public var id: String?
    public var at: LatLon
    public var name: String
    public var amps: Bool
    public var selected: Bool
    public var shape: PinShape
}

/// One route as drawn: its line through every point in flight order, and its points.
public struct RouteLine: Equatable, Sendable {
    public var id: String
    public var name: String
    public var color: String
    public var line: [LatLon]
    public var pins: [RoutePin]
    public var selected: Bool
}

/// What the map draws for the open set of routes (Android's `RouteScene`), as plain data so it is tested without a GPU. Only visible
/// routes are drawn. The route being worked on is drawn heavier and shows its shaping points; the others show their named points only.
public struct RouteScene: Equatable, Sendable {
    public var routes: [RouteLine] = []
    /// A route being drawn: a dashed line with a dot at each point, so the first is seen too.
    public var draft: [LatLon] = []

    public init(routes: [RouteLine] = [], draft: [LatLon] = []) {
        self.routes = routes
        self.draft = draft
    }

    public var isEmpty: Bool { routes.isEmpty && draft.isEmpty }

    /// The named pins of every drawn route, for the names the screen writes over the map.
    public var labelled: [(route: RouteLine, pin: RoutePin)] {
        routes.flatMap { r in r.pins.filter(\.amps).map { (r, $0) } }
    }

    /// The scene of `set` (nothing for none): its visible routes, `selectedRouteId` heavier with `selectedPointId` marked, and `draft`.
    public static func of(
        _ set: RouteSet?, selectedRouteId: String? = nil, selectedPointId: String? = nil, draft: [LatLon] = []
    ) -> RouteScene {
        guard let set else { return RouteScene(draft: draft) }
        let lines = set.routes.filter(\.visible).map { route -> RouteLine in
            let chosen = same(route.id, selectedRouteId)
            // A point with no position cannot be drawn, but is not lost.
            let placed = route.points.filter { $0.lat.isFinite && $0.lon.isFinite }
            return RouteLine(
                id: route.id, name: route.name, color: route.color, line: placed.map { LatLon(lat: $0.lat, lon: $0.lon) },
                pins: placed.map { p in
                    RoutePin(
                        id: p.id, at: LatLon(lat: p.lat, lon: p.lon), name: p.name ?? "", amps: p.kind == "amps",
                        selected: chosen && p.id != nil && same(p.id, selectedPointId), shape: PinShape.of(p.ptType))
                }, selected: chosen)
        }
        return RouteScene(routes: lines, draft: draft)
    }

    /// The name a named point's picture is given to the map under: one for each shape, colour and whether it is held, the colour kept
    /// to letters and digits so however it is written it names one picture.
    public static func pinImage(_ shape: PinShape, _ color: String, held: Bool) -> String {
        let safe = String(
            color.lowercased().unicodeScalars.map { ("0"..."9").contains($0) || ("a"..."z").contains($0) ? Character($0) : "_" })
        return "route-pin-\(shape.rawValue)-\(held ? "held" : "plain")-\(safe)"
    }

    /// The vector part as GeoJSON: the lines, then the held route's shaping points under the named ones, then the named points, then a
    /// route being drawn. Each feature has its `role`, and a route's its `color`.
    public func geoJson() -> String {
        var features: [JSONTree] = []
        for r in routes where r.line.count >= 2 {
            features.append(
                LzScene.feature(["role": .string("route"), "color": .string(r.color), "selected": .bool(r.selected)], LzScene.line(r.line)))
        }
        for r in routes where r.selected {
            for pin in r.pins where !pin.amps {
                features.append(
                    LzScene.feature(
                        ["role": .string("shape"), "color": .string(r.color), "selected": .bool(pin.selected)], LzScene.point(pin.at)))
            }
        }
        for r in routes {
            for pin in r.pins where pin.amps {
                features.append(
                    LzScene.feature(
                        [
                            "role": .string("pin"), "color": .string(r.color), "selected": .bool(pin.selected),
                            "shape": .string(pin.shape.rawValue),
                            "icon": .string(Self.pinImage(pin.shape, r.color, held: pin.selected)),
                        ], LzScene.point(pin.at)))
            }
        }
        if draft.count >= 2 { features.append(LzScene.feature(["role": .string("draft")], LzScene.line(draft))) }
        for p in draft { features.append(LzScene.feature(["role": .string("draft-vertex")], LzScene.point(p))) }
        return LzScene.collection(features)
    }

    static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a.utf16.elementsEqual(b.utf16)
    }
}

/// What a tap on the map was on: a route, and the point of it if the finger was on one.
public struct RouteHit: Equatable, Sendable {
    public var routeId: String
    public var pointId: String?

    public init(routeId: String, pointId: String?) {
        self.routeId = routeId
        self.pointId = pointId
    }
}

/// Which route, and which point of it, a tap was on (Android's `RouteHitTest`), worked out on the screen. A point within `reach` of
/// the finger, the nearest winning and a named point beating a shaping point at the same distance; only what is drawn can be hit, so the
/// shaping points of a route not being worked on cannot. Else a leg within `reach`, which picks the route and no point.
public enum RouteHitTest {
    public static func pick(_ scene: RouteScene, at finger: ScreenPoint, reach: Double, project: (LatLon) -> ScreenPoint?) -> RouteHit? {
        var best: RouteHit?
        var bestDistance = Double.greatestFiniteMagnitude
        var bestIsPin = false
        for route in scene.routes {
            for pin in route.pins where pin.amps || route.selected {
                guard let p = project(pin.at) else { continue }
                let d = hypot(finger.x - p.x, finger.y - p.y)
                if d > reach { continue }
                if d < bestDistance || (d == bestDistance && pin.amps && !bestIsPin) {
                    best = RouteHit(routeId: route.id, pointId: pin.id)
                    bestDistance = d
                    bestIsPin = pin.amps
                }
            }
        }
        if let best { return best }
        for route in scene.routes {
            let line = route.line.compactMap(project)
            guard line.count >= 2 else { continue }
            for i in 0..<(line.count - 1) {
                let d = LzHitTest.distance(finger, line[i], line[i + 1])
                if d <= reach && d < bestDistance {
                    best = RouteHit(routeId: route.id, pointId: nil)
                    bestDistance = d
                }
            }
        }
        return best
    }
}
