import CoreJS
import CoreModel
import Testing

@testable import CoreMap

/// What the map draws for a set of routes and what a tap on it picks (Android's `RouteSceneTest`, `RouteHitTestTest`).
@Suite struct RouteSceneTests {
    static func set() -> RouteSet {
        var a = SketchRoute(
            id: "a", name: "ALPHA", color: "#2563EB",
            points: [
                RoutePoint(id: "p1", lat: 0, lon: 0, kind: "amps", ptType: "target", name: ".TGT"),
                RoutePoint(id: "p2", lat: 0, lon: 0.001, kind: "shaping"),
                RoutePoint(id: "p3", lat: 0, lon: 0.002, kind: "amps", ptType: "ip", name: ".RP"),
                RoutePoint(id: "p4", lat: .nan, lon: 0.003, kind: "amps", ptType: "turn", name: ".CP1"),
            ])
        a.visible = true
        var hidden = SketchRoute(id: "h", name: "HIDDEN", color: "#000000", points: [RoutePoint(id: "x", lat: 1, lon: 1)])
        hidden.visible = false
        return RouteSet(id: "s", name: "S", routes: [a, hidden])
    }

    /// One degree is 100,000 points across, north up.
    static func project(_ p: LatLon) -> CoreMap.ScreenPoint? { CoreMap.ScreenPoint(x: p.lon * 100_000, y: -p.lat * 100_000) }

    @Test func drawsTheVisibleRoutesWithTheirPointsShapes() throws {
        let scene = RouteScene.of(Self.set(), selectedRouteId: "a", selectedPointId: "p3")
        #expect(scene.routes.map(\.id) == ["a"])
        let route = try #require(scene.routes.first)
        #expect(route.line.count == 3)  // the point with no position is not drawn
        #expect(route.pins.map(\.shape) == [.triangle, .circle, .square])
        #expect(route.pins.map(\.selected) == [false, false, true])
        #expect(scene.labelled.map(\.pin.name) == [".TGT", ".RP"])
        let json = try JSONTree.parse(scene.geoJson())
        let roles = json["features"]?.arrayValue?.compactMap { $0["properties"]?["role"]?.stringValue }
        #expect(roles == ["route", "shape", "pin", "pin"])
        #expect(json["features"]?[3]?["properties"]?["icon"]?.stringValue == "route-pin-square-held-_2563eb")
        // Not the held route: no shaping points.
        #expect(try JSONTree.parse(RouteScene.of(Self.set()).geoJson())["features"]?.arrayValue?.count == 3)
    }

    @Test func aTapPicksANamedPointBeforeALegAndOnlyWhatIsDrawn() {
        let held = RouteScene.of(Self.set(), selectedRouteId: "a")
        let plain = RouteScene.of(Self.set())
        // On the shaping point: it is drawn only on the held route.
        #expect(
            RouteHitTest.pick(held, at: CoreMap.ScreenPoint(x: 100, y: 0), reach: 24, project: Self.project)
                == RouteHit(routeId: "a", pointId: "p2"))
        #expect(
            RouteHitTest.pick(plain, at: CoreMap.ScreenPoint(x: 100, y: 0), reach: 24, project: Self.project)
                == RouteHit(routeId: "a", pointId: nil))
        // Near a named point.
        #expect(
            RouteHitTest.pick(plain, at: CoreMap.ScreenPoint(x: 195, y: 10), reach: 24, project: Self.project)
                == RouteHit(routeId: "a", pointId: "p3"))
        // Far from everything.
        #expect(RouteHitTest.pick(plain, at: CoreMap.ScreenPoint(x: 100, y: 200), reach: 24, project: Self.project) == nil)
    }

    @Test func aPointsPictureIsNamedForItsShapeColourAndHold() {
        #expect(RouteScene.pinImage(.triangle, "rgb(1, 2, 3)", held: false) == "route-pin-triangle-plain-rgb_1__2__3_")
        #expect(PinShape.of(nil) == .circle && PinShape.of("waypoint") == .circle)
    }
}
