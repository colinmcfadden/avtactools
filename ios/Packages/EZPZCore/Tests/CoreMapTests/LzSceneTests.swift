import CoreJS
import CoreMap
import CoreModel
import CorePlanning
import Testing

/// What the map draws for an LZ/PZ (Android's `LzSceneTest` and `GraphicHitTestTest`, in part).
@Suite struct LzSceneTests {
    func analysed() -> Diagram {
        var d = DiagramNormalizer.fromTarget(.array([.number(34.6), .number(-84.2)]), id: "lz", name: "HAWK")!
        let square: [[Double]] = [[34.6005, -84.2005], [34.6005, -84.1995], [34.5995, -84.1995], [34.5995, -84.2005]]
        d = DiagramOps.afterAnalysis(d, .object(["detectedLZ": .array(square.map { p in .array(p.map { .number($0) }) })]))
        return d
    }

    @Test func theVectorPartCarriesARoleForEachLayer() throws {
        var d = analysed()
        let heli = PlanningGraphics.placeHelicopter(LatLon(lat: 34.6, lon: -84.2), [], .fallback, { _ in .fallback }, id: .number(1))
        d = DiagramOps.upsertGraphic(d, "helicopters", .object(heli))
        let scene = LzScene.of(d, selected: GraphicRef(collection: "helicopters", key: "1"))
        let json = try JSONTree.parse(scene.geoJson())
        let roles = json["features"]!.arrayValue!.compactMap { $0["properties"]?["role"]?.stringValue }
        #expect(roles.filter { $0 == "boundary" }.count == 1)
        #expect(roles.filter { $0 == "corner" }.count == 4)
        #expect(roles.contains("ring"))  // the keep-out ring round the held aircraft
        #expect(roles.last == "target")
        #expect(scene.doghouses.count == 2)
        #expect(scene.selectedAt == LatLon(lat: 34.6, lon: -84.2))
        var hidden = d
        hidden.view.showLZOutline = false
        let none = try JSONTree.parse(LzScene.of(hidden).geoJson())["features"]!.arrayValue!
        #expect(!none.contains { $0["properties"]?["role"]?.stringValue == "boundary" })
    }

    @Test func twoAircraftTooCloseAreRedWithTheGapBetweenTheirTips() {
        var d = analysed()
        for (i, lon) in [-84.2, -84.19985].enumerated() {
            d = DiagramOps.upsertGraphic(
                d, "helicopters",
                .object(["id": .number(Double(i + 1)), "lat": .number(34.6), "lon": .number(lon), "rotation": .number(0)]))
        }
        let scene = LzScene.of(d)
        #expect(scene.separations.count == 1)
        #expect(scene.separations[0].violating)
        #expect(scene.aircraft.allSatisfy { $0.violating })
    }

    @Test func aTapHoldsTheNearestAndASectorOnlyWhenNothingElse() {
        let d = analysed()
        let scene = LzScene.of(d)
        // A flat projection: a degree is 100,000 points.
        func project(_ p: LatLon) -> CoreMap.ScreenPoint? { CoreMap.ScreenPoint(x: (p.lon + 84.2) * 100_000, y: -(p.lat - 34.6) * 100_000) }
        let doghouse = scene.doghouses[0]
        let at = project(doghouse.at)!
        #expect(LzHitTest.graphic(scene, at: CoreMap.ScreenPoint(x: at.x + 5, y: at.y), zoom: 17, project: project) == doghouse.ref)
        #expect(LzHitTest.graphic(scene, at: CoreMap.ScreenPoint(x: 1e6, y: 1e6), zoom: 17, project: project) == nil)
        let corner = project(scene.boundary[2])!
        #expect(LzHitTest.corner(scene, at: corner, project: project) == BoundaryCornerRef(drawn: false, index: 2))
    }

    @Test func theSlopeImageIsReadFromItsDataUri() {
        let image = SlopeImage(south: 0, west: 0, north: 1, east: 1, dataUri: "data:image/png;base64,iVBORw0KGgo=")
        #expect(image.png?.count == 8)
        #expect(SlopeImage(south: 0, west: 0, north: 1, east: 1, dataUri: "nonsense").png == nil)
    }
}
