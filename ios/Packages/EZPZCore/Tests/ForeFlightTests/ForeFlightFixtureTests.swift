import CoreJS
import CoreModel
import CoreTesting
import Foundation
import Testing
import ZIPFoundation

@testable import ForeFlight

/// Held to contracts/fixtures/foreflight/, which the web's feature/foreflight/ writes (frontend/src/contracts/foreflightFixtures.test.js):
/// the same rings judged alike, the same names, and every layer and file of the content pack byte for byte.
@Suite struct ForeFlightFixtureTests {
    private func place(_ v: JSONTree?) -> LatLon { LatLon(lat: v!["lat"]!.numberValue!.value, lon: v!["lon"]!.numberValue!.value) }
    private func places(_ v: JSONTree?) -> [LatLon] { (v?.arrayValue?.elements ?? []).map(place) }
    private func lines(_ v: JSONTree?) -> [[LatLon]] { (v?.arrayValue?.elements ?? []).map(places) }

    private func close(_ a: [[LatLon]], _ b: [[LatLon]], _ what: String) {
        #expect(a.count == b.count, "\(what): \(a.count) lines, \(b.count) in the fixture")
        for (x, y) in zip(a, b) {
            #expect(x.count == y.count, "\(what)")
            for (p, q) in zip(x, y) {
                #expect(abs(p.lat - q.lat) < 1e-12 && abs(p.lon - q.lon) < 1e-12, "\(what): \(p) against \(q)")
            }
        }
    }

    @Test func ringsAreJudgedAsTheServerJudgesThem() throws {
        let cases = try Fixtures.load("foreflight/rings.json")["cases"]!.arrayValue!
        #expect(!cases.isEmpty)
        for c in cases {
            let ring = c["ring"]!.arrayValue!.map { (x: $0[0]!.numberValue!.value, y: $0[1]!.numberValue!.value) }
            #expect(SimpleRing.isSimple(ring) == c["simple"]!.boolValue!, "\(c["name"]!.stringValue!)")
        }
    }

    @Test func namesColoursEscapesAndFileNames() throws {
        let f = try Fixtures.load("foreflight/names.json")
        for c in f["names"]!.arrayValue! {
            let names = c["names"]!.arrayValue!.map { $0.stringValue! }
            let expected = c["expected"]!.arrayValue!.map { $0.stringValue! }
            #expect(ContentPack.waypointNames(names, prefix: c["prefix"]!.stringValue!) == expected, "\(c["name"]!.stringValue!)")
        }
        for c in f["colors"]!.arrayValue! {
            // The web reads a colour as `String(hex ?? "")`: anything but text is no colour it can read.
            #expect(Kml.color(c["hex"]?.stringValue, c["alpha"]!.numberValue!.value) == c["expected"]!.stringValue!, "\(c)")
        }
        for c in f["escapes"]!.arrayValue! {
            #expect(Kml.escape(c["text"]!.stringValue!) == c["expected"]!.stringValue!)
        }
        for c in f["fileNames"]!.arrayValue! {
            #expect(ContentPack.safeFileName(c["name"]!.stringValue!) == c["expected"]!.stringValue!, "\(c["name"]!.stringValue!)")
        }
    }

    @Test func theShapes() throws {
        let f = try Fixtures.load("foreflight/shapes.json")
        for c in f["circles"]!.arrayValue! {
            let made = Kml.circle(place(c["at"]), radius: c["radiusM"]!.numberValue!.value, n: Int(c["n"]!.numberValue!.value))
            close([made], [places(c["points"])], "circle")
        }
        for c in f["arrows"]!.arrayValue! {
            let made = Kml.arrow(place(c["tail"]), place(c["tip"]))
            if c["lines"]!.isNull { #expect(made == nil) } else { close(made ?? [], lines(c["lines"]), "arrow") }
        }
        for c in f["dashes"]!.arrayValue! { close(Kml.dashes(places(c["points"])), lines(c["lines"]), "dashes") }
        for c in f["scallops"]!.arrayValue! {
            close(MissionKml.scallops(places(c["points"]), flipped: c["flipped"]!.boolValue!), lines(c["lines"]), "scallops")
        }
    }

    private func now(_ f: JSONObject) -> Date {
        {
            let d = ISO8601DateFormatter(); d.formatOptions = [.withInternetDateTime, .withFractionalSeconds];
            return d.date(from: f["now"]!.stringValue!)!
        }()
    }

    @Test func eachLayerByteForByte() throws {
        let f = try Fixtures.load("foreflight/pack.json")
        let mission = f["mission"]!
        let layers = f["layers"]!
        #expect(MissionKml.routes("OP DK Routes", mission["routeSets"]).text == layers["routes"]!["text"]!.stringValue!)
        let lzs = MissionKml.lzs("OP DK LZs", mission["lzs"], rotors: mission["rotors"])
        #expect(lzs.text == layers["lzs"]!["text"]!.stringValue!)
        #expect(lzs.skipped == layers["lzs"]!["skipped"]!.arrayValue!.map { $0.stringValue! })
        #expect(MissionKml.measures("OP DK Control measures", mission["routeSets"]).text == layers["measures"]!["text"]!.stringValue!)
        for g in f["grids"]!.arrayValue! {
            let b = g["box"]!
            let box = MissionKml.Box(
                south: b["south"]!.numberValue!.value, west: b["west"]!.numberValue!.value, north: b["north"]!.numberValue!.value,
                east: b["east"]!.numberValue!.value)
            let made = MissionKml.grid(nil, box)
            if g["kml"]!.isNull {
                #expect(made == nil, "\(g["name"]!.stringValue!)")
            } else {
                #expect(made?.name == g["kml"]!["name"]!.stringValue!, "\(g["name"]!.stringValue!)")
                #expect(made?.text == g["kml"]!["text"]!.stringValue!, "\(g["name"]!.stringValue!)")
            }
        }
        let csv = ContentPack.waypointsCsv([ContentPack.Waypoint(name: "EZA", description: "a, \"b\"\nc", lat: 1.5, lon: -2.25, lz: nil)])
        #expect(csv == f["csv"]!.stringValue!)
        let contents = ContentPack.contents(mission)
        let want = f["contents"]!
        #expect(
            [contents.routes, contents.routePoints, contents.lzs, contents.lines, contents.points]
                == ["routes", "routePoints", "lzs", "lines", "points"].map { Int(want[$0]!.numberValue!.value) })
        let extent = try #require(ContentPack.extent(mission))
        let e = f["extent"]!
        #expect(abs(extent.south - e["south"]!.numberValue!.value) < 1e-12 && abs(extent.east - e["east"]!.numberValue!.value) < 1e-12)
    }

    @Test func eachPackFileByteForByte() throws {
        let f = try Fixtures.load("foreflight/pack.json")
        let mission = f["mission"]!
        let version = Int(f["version"]!.numberValue!.value)
        for p in f["packs"]!.arrayValue! {
            let c = p["choices"]!
            let choices = ContentPack.Choices(
                routes: c["routes"]?.boolValue == true, lzs: c["lzs"]?.boolValue == true, measures: c["measures"]?.boolValue == true,
                grid: c["grid"]?.boolValue == true, points: c["points"]?.boolValue == true)
            let attachments = (p["attachments"]?.arrayValue?.elements ?? []).map {
                ContentPack.Attachment(
                    lz: Int($0["lz"]!.numberValue!.value), title: $0["title"]!.stringValue!,
                    bytes: Data(count: Int($0["size"]!.numberValue!.value)))
            }
            let pack = ContentPack.files(
                mission, choices: choices, threatsKml: p["threatsKml"]?.stringValue, attachments: attachments, version: version, now: now(f)
            )
            let name = p["name"]!.stringValue!
            #expect(pack.root == p["root"]!.stringValue!, "\(name)")
            let files = p["files"]!.arrayValue!
            #expect(pack.files.map(\.path) == files.map { $0["path"]!.stringValue! }, "\(name)")
            for (made, want) in zip(pack.files, files) {
                if let text = want["text"]?.stringValue {
                    #expect(made.text == text, "\(name): \(made.path)")
                } else {
                    #expect(made.bytes?.count == Int(want["size"]!.numberValue!.value), "\(name): \(made.path)")
                }
            }
            #expect(pack.skipped == p["skipped"]!.arrayValue!.map { $0.stringValue! }, "\(name)")
            #expect(pack.waypoints.map(\.name) == p["waypoints"]!.arrayValue!.map { $0["name"]!.stringValue! }, "\(name)")
        }
    }

    @Test func aPackZipsToItsFiles() throws {
        let f = try Fixtures.load("foreflight/pack.json")
        let pack = ContentPack.files(f["mission"]!, choices: ContentPack.Choices(routes: true, lzs: true), version: 1, now: now(f))
        let data = try #require(ContentPack.zip(pack, now: now(f)))
        let archive = try Archive(data: data, accessMode: .read)
        #expect(archive.map(\.path).sorted() == pack.files.map(\.path).sorted())
        var manifest = Data()
        _ = try archive.extract(archive["OP DK_2/manifest.json"]!) { manifest.append($0) }
        #expect(String(decoding: manifest, as: UTF8.self) == pack.files[0].text)
    }
}

@Suite struct ForeFlightLinkTests {
    @Test func aPlaceIsItsLatLongInForeFlightsSearch() {
        #expect(
            ForeFlightLinks.place(LatLon(lat: 34.783817, lon: -84.08219))?.absoluteString
                == "foreflightmobile://maps/search?q=34.783817%2F-84.082190")
    }
}
