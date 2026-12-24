import CoreJS
import CoreModel
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// Held to contracts/fixtures/routes/handoff.json and handoff-set.json: what the web's `foreflight.js` makes of each route and of
/// each set. A route is handed to other apps in the same words and the same digits however it was made.
struct RouteHandoffFixtureTests {
    let cases: [JSONTree]
    let setCases: [JSONTree]

    init() throws {
        cases = Array(try Fixtures.load("routes/handoff.json")["cases"]!.arrayValue!)
        setCases = Array(try Fixtures.load("routes/handoff-set.json")["cases"]!.arrayValue!)
    }

    static func route(_ r: JSONTree) -> SketchRoute {
        let points = r["points"]!.arrayValue!.map { p in
            RoutePoint(lat: p["lat"]!.numberValue!.value, lon: p["lon"]!.numberValue!.value, name: p["name"]?.stringValue)
        }
        return SketchRoute(id: "sketch-1", name: r["name"]!.stringValue!, color: "#FF453A", points: points)
    }

    func route(_ c: JSONTree) -> SketchRoute { Self.route(c["route"]!) }
    func expected(_ c: JSONTree, _ key: String) -> String { c["expected"]![key]!.stringValue! }
    func name(_ c: JSONTree) -> String { c["name"]!.stringValue! }

    static func date(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: iso)!
    }

    @Test func theFixtureIsNotAFewCases() {
        #expect(cases.count >= 10, "the fixture shrank to \(cases.count)")
        #expect(setCases.count >= 10, "the set fixture shrank to \(setCases.count)")
    }

    @Test func everyGarminFlightPlanIsTheWebsByteForByte() {
        for c in cases {
            #expect(RouteHandoff.fpl(route(c), now: Self.date(c["now"]!.stringValue!)) == expected(c, "fpl"), "\(name(c))")
        }
    }

    @Test func everyGpxRouteIsTheWebsByteForByte() {
        for c in cases { #expect(RouteHandoff.gpx(route(c)) == expected(c, "gpx"), "\(name(c))") }
    }

    @Test func everyForeFlightRouteStringAndAddressIsTheWebs() {
        for c in cases {
            #expect(RouteHandoff.routeString(route(c)) == expected(c, "routeString"), "\(name(c))")
            #expect(RouteHandoff.foreFlightUrl(route(c)) == expected(c, "url"), "\(name(c))")
        }
    }

    @Test func identifiersAreWhatTheFixturesOwnRoutesShow() throws {
        let c = try #require(cases.first { name($0).hasPrefix("duplicate identifiers") })
        #expect(
            RouteHandoff.identifiers(RouteHandoff.points(route(c)))
                == ["CP", "CP2", "CP3", "ABCDEFGHIJ"] + (2...9).map { "ABCDEFGHI\($0)" } + ["ABCDEFGH10", "ABCDEFGH11"])
    }

    @Test func aTimeWithNoMillisecondsIsStillWrittenWithThreeDigits() {
        let r = SketchRoute(id: "x", name: "N", color: "#FF453A", points: [RoutePoint(lat: 1, lon: 2, name: "A")])
        #expect(RouteHandoff.fpl(r, now: Self.date("2026-01-01T00:00:00.000Z")).contains("<created>2026-01-01T00:00:00.000Z</created>"))
        #expect(RouteHandoff.fpl(r, now: Self.date("2026-01-01T00:00:00.007Z")).contains("<created>2026-01-01T00:00:00.007Z</created>"))
        // Before 1970 the day is counted back, never forward.
        #expect(RouteHandoff.isoString(Date(timeIntervalSince1970: -0.001)) == "1969-12-31T23:59:59.999Z")
        #expect(RouteHandoff.isoString(Date(timeIntervalSince1970: 951_782_400)) == "2000-02-29T00:00:00.000Z")
    }

    @Test func aFileNameKeepsLettersDigitsUnderscoreAndHyphenAndFallsBackToRoute() {
        func file(_ name: String, _ ext: String = "gpx") -> String {
            RouteHandoff.fileName(SketchRoute(id: "x", name: name, color: "#FF453A", points: []), extension: ext)
        }
        #expect(file("NEPTUNE RUN") == "NEPTUNE_RUN.gpx")
        #expect(file("A/B\\C-D", "fpl") == "A_B_C-D.fpl")
        // The web: "***".replace(/[^\w-]+/g, "_") is "_", which is not empty.
        #expect(file("***") == "_.gpx")
        #expect(file("") == "route.gpx")
        // An emoji and the space beside it are one run, as JavaScript's two units of it are.
        #expect(file("A 🚁 B") == "A_B.gpx")
        #expect(RouteHandoff.setFileName("") == "routes.gpx")
        #expect(RouteHandoff.setFileName("OP DK") == "OP_DK.gpx")
    }

    @Test func aRouteNameCutThroughAnEmojiIsWrittenAsTheBrowserWritesIt() {
        // 24 letters and an emoji: JavaScript's slice(0, 25) keeps the emoji's first half, which a saved file holds as U+FFFD.
        let r = SketchRoute(
            id: "x", name: String(repeating: "A", count: 24) + "🚁", color: "#FF453A",
            points: [RoutePoint(lat: 1, lon: 2, name: "A"), RoutePoint(lat: 3, lon: 4, name: "B")])
        #expect(RouteHandoff.gpx(r).contains("<name>\(String(repeating: "A", count: 24))\u{FFFD}</name>"))
    }

    @Test func anAmpersandWithACombiningMarkIsStillEscaped() {
        #expect(RouteHandoff.escape("R&\u{301}D <x>") == "R&amp;\u{301}D &lt;x&gt;")
    }

    // MARK: A set

    func routes(_ c: JSONTree) -> [SketchRoute] { c["routes"]!.arrayValue!.map(Self.route) }

    @Test func everySetsGpxIsTheWebsByteForByte() {
        for c in setCases { #expect(RouteHandoff.setGpx(routes(c)) == expected(c, "gpx"), "\(name(c))") }
    }

    @Test func theRoutesASetsFileHoldsAreTheWebs() {
        for c in setCases {
            let all = routes(c)
            let written = c["expected"]!["written"]!.arrayValue!.map { all[Int($0.numberValue!.value)].name }
            #expect(RouteHandoff.exportableRoutes(all).map(\.name) == written, "\(name(c))")
        }
    }

    @Test func aSetOfOneRouteIsThatRoutesOwnFile() {
        for c in cases where route(c).points.count >= 2 {
            #expect(RouteHandoff.setGpx([route(c)]) == RouteHandoff.gpx(route(c)), "\(name(c))")
        }
    }

    @Test func aRouteHiddenOnTheMapIsWrittenLikeAnyOther() throws {
        let c = try #require(setCases.first { name($0).contains("hidden") })
        var hidden = routes(c)
        hidden[0].visible = false
        #expect(RouteHandoff.setGpx(hidden) == expected(c, "gpx"))
    }
}
