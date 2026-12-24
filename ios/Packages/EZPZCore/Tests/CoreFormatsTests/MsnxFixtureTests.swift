import CoreJS
import CoreModel
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// Held to contracts/fixtures/msnx: real AMPS packages, including missions the web app itself exported, and what the web's reader makes
/// of each. The app has to open what the web writes, and what AMPS writes.
@Suite struct MsnxFixtureTests {
    let fixture: JSONObject
    let tolerance: Double
    let cases: [JSONTree]

    init() throws {
        fixture = try Fixtures.load("msnx/parse.json")
        tolerance = fixture["tolerance"]!.numberValue!.value
        cases = fixture["cases"]!.arrayValue!.elements
    }

    func testCase(_ name: String) -> JSONTree { cases.first { $0["name"]?.stringValue == name }! }

    func read(_ name: String) throws -> Mission {
        try MsnxReader.read(try Fixtures.bytes("msnx/\(testCase(name)["file"]!.stringValue!)"))
    }

    @Test func everyMissionReadsTheWayTheWebReadsIt() throws {
        #expect(cases.count >= 5, "the fixture shrank to \(cases.count)")
        for c in cases {
            let name = c["name"]!.stringValue!
            let mission = try read(name)
            let differences = JSONCompare.differences(c["expected"]!, ModelJSON().encode(mission), tolerance: tolerance)
            #expect(differences.prefix(12).isEmpty, "\(name): \(differences.prefix(12))")
        }
    }

    @Test func theAmpsTemplateIsAUH60LMissionWithOneRoute() throws {
        let mission = try read("template")
        #expect(mission.aircraft?.designation == "UH-60L")
        #expect(mission.routes.count == 1)
        let route = try #require(mission.routes.first)
        #expect(route.name == "NEPTUNE")
        #expect(route.points.count == 27)
        #expect(route.points.first?.role == "start")
    }

    @Test func shapingPointsAreToldApartFromRoutePointsByPointsXmlNotByName() throws {
        let route = try #require(try read("template").routes.first)
        let shaping = route.points.filter { $0.kind == RoutePoint.kindShaping }
        #expect(!shaping.isEmpty)
        #expect(shaping.allSatisfy { $0.ptType == nil })
        #expect(route.points.filter { $0.kind == "amps" }.allSatisfy { $0.ptType != nil })
    }

    @Test func pointsWithNoAmpsPointBehindThemKeepDistinctIdentitiesAndAreNotGivenInventedIds() throws {
        let points = try read("anonymous-points").routes.flatMap(\.points).filter { $0.id == nil }
        #expect(points.count == 2)
        #expect(Set(points.compactMap(\.uiId)).count == 2)
        #expect(points.allSatisfy { $0.kind == "shaping" })
    }

    @Test func aMissionTheWebExportedReadsBackAsWhatWasSketched() throws {
        let route = try #require(try read("sketch-export").routes.first)
        #expect(route.name == "FIXTURE ROUTE")
        #expect(route.points.map(\.name) == [".SP", ".Serpentine 1", ".IP1", ".Serpentine 1", ".Serpentine 2", ".LZ1"])
        #expect(route.points.map(\.ptType) == ["turn", nil, "ip", nil, nil, "target"])
        // The plan the web wrote comes back: indicated airspeed, the first point's altitude, a winds change.
        #expect(route.plan.airspeed.type == "indicated")
        #expect(route.plan.airspeed.value == 110)
        #expect(route.plan.wind?.dirTrue == 300)
        // A time on target was written, so the plan is anchored to a date.
        #expect(route.plan.date == "2026-07-15")
        #expect(route.plan.perPoint.values.contains { $0.clock != nil })
    }

    @Test func aPlanEditWrittenBackByTheWebReadsBackWithinRounding() throws {
        let route = try #require(try read("plan-edited").routes.first)
        let arrival = try #require(route.plan.perPoint.values.first { $0.airspeed?.value == 123 })
        #expect(arrival.airspeed?.type == "ground")
        #expect(arrival.altitude?.value == 1500)
        #expect(arrival.altitude?.ref == "msl")
        #expect(abs((arrival.wind?.dirTrue ?? 0) - 250) <= 1)
        #expect(abs((arrival.wind?.speedKts ?? 0) - 20) <= 1)
    }

    @Test func twoRoutesInOneMissionStayApart() throws {
        let routes = try read("sketch-two-routes").routes
        #expect(routes.map(\.name) == ["FIXTURE ROUTE", "SECOND ROUTE"])
        #expect(Set(routes.map(\.points.count)) == [6, 3])
        #expect(Set(routes.compactMap(\.segmentId)).count == 2)
    }

    @Test func anUnreadableFileSaysSo() {
        for bytes in [Data(), Data("this is not a zip file at all".utf8)] {
            #expect(throws: FormatError("Couldn't open this file as a .msnx mission archive.")) { try MsnxReader.read(bytes) }
        }
    }
}
