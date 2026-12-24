import CoreModel
import CorePlanning
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// Held to the files the web itself exports (`contracts/fixtures/msnx/sketch-*.msnx`), built there with a stub that hands out the ids
/// `00000000-0000-4000-8000-000000000001`, `…02`, and so on. A counter in the same order gives the same ids, so a part that differs
/// differs in *content*: the comparison is of the parsed documents (names, namespaces, attributes, text, order), not of bytes, because
/// the two serializers need not agree on how to write the same document.
@Suite struct MsnxWriterFixtureTests {
    let template: Data
    let today = LocalDate(year: 2026, month: 7, day: 15)
    let parts = [
        "mission.gpx", "mission/points.xml", "mission/legs.xml", "mission/segments.xml", "mission/routes.xml", "mission/mission.xml",
        "mission/missionsummary.xml",
    ]

    init() throws { template = try Fixtures.repositoryBytes("frontend/public/msnx_template.msnx") }

    static func point(_ id: String, _ lat: Double, _ lon: Double, _ kind: String?, _ ptType: String?, _ name: String) -> RoutePoint {
        RoutePoint(id: id, lat: lat, lon: lon, kind: kind, ptType: ptType, name: name)
    }

    let sketch = SketchRoute(
        id: "sketch-1", name: "FIXTURE ROUTE", color: "#FF453A",
        points: [
            point("s1", 34.5, -84.2, "amps", "turn", ".SP"),
            point("sh1", 34.52, -84.15, "shaping", nil, ""),
            point("c1", 34.55, -84.05, "amps", "ip", ".IP1"),
            point("sh2", 34.58, -84.02, "shaping", nil, ""),
            point("sh3", 34.6, -84.0, "shaping", nil, ""),
            point("t1", 34.65, -83.95, "amps", "target", ".LZ1"),
        ],
        plan: RoutePlan(
            airspeed: Airspeed(110, "indicated"), altitude: AltitudeSetting(500, "agl"), wind: Wind(dirTrue: 270, speedKts: 15), tempC: 25,
            date: "2026-07-15",
            perPoint: [
                "c1": PointOverride(altitude: AltitudeSetting(1800, "msl"), wind: Wind(dirTrue: 300, speedKts: 20)),
                "t1": PointOverride(clock: "10:00:00"),
            ]),
        elevations: ["s1": 1200, "c1": 1500, "t1": 1350]
    )

    let second = SketchRoute(
        id: "sketch-2", name: "SECOND ROUTE", color: "#0A84FF",
        points: [
            point("a1", 34.4, -84.3, "amps", "turn", ".SP"),
            point("a2", 34.45, -84.1, "amps", "turn", ".CP1"),
            point("a3", 34.5, -83.9, "amps", "target", ".PZ1"),
        ],
        plan: RoutePlan(airspeed: Airspeed(90, "ground"), altitude: AltitudeSetting(200, "agl"), date: "2026-07-15")
    )

    // The edges the two routes above do not reach (the web's EDGES, NOON and MIDNIGHT): an empty name, no kind, an unknown type, shaping
    // points before the first and after the last AMPS point, both hemispheres, special characters, MSL, a charted elevation, and clocks
    // either side of noon and midnight.
    var edges: SketchRoute {
        var e1 = Self.point("e1", 0, 0, "amps", "weird", "")
        e1.ele = 12.5
        var e2 = Self.point("e2", -12.5, -84.2, "shaping", nil, "")
        e2.ele = 7
        var e4 = Self.point("e4", -12.3, 20.6, "amps", "target", ".LZ2")
        e4.chartElevationFt = 800
        return SketchRoute(
            id: "sketch-3", name: "R&D <TEST> \"edges\"", color: "#32D74B",
            points: [
                Self.point("e0", 34.1, -84.1, "shaping", nil, ""), e1, e2, RoutePoint(id: "e3", lat: -12.4, lon: 20.5, name: ".A&B"), e4,
                Self.point("e5", -12.2, 20.7, "shaping", nil, ""),
            ],
            plan: RoutePlan(
                airspeed: Airspeed(95, "true"), altitude: AltitudeSetting(300, "msl"), wind: Wind(dirTrue: 90, speedKts: 5),
                date: "2026-12-31",
                perPoint: [
                    "e3": PointOverride(altitude: AltitudeSetting(200, "agl"), airspeed: Airspeed(70, "weird")),
                    "e1": PointOverride(clock: "23:50:00"),
                ]),
            elevations: ["e1": 500, "e3": 1500]
        )
    }

    func clockWalk(_ name: String, _ first: String) -> SketchRoute {
        let initial = String(name.prefix(1))
        return SketchRoute(
            id: "sketch-\(name)", name: name, color: "#0A84FF",
            points: (0...3).map { i in
                Self.point("\(initial)\(i)", 34.5 + Double(i) * 0.05, -84.2, "amps", i == 3 ? "target" : "turn", ".\(initial)\(i)")
            },
            plan: RoutePlan(
                airspeed: Airspeed(60, "ground"), wind: Wind(dirTrue: 0, speedKts: 0), date: "2026-07-15",
                perPoint: ["\(initial)0": PointOverride(clock: first)])
        )
    }

    func assertSameAsWeb(_ fixture: String, _ built: Data) throws {
        let d = try MsnxTest.differingPart(try Fixtures.bytes("msnx/\(fixture)"), built, parts, fixture)
        #expect(d == nil, "\(d ?? "")")
    }

    @Test func aSketchedRouteIsExportedAsTheWebExportsIt() throws {
        let built = try MsnxWriter.build(
            template: template, routes: [sketch], missionName: "Fixture mission", newId: MsnxTest.counter(), today: today)
        try assertSameAsWeb("sketch-export.msnx", built)
    }

    @Test func twoRoutesInOneMissionAreExportedAsTheWebExportsThem() throws {
        let built = try MsnxWriter.build(
            template: template, routes: [sketch, second], missionName: "Two routes", newId: MsnxTest.counter(), today: today)
        try assertSameAsWeb("sketch-two-routes.msnx", built)
    }

    @Test func theCasesTheFirstTwoDoNotReachAreExportedAsTheWebExportsThem() throws {
        let built = try MsnxWriter.build(
            template: template, routes: [edges, clockWalk("NOON", "11:58:30"), clockWalk("MIDNIGHT", "23:58:30")],
            missionName: "Edges & <more>", newId: MsnxTest.counter(), today: today)
        try assertSameAsWeb("sketch-edges.msnx", built)
    }

    @Test func whatTheWriterDoesNotTouchIsCarriedThroughByteForByte() throws {
        let built = try MsnxTest.entries(
            try MsnxWriter.build(
                template: template, routes: [sketch], missionName: "Fixture mission", newId: MsnxTest.counter(), today: today))
        let original = try MsnxTest.entries(template)
        // The same entries, in the same order.
        #expect(original.map(\.name) == built.map(\.name))
        for (name, data) in original where !parts.contains(name) {
            #expect(MsnxTest.entry(built, name) == data, "\(name)")
        }
    }

    @Test func theMissionPartsCarryAByteOrderMarkAndOneDeclarationAndTheGpxHasNeitherMarkNorSecondDeclaration() throws {
        let built = try MsnxTest.entries(
            try MsnxWriter.build(
                template: template, routes: [sketch], missionName: "Fixture mission", newId: MsnxTest.counter(), today: today))
        for part in parts where part != "mission.gpx" {
            let bytes = Array(try #require(MsnxTest.entry(built, part)))
            #expect(bytes.starts(with: [0xEF, 0xBB, 0xBF] + Array("<?xml version=\"1.0\" encoding=\"utf-8\"?><".utf8)), "\(part)")
            #expect(utf8Text(bytes).components(separatedBy: "<?xml").count == 2, "\(part)")
        }
        let gpx = utf8Text(try #require(MsnxTest.entry(built, "mission.gpx")))
        #expect(gpx.hasPrefix("<?xml version=\"1.0\"?><gpx"))
        #expect(gpx.components(separatedBy: "<?xml").count == 2)
    }

    @Test func theFileItMakesIsOneTheReaderReadsBackAsTheRouteThatWentIn() throws {
        let built = try MsnxWriter.build(
            template: template, routes: [sketch, second], missionName: "Two routes", newId: MsnxTest.counter(), today: today)
        let mission = try MsnxReader.read(built)
        #expect(mission.routes.map(\.name) == ["FIXTURE ROUTE", "SECOND ROUTE"])
        // AMPS points only: the shaping points are geometry on a leg, not points of the route.
        #expect(mission.routes[0].points.filter { $0.kind != RoutePoint.kindShaping }.map(\.name) == [".SP", ".IP1", ".LZ1"])
        #expect(mission.routes[1].points.filter { $0.kind != RoutePoint.kindShaping }.map(\.name) == [".SP", ".CP1", ".PZ1"])
    }

    @Test func aRouteWithFewerThanTwoDesignatedPointsIsRefusedNamingIt() {
        var lonely = sketch
        lonely.points = [Self.point("s1", 34.5, -84.2, "amps", "turn", ".SP"), Self.point("sh1", 34.52, -84.15, "shaping", nil, "")]
        do {
            _ = try MsnxWriter.build(template: template, routes: [lonely], missionName: "x", newId: MsnxTest.counter(), today: today)
            Issue.record("a lonely route was exported")
        } catch {
            #expect(error.message.contains("FIXTURE ROUTE") && error.message.contains("two designated"), "\(error.message)")
        }
    }

    @Test func nothingToExportIsRefused() {
        #expect(throws: FormatError.self) {
            try MsnxWriter.build(template: template, routes: [], missionName: "x", newId: MsnxTest.counter(), today: today)
        }
    }

    @Test func somethingThatIsNotAMissionPackageIsRefused() {
        #expect(throws: FormatError.self) {
            try MsnxWriter.build(
                template: Data("not a zip".utf8), routes: [sketch], missionName: "x", newId: MsnxTest.counter(), today: today)
        }
    }
}
