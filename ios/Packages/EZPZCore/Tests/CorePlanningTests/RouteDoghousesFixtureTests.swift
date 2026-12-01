import CoreJS
import CoreModel
import CoreTesting
import Testing

@testable import CorePlanning

/// Held to contracts/fixtures/routes/doghouses.json: a route's leg doghouses as the web's `routeDoghouses` works them out.
struct RouteDoghousesFixtureTests {
    let fixture: JSONObject

    init() throws { fixture = try Fixtures.load("routes/doghouses.json") }

    func number(_ tree: JSONTree?) -> Double? { tree?.numberValue?.value }

    @Test func eachLegHasTheDoghouseTheWebGivesIt() {
        let cases = fixture["routes"]!.arrayValue!
        #expect(cases.count >= 10)
        for c in cases {
            let label = c["label"]!.stringValue!
            let routes = RouteSets.parse(id: "set", savedId: nil, name: "", data: JSONObject([("routes", c["routes"]!)])).routes
            let actual = RouteDoghouses.of(routes)
            let expected = c["doghouses"]!.arrayValue!
            #expect(actual.count == expected.count, "\(label): count")
            for (d, e) in zip(actual, expected) {
                #expect(d.key == e["key"]!.stringValue!, "\(label): key")
                #expect(abs(d.lat - number(e["lat"])!) < 2e-9, "\(label): lat")
                #expect(abs(d.lon - number(e["lon"])!) < 2e-9, "\(label): lon")
                #expect(abs(d.rotation - number(e["rotation"])!) < 2e-9, "\(label): rotation")
                #expect(abs(d.lengthPx0 - number(e["lengthPx0"])!) < 2e-12, "\(label): length")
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

    @Test func aDoghouseIsDrawnSmallerWhereItsLegIsShortAndNeverPutAway() {
        for c in fixture["scales"]!.arrayValue! {
            let length = number(c["lengthPx0"])!
            let zoom = number(c["zoom"])
            let scale =
                number(c["min"]).map { RouteDoghouses.scale(lengthPx0: length, zoom: zoom, min: $0) }
                ?? RouteDoghouses.scale(lengthPx0: length, zoom: zoom)
            #expect(scale == number(c["scale"]), "zoom \(String(describing: zoom))")
        }
    }

    @Test func theBoxStandsClearOfTheLineAndSaysWhatACrewReads() {
        for c in fixture["sideOffsets"]!.arrayValue! {
            let offset = RouteDoghouses.sideOffset(course: number(c["course"])!, stretch: number(c["stretch"])!)
            #expect(offset.x == number(c["offset"]!["x"]) && offset.y == number(c["offset"]!["y"]), "\(c)")
        }
        for c in fixture["legTimes"]!.arrayValue! {
            let seconds = c["seconds"]!.stringValue == "NaN" ? Double.nan : number(c["seconds"])
            let time = RouteDoghouses.legTime(seconds)
            #expect(time.minutes == c["time"]!["minutes"]!.stringValue! && time.seconds == c["time"]!["seconds"]!.stringValue!, "\(c)")
        }
        for c in fixture["courses"]!.arrayValue! {
            #expect(RouteDoghouses.courseText(number(c["degrees"])) == c["text"]!.stringValue!, "\(c)")
        }
        for c in fixture["roofs"]!.arrayValue! {
            #expect(RouteDoghouses.roofName(c["name"]!.stringValue) == c["roof"]!.stringValue!, "\(c)")
        }
    }
}
