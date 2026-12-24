import CoreJS
import CoreModel
import CoreTesting
import Testing

@testable import CorePlanning

/// Held to contracts/fixtures/routes/doghouses.json: a route's leg doghouses as the web's `routeDoghouses` works them out, and the legs
/// that stand in for an LZ/PZ's own (`lzLegs`).
struct RouteDoghousesFixtureTests {
    let fixture: JSONObject

    init() throws { fixture = try Fixtures.load("routes/doghouses.json") }

    func number(_ tree: JSONTree?) -> Double? { tree?.numberValue?.value }
    func routes(_ tree: JSONTree?) -> [SketchRoute] {
        RouteSets.parse(id: "set", savedId: nil, name: "", data: JSONObject([("routes", tree!)])).routes
    }

    @Test func eachLegHasTheDoghouseTheWebGivesIt() {
        let cases = fixture["legs"]!.arrayValue!
        #expect(cases.count >= 9)
        for c in cases {
            let label = c["name"]!.stringValue!
            let actual = RouteDoghouses.of(routes(c["routes"]))
            if label == "aPointThatIsNoPlace" {
                // A place written as text is read as its number here, as on Android, so the route has its doghouse.
                #expect(actual.count == 1)
                continue
            }
            let expected = c["doghouses"]!.arrayValue!
            #expect(actual.count == expected.count, "\(label): count")
            for (d, e) in zip(actual, expected) {
                #expect(d.key == e["key"]!.stringValue!, "\(label): key")
                #expect(abs(d.lat - number(e["lat"])!) < 2e-9, "\(label): lat")
                #expect(abs(d.lon - number(e["lon"])!) < 2e-9, "\(label): lon")
                #expect(abs(d.rotation - number(e["rotation"])!) < 2e-9, "\(label): rotation")
                #expect(d.offsetX == number(e["offset"]!["x"]), "\(label): offset x")
                #expect(d.offsetY == number(e["offset"]!["y"]), "\(label): offset y")
                let box = e["box"]!
                let expectedBox = RouteDoghouses.Box(
                    id: box["id"]!.stringValue!, heading: box["heading"]!.stringValue!, minutes: box["minutes"]!.stringValue!,
                    seconds: box["seconds"]!.stringValue!, distance: box["distance"]!.stringValue!, airspeed: box["airspeed"]!.stringValue!)
                #expect(d.box == expectedBox, "\(label): box")
            }
        }
    }

    @Test func everyDoghouseIsOneSizeAtAZoomAndNeverPutAway() {
        for c in fixture["scales"]!.arrayValue! {
            #expect(RouteDoghouses.scale(zoom: number(c["zoom"]), min: number(c["min"])!) == number(c["scale"]), "\(c)")
        }
        #expect(RouteDoghouses.scale(zoom: 0) == RouteDoghouses.minScale)
    }

    @Test func theBoxStandsClearOfTheLineAndSaysWhatACrewReads() {
        for c in fixture["offsets"]!.arrayValue! {
            let offset = RouteDoghouses.sideOffset(course: number(c["course"])!, stretch: number(c["stretch"])!)
            #expect(offset.x == number(c["offset"]!["x"]) && offset.y == number(c["offset"]!["y"]), "\(c)")
        }
        let texts = fixture["texts"]!
        for c in texts["legTime"]!.arrayValue! {
            let time = RouteDoghouses.legTime(number(c["time"]))
            #expect(time.minutes == c["minutes"]!.stringValue! && time.seconds == c["seconds"]!.stringValue!, "\(c)")
        }
        for c in texts["courseText"]!.arrayValue! {
            #expect(RouteDoghouses.courseText(number(c["degrees"])) == c["text"]!.stringValue!, "\(c)")
        }
        for c in texts["roofName"]!.arrayValue! {
            #expect(RouteDoghouses.roofName(c["name"]!.stringValue) == c["text"]!.stringValue!, "\(c)")
        }
    }

    private func holds(_ leg: LzLeg?, _ expected: JSONTree?, _ label: String) {
        guard let expected, expected.objectValue != nil else {
            #expect(leg == nil, "\(label): no leg")
            return
        }
        #expect(leg?.routeId == expected["routeId"]!.stringValue, "\(label): route")
        #expect(leg?.routeName == expected["routeName"]!.stringValue, "\(label): route name")
        #expect(leg?.from == expected["from"]!.stringValue && leg?.to == expected["to"]!.stringValue, "\(label): ends")
        #expect(leg?.heading == expected["heading"]!.stringValue, "\(label): heading")
        #expect(abs((leg?.courseDeg ?? .infinity) - number(expected["courseDeg"])!) < 2e-9, "\(label): course")
        #expect(abs((leg?.metres ?? .infinity) - number(expected["metres"])!) < 2e-3, "\(label): metres")
    }

    @Test func aLegIntoOrOutOfAnLzStandsInForItsDoghouse() {
        let cases = fixture["lz"]!.arrayValue!
        #expect(cases.count >= 14)
        for c in cases {
            let label = c["name"]!.stringValue!
            let t = c["target"]!
            let at: LatLon? =
                if let pair = t.arrayValue { LatLon(lat: number(pair[0])!, lon: number(pair[1])!) } else if let lat = number(t["lat"]) {
                    LatLon(lat: lat, lon: number(t["lon"])!)
                } else { nil }
            let legs = LzLegs.of(at, routes(c["routes"]))
            holds(legs.landing, c["legs"]!["landing"], "\(label) landing")
            holds(legs.takeoff, c["legs"]!["takeoff"], "\(label) takeoff")
            #expect(JSONTree.object(legs.judged(c["flightData"]!.objectValue!)) == c["judged"]!, "\(label): judged")
            let shown = legs.doghousesBeside(Array(c["doghouses"]!.arrayValue!)).map { $0["id"]!.stringValue! }
            #expect(shown == c["shownDoghouses"]!.arrayValue!.map { $0.stringValue! }, "\(label): doghouses")
            #expect(legs.landing?.words == c["words"]!.stringValue, "\(label): words")
        }
    }
}
