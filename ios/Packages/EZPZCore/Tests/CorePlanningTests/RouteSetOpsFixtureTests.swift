import CoreJS
import CoreModel
import CoreTesting
import Testing

@testable import CorePlanning

/// Held to contracts/fixtures/routes/combine.json: two routes joined as the web's `combineRoutes` joins them, case by case.
struct RouteSetOpsFixtureTests {
    let fixture: JSONObject
    let json = ModelJSON(ignoreUnknownKeys: true, coerceInputValues: true)

    init() throws { fixture = try Fixtures.load("routes/combine.json") }

    func route(_ element: JSONTree) -> SketchRoute {
        let routes = RouteSets.parse(id: "set", savedId: nil, name: "", data: JSONObject([("routes", .array([element]))])).routes
        #expect(routes.count == 1)
        return routes[0]
    }

    @Test func twoRoutesAreJoinedAsTheWebJoinsThem() {
        let cases = fixture["combine"]!.arrayValue!
        #expect(cases.count >= 16)
        for c in cases {
            let label = c["label"]!.stringValue!
            let first = route(c["first"]!)
            let second = route(c["second"]!)
            #expect(RouteSetOps.meet(first, second) == c["meet"]!.boolValue!, "\(label): meet")
            var n = 0
            let one = RouteSetOps.combine(first, second) {
                n += 1
                return "n\(n)"
            }
            let differences = JSONCompare.differences(c["result"]!, json.encode(one))
            #expect(differences.isEmpty, "\(label): \(differences.prefix(8))")
        }
    }

    @Test func whyTwoRoutesCannotBeJoinedIsSaidInTheWebsWords() {
        let a = SketchRoute(id: "sketch-a", name: "A", color: "#FFD60A", points: [])
        let b = SketchRoute(id: "sketch-b", name: "B", color: "#BF5AF2", points: [])
        func named(_ tree: JSONTree?) -> SketchRoute? { tree?.stringValue.map { $0 == "sketch-a" ? a : b } }
        for c in fixture["why"]!.arrayValue! {
            let expected = c["why"]!.stringValue
            #expect(RouteSetOps.whyNot(named(c["first"]), named(c["second"])) == expected, "\(c["label"]!.stringValue!)")
        }
    }
}
