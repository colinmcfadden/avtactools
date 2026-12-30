import CoreJS
import CoreModel
import CorePlanning
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// The web's parseRouteFile.test.js, case for case: a Garmin flight plan or a GPX read as a sketched route set, the files this app
/// writes read back as what they were, and the hostile and damaged ones refused in words.
struct RouteFilesTests {
    let fixture: [JSONTree]
    let setFixture: [JSONTree]

    init() throws {
        fixture = Array(try Fixtures.load("routes/handoff.json")["cases"]!.arrayValue!)
        setFixture = Array(try Fixtures.load("routes/handoff-set.json")["cases"]!.arrayValue!)
    }

    final class Counter: @unchecked Sendable {
        var n = 0
        func next() -> String {
            defer { n += 1 }
            return "p\(n)"
        }
    }

    func read(_ text: String, _ fileName: String = "plan.fpl") throws(FormatError) -> RouteFiles.RouteFile {
        let counter = Counter()
        return try RouteFiles.read(text: text, fileName: fileName, newPointId: counter.next)
    }

    func refusal(_ text: String, _ fileName: String = "x.gpx") -> String? {
        do {
            _ = try read(text, fileName)
            return nil
        } catch {
            return error.message
        }
    }

    func gpx(_ body: String) -> String {
        "<?xml version=\"1.0\"?><gpx version=\"1.1\" xmlns=\"http://www.topografix.com/GPX/1/1\">\(body)</gpx>"
    }

    func pt(_ lat: Double, _ lon: Double, _ name: String? = nil) -> String {
        "<rtept lat=\"\(JsNumber.toText(lat))\" lon=\"\(JsNumber.toText(lon))\">\(name.map { "<name>\($0)</name>" } ?? "")</rtept>"
    }

    /// What the file can say of a point once written: the place to six decimals, in order. (+ 0: toFixed writes a tiny negative as
    /// "-0.000000", which is the same place as 0.)
    func places(_ points: [RoutePoint]) -> [[Double]] {
        points.map { [Double(JsNumber.toFixed($0.lat, 6))! + 0, Double(JsNumber.toFixed($0.lon, 6))! + 0] }
    }

    func route(_ c: JSONTree) -> SketchRoute { RouteHandoffFixtureTests.route(c["route"]!) }

    // MARK: Files this app exported come back as what they were

    var routable: [JSONTree] { fixture.filter { route($0).points.count >= 2 } }

    @Test func aFlightPlanComesBackAsWhatItWas() throws {
        for c in routable {
            let routes = try read(c["expected"]!["fpl"]!.stringValue!).routes
            try #require(routes.count == 1)
            let read = routes[0]
            let given = route(c)
            #expect(places(read.points) == places(given.points), "\(c["name"]!)")
            // The flight plan keeps a point's own name in its comment. One with none (or only blanks) has none, bar the two ends.
            for (index, point) in read.points.enumerated().dropFirst().dropLast() {
                let name = Js.trim(given.points[index].name ?? "")
                #expect(point.name == Js.cut(name, 100), "\(c["name"]!) point \(index)")
                #expect(point.kind == (name.isEmpty ? "shaping" : "amps"))
            }
            #expect(read.points.first?.kind == "amps")
            #expect(read.points.last?.kind == "amps")
        }
    }

    @Test func aGpxComesBackAsWhatItWas() throws {
        for c in routable {
            let routes = try read(c["expected"]!["gpx"]!.stringValue!, "plan.gpx").routes
            try #require(routes.count == 1)
            #expect(places(routes[0].points) == places(route(c).points), "\(c["name"]!)")
            #expect(routes[0].points.count == route(c).points.count)
        }
    }

    @Test func theSameRouteWrittenAgainSaysTheSameThing() throws {
        for c in routable {
            let first = try read(c["expected"]!["fpl"]!.stringValue!).routes[0]
            let again = try read(RouteHandoff.fpl(first, now: Date())).routes[0]
            #expect(again.points.map(\.name) == first.points.map(\.name))
            #expect(again.points.map(\.kind) == first.points.map(\.kind))
            #expect(places(again.points) == places(first.points))
            #expect(again.name == first.name)

            let gpxFirst = try read(c["expected"]!["gpx"]!.stringValue!, "x.gpx").routes[0]
            let gpxAgain = try read(RouteHandoff.gpx(gpxFirst), "x.gpx").routes[0]
            #expect(gpxAgain.points.map(\.name) == gpxFirst.points.map(\.name))
            #expect(places(gpxAgain.points) == places(gpxFirst.points))
        }
    }

    @Test func aRoutesFirstCaseReadsWithTheKindsTheRuleGives() throws {
        let route = try read(fixture[0]["expected"]!["fpl"]!.stringValue!).routes[0]
        #expect(route.name == fixture[0]["route"]!["name"]!.stringValue!.uppercased())
        #expect(route.points.map(\.name) == [".LZ HAWK", "", "IP 1", ".TGT"])
        #expect(route.points.map(\.kind) == ["amps", "shaping", "amps", "amps"])
        #expect(route.points.map(\.ptType) == ["target", nil, "ip", "target"])
        #expect(route.points.map(\.role) == ["start", "waypoint", "waypoint", "waypoint"])
        #expect(route.id.hasPrefix("sketch-"))
        #expect(route.elevations.isEmpty)
        #expect(route.points.allSatisfy { $0.ele == nil })
    }

    // MARK: A whole set comes back as what it was

    @Test func aSetsGpxReadsBackAsTheSameRoutesNamesPointsAndOrder() throws {
        var tried = 0
        for c in setFixture {
            let all = c["routes"]!.arrayValue!.map(RouteHandoffFixtureTests.route)
            let written = RouteHandoff.exportableRoutes(all)
            guard !written.isEmpty else { continue }
            tried += 1
            let text = RouteHandoff.setGpx(all)
            let file = try read(text, "set.gpx")
            let label = c["name"]!.stringValue!
            #expect(file.routes.map(\.name) == written.map(RouteHandoff.routeName), "\(label)")
            #expect(file.routes.map { places($0.points) } == written.map { places($0.points) }, "\(label)")
            #expect(
                file.routes.map { $0.points.map(\.name) }
                    == written.map { w in
                        // What is written is each point's identifier; the export's own WP<n> on a shaping point reads as none.
                        let ids = RouteHandoff.identifiers(w.points)
                        return ids.enumerated().map { i, id in
                            i > 0 && i < ids.count - 1 && (w.points[i].name ?? "").isEmpty ? "" : id
                        }
                    }, "\(label)")
            // And written again it is the same file, byte for byte.
            #expect(RouteHandoff.setGpx(file.routes) == text, "\(label)")
            #expect(file.name == (written.count == 1 ? RouteHandoff.routeName(written[0]) : "SET"))
        }
        #expect(tried >= 8)
    }

    @Test func routesReadTakeColoursNotAlreadyTaken() throws {
        let body = "<rte>\(pt(34, -84, "A"))\(pt(34.1, -84.1, "B"))</rte><rte>\(pt(35, -85, "C"))\(pt(35.1, -85.1, "D"))</rte>"
        let file = try RouteFiles.read(text: gpx(body), fileName: "x.gpx", takenColors: [RouteColors.palette[0]])
        #expect(file.routes.map(\.color) == Array(RouteColors.palette[1...2]))
        #expect(Set(file.routes.map(\.id)).count == 2)
    }

    // MARK: A point's type comes from its name

    @Test(arguments: [
        (".TGT", "target"), ("TGT", "target"), ("tgt 2", "target"), (".LZ HAWK", "target"), ("PZ3", "target"),
        (".SP", "ip"), ("RP", "ip"), ("IP 1", "ip"), ("IP1", "ip"),
        (".CP", "turn"), ("SPRINGER", "turn"), ("LZHAWK", "turn"), ("RPM", "turn"), ("", "turn"),
    ])
    func aPointsTypeComesFromItsName(_ name: String, _ type: String) {
        #expect(RouteFiles.pointType(fromName: name) == type)
    }

    @Test func everyRouteHasTwoNamedPointsSoItCanBePlannedAndDesignated() throws {
        let routes = try read(gpx("<rte>\(pt(34, -84))\(pt(34.1, -84.1))\(pt(34.2, -84.2))</rte>"), "x.gpx").routes
        #expect(routes[0].points.map(\.kind) == ["amps", "shaping", "amps"])
        #expect(routes[0].points.map(\.name) == ["WP1", "", "WP3"])
        #expect(RouteCalc.planPoints(routes[0].points).count == 2)
        // Demoting one of the last two is refused as for any route.
        let designated = SketchOps.designate(routes[0], routes[0].points[0].id!, PointSpec(RoutePoint.kindShaping))
        #expect(designated.points[0].kind == "amps")
    }

    // MARK: Files from other apps

    @Test func readsAFlightPlanByItsIdentifiersNotTheDescriptionInItsComments() throws {
        let fpl = """
            <flight-plan xmlns="http://www8.garmin.com/xmlschemas/FlightPlan/v1"><waypoint-table>
              <waypoint><identifier>KATL</identifier><type>AIRPORT</type><country-code>K7</country-code><lat>33.6367</lat><lon>-84.4281</lon><comment>ATLANTA HARTSFIELD</comment></waypoint>
              <waypoint><identifier>ATL</identifier><type>VOR</type><country-code>K7</country-code><lat>33.6291</lat><lon>-84.4350</lon><comment>ATLANTA</comment></waypoint>
              <waypoint><identifier>ATL</identifier><type>NDB</type><country-code>K7</country-code><lat>1</lat><lon>2</lon></waypoint>
            </waypoint-table><route><route-name>home</route-name><flight-plan-index>1</flight-plan-index>
              <route-point><waypoint-identifier>KATL</waypoint-identifier><waypoint-type>AIRPORT</waypoint-type><waypoint-country-code>K7</waypoint-country-code></route-point>
              <route-point><waypoint-identifier>ATL</waypoint-identifier><waypoint-type>VOR</waypoint-type><waypoint-country-code>K7</waypoint-country-code></route-point>
            </route></flight-plan>
            """
        let file = try read(fpl)
        #expect(file.name == "HOME")
        #expect(file.routes[0].points.map(\.name) == ["KATL", "ATL"])
        #expect(file.routes[0].points[1].lat == 33.6291)
    }

    @Test func takesAFlightPlanThatIsOnlyItsTableInTheTablesOrder() throws {
        let fpl = """
            <flight-plan><waypoint-table>
              <waypoint><identifier>B</identifier><lat>34</lat><lon>-84</lon></waypoint>
              <waypoint><identifier>A</identifier><lat>35</lat><lon>-85</lon></waypoint>
            </waypoint-table></flight-plan>
            """
        #expect(try read(fpl, "my plan.fpl").routes[0].points.map(\.name) == ["B", "A"])
        #expect(try read(fpl, "my plan.fpl").name == "MY PLAN")
    }

    @Test func countsWhatItLeavesOutOfAFlightPlanAndNeverMakesAPlaceUp() throws {
        let fpl = """
            <flight-plan><waypoint-table>
              <waypoint><identifier>A</identifier><lat>34</lat><lon>-84</lon></waypoint>
              <waypoint><identifier>B</identifier><lat></lat><lon>-84</lon></waypoint>
              <waypoint><identifier>C</identifier><lat>95</lat><lon>-84</lon></waypoint>
              <waypoint><identifier>D</identifier><lat>0x10</lat><lon>-84</lon></waypoint>
              <waypoint><identifier>E</identifier><lat>35</lat><lon>-85</lon></waypoint>
            </waypoint-table><route>
              <route-point><waypoint-identifier>A</waypoint-identifier></route-point>
              <route-point><waypoint-identifier>GHOST</waypoint-identifier></route-point>
              <route-point><waypoint-identifier>E</waypoint-identifier></route-point>
            </route></flight-plan>
            """
        let file = try read(fpl)
        #expect(file.routes[0].points.map(\.name) == ["A", "E"])
        #expect(file.skipped == 4)
        #expect(file.summary == "1 route · 2 points · 4 unreadable left out")
    }

    @Test func aCommentIsTheNameWhenTheIdentifierWasMadeFromItEvenPastTenDigits() throws {
        func plan(_ identifier: String, _ comment: String) -> String {
            "<flight-plan><waypoint-table><waypoint><identifier>\(identifier)</identifier><lat>1</lat><lon>1</lon><comment>\(comment)</comment></waypoint>"
                + "<waypoint><identifier>Z</identifier><lat>2</lat><lon>2</lon></waypoint></waypoint-table></flight-plan>"
        }
        #expect(try read(plan("CP2", "cp")).routes[0].points[0].name == "cp")
        #expect(try read(plan("RIDGELINE2", "Ridgeline North")).routes[0].points[0].name == "Ridgeline North")
        #expect(try read(plan("KATL", "ATLANTA")).routes[0].points[0].name == "KATL")
        // JavaScript's `base.slice(0, 10 - 11)` counts back from the end: "AB" + eleven digits is what "ABC" would be numbered.
        #expect(try read(plan("AB12345678901", "ABC")).routes[0].points[0].name == "ABC")
        #expect(try read(plan("WP7", "---")).routes[0].points[0].name == "---")
    }

    @Test func readsEveryRouteOfAGpxUnnamespacedOrNot() throws {
        let body =
            "<rte><name>one</name>\(pt(34, -84, "A"))\(pt(34.1, -84.1, "B"))</rte><rte>\(pt(35, -85, "C"))\(pt(35.1, -85.1, "D"))</rte>"
        let namespaced = try read(gpx(body), "two.gpx")
        #expect(namespaced.routes.map(\.name) == ["ONE", "TWO 2"])
        #expect(namespaced.name == "TWO")
        #expect(try read("<gpx>\(body)</gpx>", "two.gpx").routes.count == 2)
        let prefixed = try read(
            "<g:gpx xmlns:g=\"urn:x\"><g:rte><g:rtept lat=\"1\" lon=\"2\"/><g:rtept lat=\"3\" lon=\"4\"/></g:rte></g:gpx>", "p.gpx")
        #expect(prefixed.routes[0].points.count == 2)
    }

    @Test func makesARouteOfEachTrackSegmentWithOnlyItsEndsNamed() throws {
        func seg(_ n: Int, _ lat: Double) -> String {
            "<trkseg>"
                + (0..<n).map {
                    "<trkpt lat=\"\(JsNumber.toText(lat + Double($0) / 1000))\" lon=\"-84\"><name>fix</name><ele>900</ele></trkpt>"
                }
                .joined() + "</trkseg>"
        }
        let routes = try read(gpx("<trk><name>flown</name>\(seg(3, 34))\(seg(1, 35))\(seg(2, 36))</trk>"), "t.gpx").routes
        #expect(routes.map(\.name) == ["FLOWN 1", "FLOWN 3"])
        #expect(routes[0].points.map(\.kind) == ["amps", "shaping", "amps"])
        #expect(routes[0].points.allSatisfy { $0.ele == nil })
    }

    struct Fix: Equatable {
        var lat: Double
        var lon: Double
    }

    func thin(_ points: [Fix], _ limit: Int) -> [Fix] { RouteFiles.thinTrack(points, limit: limit) { ($0.lat, $0.lon) } }

    @Test func thinsALongTrackToWhatARouteCanHoldKeepingItsEndsAndItsShape() {
        let zig = (0..<20000).map { i in Fix(lat: 34 + Double(i) / 10000, lon: -84 + sin(Double(i) / 300) / 50) }
        let thinned = thin(zig, 500)
        #expect(thinned.count <= 500)
        #expect(thinned.count > 20)
        #expect(thinned.first == zig.first)
        #expect(thinned.last == zig.last)
        #expect(thin(Array(zig.prefix(100)), 500).count == 100)
    }

    @Test func thinsAStraightTrackToItsTwoEnds() {
        let line = (0..<1000).map { i in Fix(lat: 34 + Double(i) / 10000, lon: -84) }
        #expect(thin(line, 500).count == 2)
    }

    @Test func saysSoWhenATrackWasSimplified() throws {
        let trkpts = (0..<600).map { i in
            "<trkpt lat=\"\(JsNumber.toText(34 + Double(i) / 1000))\" lon=\"\(JsNumber.toText(-84 + sin(Double(i) / 20) / 50))\"/>"
        }.joined()
        let file = try read(gpx("<trk><trkseg>\(trkpts)</trkseg></trk>"), "t.gpx")
        #expect(file.routes[0].points.count <= RouteFiles.Limits.trackPoints)
        #expect(file.thinned == 1)
        #expect(file.summary.contains("1 track simplified"))
    }

    @Test func saysWhenWaypointsBesideRoutesWereLeftOut() throws {
        let file = try read(gpx("<wpt lat=\"1\" lon=\"2\"><name>X</name></wpt><rte>\(pt(34, -84, "A"))\(pt(35, -85, "B"))</rte>"), "x.gpx")
        #expect(file.points.isEmpty)
        #expect(file.waypointsLeftOut == 1)
        #expect(file.summary.contains("1 loose waypoint left out"))
    }

    @Test func readsAGpxOfOnlyWaypointsAsLocalPointsItsElevationsFromMetresToFeet() throws {
        let file = try read(
            gpx(
                "<wpt lat=\"34.5\" lon=\"-84.1\"><ele>300</ele><name>PAD</name><desc>north pad</desc><type>LZS</type></wpt>"
                    + "<wpt lat=\"35\" lon=\"-85\"/><wpt lat=\"99\" lon=\"0\"/>"), "pts.gpx")
        #expect(file.routes.isEmpty)
        #expect(
            file.points == [
                SetPoint(id: "p0", name: "PAD", description: "north pad", group: "LZS", icon: "", elevationFt: 984, lat: 34.5, lon: -84.1),
                SetPoint(id: "p1", name: "", description: "", group: "Default", icon: "", elevationFt: nil, lat: 35, lon: -85),
            ])
        #expect(file.skipped == 1)
        #expect(file.summary == "2 points · 1 unreadable left out")
    }

    // MARK: Hostile and damaged files

    @Test func refusesADocumentTypeOrAnEntityByItsTextBeforeParsing() {
        let bomb =
            "<?xml version=\"1.0\"?><!DOCTYPE gpx [<!ENTITY a \"aaaa\"><!ENTITY b \"&a;&a;&a;\">]><gpx><rte><name>&b;</name>"
            + "\(pt(34, -84, "A"))\(pt(35, -85, "B"))</rte></gpx>"
        #expect(refusal(bomb) == RouteFiles.declaresDtd)
        #expect(refusal("<!doctype gpx SYSTEM \"file:///etc/passwd\"><gpx/>") == RouteFiles.declaresDtd)
    }

    @Test func isNotFooledByADeclarationHiddenBetweenACommentAndACdataSection() {
        #expect(HostileXml.declaresDtd("<!-- <![CDATA[ --><!DOCTYPE x [<!ENTITY a \"b\">]><!-- ]]> --><x/>"))
        #expect(HostileXml.declaresDtd("<?pi <!-- ?><!DOCTYPE x><!-- --><x/>"))
        #expect(!HostileXml.declaresDtd("<x><![CDATA[<!DOCTYPE html><p>a page</p>]]></x>"))
        #expect(!HostileXml.declaresDtd("<!-- <!DOCTYPE x> --><x/>"))
        // An opener with no closer hides nothing, and JavaScript's white space may stand between `<!` and the word.
        #expect(HostileXml.declaresDtd("<!-- unclosed <!DOCTYPE x><x/>"))
        #expect(HostileXml.declaresDtd("<!\u{FEFF}\u{3000}EnTiTy a \"b\"><x/>"))
        // `/i` folds only ASCII onto these letters: the long s and the Kelvin sign are not S and K.
        #expect(!HostileXml.declaresDtd("<!DOCTYPE".replacingOccurrences(of: "T", with: "\u{212A}") + " x><x/>"))
    }

    @Test(arguments: [
        ("not XML", "hello, this is a memo", RouteFiles.notXml),
        ("cut off", "<gpx><rte><rtept lat=\"1\"", RouteFiles.notXml),
        ("another document", "<html><body/></html>", RouteFiles.notARouteFile),
        ("empty gpx", "<gpx/>", RouteFiles.noRoute),
        ("a route of one point", "<gpx><rte><rtept lat=\"1\" lon=\"2\"><name>A</name></rtept></rte></gpx>", RouteFiles.noRoute),
        ("an empty flight plan", "<flight-plan/>", RouteFiles.noRoute),
    ])
    func damaged(_ label: String, _ text: String, _ message: String) {
        #expect(refusal(text) == message, "\(label)")
    }

    @Test func refusesAFilePastItsSizeBeforeReadingIt() {
        var asked = false
        #expect(throws: FormatError(RouteFiles.tooLarge)) {
            try RouteFiles.read(fileName: "big.gpx", claimedSize: RouteFiles.Limits.fileBytes + 1) {
                asked = true
                return Data()
            }
        }
        #expect(!asked)
    }

    @Test func doesNotTrustTheSizeAFileClaims() {
        #expect(throws: FormatError(RouteFiles.tooLarge)) {
            try RouteFiles.read(fileName: "big.gpx", claimedSize: 10) { Data(count: RouteFiles.Limits.fileBytes + 1) }
        }
    }

    @Test func refusesARoutePastTheLimitInWordsAndTooManyRoutes() {
        let many = (0...RouteFiles.Limits.routePoints).map { pt(34, -84 + Double($0) / 1e4, "P\($0)") }.joined()
        #expect(refusal("<gpx><rte>\(many)</rte></gpx>")?.contains("more than 2,000 points") == true)
        let routes = String(repeating: "<rte>\(pt(1, 2, "A"))\(pt(3, 4, "B"))</rte>", count: RouteFiles.Limits.routes + 1)
        #expect(refusal("<gpx>\(routes)</gpx>")?.contains("more than 100 routes") == true)
    }

    @Test func readsUtf16ByItsByteOrderMark() throws {
        let text = "\u{FEFF}<gpx><rte>\(pt(34, -84, "Ä"))\(pt(35, -85, "B"))</rte></gpx>"
        var bytes = Data()
        for unit in text.utf16 { bytes.append(contentsOf: [UInt8(unit & 0xFF), UInt8(unit >> 8)]) }
        let file = try RouteFiles.read(bytes, fileName: "x.gpx", newPointId: { "p" })
        #expect(file.routes[0].points[0].name == "Ä")
        // And big-endian, and UTF-8 with its mark.
        var big = Data()
        for unit in text.utf16 { big.append(contentsOf: [UInt8(unit >> 8), UInt8(unit & 0xFF)]) }
        #expect(try RouteFiles.read(big, fileName: "x.gpx").routes[0].points[0].name == "Ä")
        #expect(try RouteFiles.read(Data([0xEF, 0xBB, 0xBF]) + Data(text.dropFirst().utf8), fileName: "x.gpx").routes.count == 1)
    }

    @Test func anXmlDeclarationNamingAnotherEncodingDoesNotChangeTheTextRead() throws {
        // The text was decoded from the file's bytes already; the declaration names those bytes, not the text handed on.
        let text = "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><gpx><rte>\(pt(34, -84, "Ä"))\(pt(35, -85, "B"))</rte></gpx>"
        #expect(try read(text, "x.gpx").routes[0].points[0].name == "Ä")
    }

    @Test func nestingPastWhatAnyFileNeedsIsRefusedNotFollowed() {
        let deep = String(repeating: "<a>", count: 300) + String(repeating: "</a>", count: 300)
        #expect(refusal("<gpx>\(deep)</gpx>") == RouteFiles.notXml)
    }
}
