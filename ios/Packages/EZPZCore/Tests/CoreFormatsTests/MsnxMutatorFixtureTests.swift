import CoreJS
import CoreModel
import CorePlanning
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// Held to the files the web writes when a person edits an imported mission (`.msnx` files in `contracts/fixtures/msnx/edits`, from
/// `mutateMsnx.js`), each made from `template.msnx`. The comparison is of the parsed documents (names, namespaces, attributes, text,
/// order), not of bytes: two serializers need not agree on how to write the same document. The web names the point and leg it makes with
/// a counter (`00000000-0000-4000-8000-000000000001`, then `…02`); the point's id arrives in the route state, and a counter that starts at
/// 2 gives the leg the same id.
@Suite struct MsnxMutatorFixtureTests {
    let fixture: JSONObject
    let tolerance: Double
    let cases: [JSONTree]
    let template: Data
    let json = ModelJSON(ignoreUnknownKeys: true)
    let today = LocalDate(year: 2026, month: 7, day: 15)
    let parts = ["mission.gpx", "mission/points.xml", "mission/legs.xml", "mission/segments.xml"]

    init() throws {
        fixture = try Fixtures.load("msnx/edits.json")
        tolerance = fixture["tolerance"]!.numberValue!.value
        cases = fixture["cases"]!.arrayValue!.elements
        template = try Fixtures.bytes("msnx/template.msnx")
    }

    func testCase(_ name: String) -> JSONTree { cases.first { $0["name"]?.stringValue == name }! }

    func routes(_ c: JSONTree) throws -> [MissionRoute] { try json.decodeList(MissionRoute.self, from: c["current"]!) }

    func assertSameParts(_ expected: Data, _ actual: Data, _ label: String) throws {
        let d = try MsnxTest.differingPart(expected, actual, parts, label)
        #expect(d == nil, "\(d ?? "")")
    }

    func written(_ c: JSONTree) throws -> Data {
        try MsnxMutator.rewrite(template, try routes(c), newId: MsnxTest.counter(from: 2), today: today)
    }

    @Test func everyEditTheWebMakesIsWrittenTheSameWay() throws {
        #expect(cases.count >= 5, "the fixture shrank to \(cases.count)")
        for c in cases {
            try assertSameParts(try Fixtures.bytes("msnx/\(c["file"]!.stringValue!)"), try written(c), c["name"]!.stringValue!)
        }
    }

    @Test func whatIsWrittenReadsBackAsTheRouteThePersonEdited() throws {
        for c in cases {
            let read = try MsnxReader.read(try written(c)).routes
            // The web's reader and ours agree on the file the web wrote; here ours reads the file ours wrote.
            let encoded = JSONTree.array(read.map { ModelJSON().encode($0) })
            let differences = JSONCompare.differences(c["afterParse"]!, encoded, tolerance: tolerance)
            #expect(differences.prefix(12).isEmpty, "\(c["name"]!.stringValue!): \(differences.prefix(12))")
        }
    }

    @Test func savingAMissionThatWasNotChangedWritesTheSameDocumentsHoweverManyTimes() throws {
        let routes = try MsnxReader.read(template).routes
        var bytes = template
        for save in 1...3 {
            bytes = try MsnxMutator.rewrite(bytes, try MsnxReader.read(bytes).routes, newId: MsnxTest.counter(from: 2), today: today)
            try assertSameParts(template, bytes, "unchanged save \(save)")
        }
        #expect(try MsnxReader.read(bytes).routes == routes)
    }

    @Test func anEditOnTopOfAnEditIsTheTwoEdits() throws {
        let all = testCase("edit-all")
        let move = testCase("edit-move")
        // The move first, saved; then the rest of "all" on top of what was saved.
        let afterMove = try MsnxMutator.rewrite(template, try routes(move), newId: MsnxTest.counter(from: 2), today: today)
        let saved = try MsnxReader.read(afterMove).routes
        let renamedAndMore = try routes(all).map { r in
            var r = r
            r.points = r.points.map { p in
                // The moves are already in the file, so they are no longer a difference; the rest still are.
                guard let s = saved[0].points.first(where: { $0.id == p.id }) else { return p }
                var p = p
                p.lat = s.lat
                p.lon = s.lon
                return p
            }
            return r
        }
        let twice = try MsnxMutator.rewrite(afterMove, renamedAndMore, newId: MsnxTest.counter(from: 2), today: today)
        try assertSameParts(try Fixtures.bytes("msnx/\(all["file"]!.stringValue!)"), twice, "move then the rest")
    }

    @Test func aPointIsMovedInTheLegThatMirrorsItAsWellAsInItsOwnPart() throws {
        let written = try MsnxTest.entries(try written(testCase("edit-move")))
        let before = MsnxTest.entry(try MsnxTest.entries(template), "mission/legs.xml")
        #expect(before != MsnxTest.entry(written, "mission/legs.xml"), "the serpentine point's trackpoint was not moved")
    }

    @Test func partsThatAreNotChangedAreCarriedThroughAsTheyWereByteForByte() throws {
        let original = try MsnxTest.entries(template)
        let written = try MsnxTest.entries(try written(testCase("edit-move")))
        #expect(original.map(\.name) == written.map(\.name), "the entries and their order")
        for (name, data) in original where !parts.contains(name) {
            #expect(MsnxTest.entry(written, name) == data, "\(name) changed")
        }
    }

    @Test func aFileWhoseRoutesAreNotTheOnesGivenIsRefusedRatherThanWrittenWrongly() throws {
        let routes = try MsnxReader.read(template).routes
        #expect(throws: FormatError.self) { try MsnxMutator.rewrite(template, []) }
        #expect(throws: FormatError.self) {
            try MsnxMutator.rewrite(
                template,
                routes.map { r in
                    var r = r
                    r.segmentId = "somebody-else's"
                    return r
                })
        }
    }

    @Test func aPointPutAfterOneThatHasNoIdInTheFileIsRefused() throws {
        var route = try #require(try MsnxReader.read(template).routes.first)
        let anonymous = RoutePoint(id: nil, uiId: "anon", lat: 34.6, lon: -84.1)
        let fresh = RoutePoint(id: "fresh", lat: 34.61, lon: -84.1, kind: "amps", ptType: "turn", name: ".X")
        route.points = Array(route.points.prefix(5)) + [anonymous, fresh] + Array(route.points.dropFirst(5))
        #expect(throws: FormatError.self) { try MsnxMutator.rewrite(template, [route]) }
    }

    @Test func aPointPutFirstIsRefusedSinceNoLegArrivesThere() throws {
        var route = try #require(try MsnxReader.read(template).routes.first)
        route.points = [RoutePoint(id: "new-first", lat: 34.6, lon: -84.1, kind: "amps", ptType: "turn", name: ".X")] + route.points
        #expect(throws: FormatError.self) { try MsnxMutator.rewrite(template, [route]) }
    }

    @Test func twoPointsInsertedOnTheSameLegBothLandEachSplittingTheLegTheOneBeforeMade() throws {
        var route = try #require(try MsnxReader.read(template).routes.first)
        // After the 11th point, then after that new point.
        let a = RoutePoint(
            id: "00000000-0000-4000-8000-0000000000a1", lat: 34.6779, lon: -84.1332, kind: "amps", ptType: "turn", name: ".NEWPT",
            ele: route.points[10].ele)
        var b = a
        b.id = "00000000-0000-4000-8000-0000000000b1"
        b.lat = 34.6785
        b.lon = -84.1333
        let points = Array(route.points.prefix(11)) + [a, b] + Array(route.points.dropFirst(11))
        route.points = points
        let written = try MsnxMutator.rewrite(template, [route], newId: MsnxTest.counter(from: 2), today: today)
        let back = try #require(try MsnxReader.read(written).routes.first)
        #expect(back.points.count == points.count)
        #expect(back.points.filter { $0.name == ".NEWPT" }.map(\.id) == [a.id, b.id])
        // Three legs now stand where one did: the segment lists them in order.
        let segments = try MsnxTest.parse(try #require(MsnxTest.entry(try MsnxTest.entries(written), "mission/segments.xml")), "segments")
        let legs = try #require(MsnxXml.elements(segments, "legs").first)
        let legIds = MsnxXml.children(legs).map(\.textContent)
        #expect(legIds.count == 3)
        #expect(Set(legIds).count == 3)
    }

    /// Tried against a real AMPS mission when one is to hand (not part of the repository: set EZPZ_REAL_MSNX to a file). Opening and saving
    /// it must not change a document; a move must come back.
    @Test(.enabled(if: Self.realMission != nil, "set EZPZ_REAL_MSNX to try a real mission"))
    func aRealMissionSurvivesBeingSaved() throws {
        let original = try #require(Self.realMission.flatMap { FileManager.default.contents(atPath: $0) })
        let routes = try MsnxReader.read(original).routes
        let untouched = try MsnxMutator.rewrite(original, routes)
        try assertSameParts(original, untouched, "real, unchanged")
        #expect(try MsnxReader.read(untouched).routes == routes)

        let index = try #require(routes.firstIndex { r in r.points.count > 4 && r.points.contains { $0.kind == RoutePoint.kindAmps } })
        var moved = routes
        moved[index].points[1].lat += 0.001
        let edited = try MsnxMutator.rewrite(original, moved)
        let back = try MsnxReader.read(edited).routes.first { $0.segmentId == routes[index].segmentId }
        #expect(abs((back?.points[1].lat ?? 0) - moved[index].points[1].lat) <= 1e-9)
    }

    static let realMission: String? = {
        guard let path = ProcessInfo.processInfo.environment["EZPZ_REAL_MSNX"], !path.isEmpty,
            FileManager.default.fileExists(atPath: path)
        else { return nil }
        return path
    }()
}
