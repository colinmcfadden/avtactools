import CoreModel
import Foundation
import Testing
import ZIPFoundation

@testable import CoreFormats

/// The web's parseKmz.test.js, case for case (but for the two that are its map's: how Leaflet is handed a name, and what a click is
/// on): what a KMZ or a KML draws, its styles and images, what it leaves out and says so, and the hostile files it refuses.
struct KmzTests {
    func kml(_ body: String, head: String = "") -> String {
        "<?xml version=\"1.0\"?>\(head)<kml xmlns=\"http://www.opengis.net/kml/2.2\" xmlns:gx=\"http://www.google.com/kml/ext/2.2\">"
            + "<Document><name>OBJ PEACH</name>\(body)</Document></kml>"
    }

    func kmlFile(_ text: String, _ name: String = "peach.kml", limits: Kmz.Limits = .standard) throws(FormatError) -> Overlay {
        try Kmz.read(Data(text.utf8), fileName: name, limits: limits)
    }

    func zipped(_ entries: KeyValuePairs<String, Data>) throws -> Data {
        let archive = try Archive(accessMode: .create)
        for (name, data) in entries {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) {
                position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        return archive.data!
    }

    func kmzFile(
        _ entries: KeyValuePairs<String, Data>, _ name: String = "peach.kmz", limits: Kmz.Limits = .standard
    ) throws
        -> Overlay
    {
        try Kmz.read(try zipped(entries), fileName: name, limits: limits)
    }

    func refusal(_ read: () throws -> Overlay) -> String? {
        do {
            _ = try read()
            return nil
        } catch let error as FormatError {
            return error.message
        } catch {
            return "\(error)"
        }
    }

    func text(_ s: String) -> Data { Data(s.utf8) }

    func place(_ geometry: String, _ more: String = "") -> String { "<Placemark><name>HAWK</name>\(more)\(geometry)</Placemark>" }
    let point = "<Point><coordinates>-84.25,34.5,0</coordinates></Point>"

    /// A PNG header: enough to be told what it is and how big.
    func png(_ width: UInt32 = 4, _ height: UInt32 = 4) -> Data {
        var out = [UInt8](repeating: 0, count: 32)
        out.replaceSubrange(0..<8, with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        for (at, value) in [(16, width), (20, height)] {
            out[at] = UInt8(value >> 24)
            out[at + 1] = UInt8(value >> 16 & 0xFF)
            out[at + 2] = UInt8(value >> 8 & 0xFF)
            out[at + 3] = UInt8(value & 0xFF)
        }
        return Data(out)
    }

    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0x00, 0x10, 0x00, 0x20, 0x03, 0, 0, 0, 0])

    func ground(_ href: String, _ box: String = "<north>35</north><south>34</south><east>-83</east><west>-84</west>") -> String {
        "<GroundOverlay><name>IMAGERY</name><Icon><href>\(href)</href></Icon><LatLonBox>\(box)</LatLonBox></GroundOverlay>"
    }

    /// Says every entry unpacks to `size` bytes, in both of the places a zip says so.
    func lieAboutSizes(_ data: Data, _ size: UInt32) -> Data {
        var out = [UInt8](data)
        func u32(_ at: Int) -> UInt32 {
            UInt32(out[at]) | UInt32(out[at + 1]) << 8 | UInt32(out[at + 2]) << 16 | UInt32(out[at + 3]) << 24
        }
        func put(_ at: Int) {
            for k in 0..<4 { out[at + k] = UInt8(size >> (8 * UInt32(k)) & 0xFF) }
        }
        var at = 0
        while at + 4 < out.count {
            if u32(at) == 0x0403_4B50 { put(at + 22) }
            if u32(at) == 0x0201_4B50 { put(at + 24) }
            at += 1
        }
        return Data(out)
    }

    func limits(_ change: (inout Kmz.Limits) -> Void) -> Kmz.Limits {
        var limits = Kmz.Limits()
        change(&limits)
        return limits
    }

    // MARK: What is drawn

    @Test func readsAPointWithLatitudeAndLongitudeTheRightWayRound() throws {
        let doc = try kmlFile(kml(place(point)))
        #expect(doc.name == "OBJ PEACH")
        #expect(doc.features.count == 1)
        #expect(doc.features[0].id == "f0")
        #expect(doc.features[0].kind == "point")
        #expect(doc.features[0].name == "HAWK")
        #expect(doc.features[0].geometry == .point(LatLon(lat: 34.5, lon: -84.25)))
        #expect(doc.bounds == OverlayBox(south: 34.5, west: -84.25, north: 34.5, east: -84.25))
    }

    @Test func readsLinesRingsPolygonsWithTheirHolesAndSeveralGeometriesInOnePlacemark() throws {
        func ring(_ c: String) -> String { "<LinearRing><coordinates>\(c)</coordinates></LinearRing>" }
        let doc = try kmlFile(
            kml(
                """
                \(place("<LineString><coordinates>-84,34 -83.9,34.1</coordinates></LineString>"))
                \(place(ring("-84,34 -83,34 -83,35")))
                \(place("<Polygon><outerBoundaryIs>\(ring("-84,34 -83,34 -83,35 -84,34"))</outerBoundaryIs><innerBoundaryIs>\(ring("-83.6,34.2 -83.4,34.2 -83.4,34.4 -83.6,34.2"))</innerBoundaryIs></Polygon>"))
                \(place("<MultiGeometry>\(point)<LineString><coordinates>-84,34 -83,34</coordinates></LineString></MultiGeometry>"))
                """))
        #expect(doc.features.map(\.kind) == ["line", "line", "polygon", "point", "line"])
        guard case .polygon(let rings) = doc.features[2].geometry else {
            Issue.record("not a polygon")
            return
        }
        #expect(rings.count == 2)
        #expect(doc.summary == "1 point · 3 lines · 1 area")
    }

    @Test func readsAGxTrackAsALine() throws {
        let doc = try kmlFile(kml(place("<gx:Track><gx:coord>-84 34 100</gx:coord><gx:coord>-83.9 34.1 120</gx:coord></gx:Track>")))
        #expect(doc.features[0].kind == "line")
        #expect(doc.features[0].geometry == .line([LatLon(lat: 34, lon: -84), LatLon(lat: 34.1, lon: -83.9)]))
    }

    @Test func goesIntoFolders() throws {
        #expect(try kmlFile(kml("<Folder><Folder>\(place(point))</Folder></Folder>")).features.count == 1)
    }

    @Test func namesAFileWithNoDocumentNameAfterTheFile() throws {
        let doc = try kmlFile("<kml xmlns=\"http://www.opengis.net/kml/2.2\">\(place(point))</kml>", "route check.kml")
        #expect(doc.name == "route check")
    }

    @Test func spacesRoundACommaAreTakenOutOfACoordinate() throws {
        let doc = try kmlFile(kml(place("<LineString><coordinates>\n  -84 , 34 ,0\n\t-83 ,34\n</coordinates></LineString>")))
        #expect(doc.features[0].geometry == .line([LatLon(lat: 34, lon: -84), LatLon(lat: 34, lon: -83)]))
    }

    // MARK: Styles

    func style(_ id: String) -> String {
        "<Style id=\"\(id)\"><LineStyle><color>800000ff</color><width>3</width></LineStyle><PolyStyle><color>4000ff00</color>"
            + "<fill>1</fill><outline>0</outline></PolyStyle><IconStyle><color>ffff0000</color></IconStyle></Style>"
    }

    let polygon =
        "<Polygon><outerBoundaryIs><LinearRing><coordinates>-84,34 -83,34 -83,35 -84,34</coordinates></LinearRing></outerBoundaryIs></Polygon>"
    let line = "<LineString><coordinates>-84,34 -83,34</coordinates></LineString>"

    @Test func readsKmlsAabbggrrColours() throws {
        let doc = try kmlFile(kml("\(style("s"))\(place(polygon, "<styleUrl>#s</styleUrl>"))\(place(point, "<styleUrl>#s</styleUrl>"))"))
        let area = doc.features[0]
        #expect(area.color == "#ff0000")
        #expect(area.width == 3)
        #expect(area.fill?.color == "#00ff00")
        #expect(area.fill?.outlined == false)
        #expect(area.fill?.filled == true)
        #expect(abs(area.opacity - 128.0 / 255) < 1e-9)
        #expect(abs(area.fill!.opacity - 64.0 / 255) < 1e-9)
        #expect(doc.features[1].color == "#0000ff")
    }

    @Test func followsAStyleMapToItsNormalStyle() throws {
        let map =
            "<StyleMap id=\"m\"><Pair><key>highlight</key><styleUrl>#h</styleUrl></Pair><Pair><key>normal</key><styleUrl>#s</styleUrl></Pair></StyleMap>"
        let doc = try kmlFile(kml("\(style("s"))\(map)\(place(line, "<styleUrl>#m</styleUrl>"))"))
        #expect(doc.features[0].color == "#ff0000")
    }

    @Test func letsAPlacemarksOwnStyleWinOverTheOneItNames() throws {
        let own = "<Style><LineStyle><color>ff00ffff</color></LineStyle></Style>"
        let doc = try kmlFile(kml("\(style("s"))\(place(line, "<styleUrl>#s</styleUrl>\(own)"))"))
        #expect(doc.features[0].color == "#ffff00")
        #expect(doc.features[0].width == 3)
    }

    @Test func neverFollowsAStyleInAnotherFile() throws {
        #expect(try kmlFile(kml(place(point, "<styleUrl>http://example.test/x.kml#s</styleUrl>"))).features[0].color == "#ffffff")
    }

    @Test func doesNotHideTheMapUnderAPolygonThatStatesNoStyle() throws {
        #expect(try kmlFile(kml(place(polygon))).features[0].fill!.opacity < 1)
    }

    @Test func ignoresAColourThatIsNotOne() throws {
        let bad = "<Style id=\"s\"><LineStyle><color>red;background:url(x)</color></LineStyle></Style>"
        #expect(try kmlFile(kml("\(bad)\(place(line, "<styleUrl>#s</styleUrl>"))")).features[0].color == "#ffffff")
    }

    // MARK: Images

    @Test func drawsANorthUpPngOrJpegInTheArchiveByWhatItsBytesAre() throws {
        let doc = try kmzFile([
            "doc.kml": text(kml(ground("files/a.png") + ground("files/b.dat"))), "files/a.png": png(), "files/b.dat": jpeg,
        ])
        #expect(doc.images.map(\.mime) == ["image/png", "image/jpeg"])
        #expect(doc.images[0].bounds == OverlayBox(south: 34, west: -84, north: 35, east: -83))
        #expect(doc.images[0].bytes == png())
        #expect(doc.summary == "2 images")
    }

    @Test func findsAnImageRelativeToAKmlThatIsNotAtTheTop() throws {
        #expect(try kmzFile(["kml/main.kml": text(kml(ground("../img/a.png"))), "img/a.png": png()]).images.count == 1)
    }

    @Test func findsAnImageWhoseNameHasHadItsCaseChanged() throws {
        #expect(try kmzFile(["doc.kml": text(kml(ground("FILES/A.PNG"))), "files/a.png": png()]).images.count == 1)
    }

    @Test func findsAnImageByAPercentEncodedName() throws {
        #expect(try kmzFile(["doc.kml": text(kml(ground("files/my%20map.png?v=2"))), "files/my map.png": png()]).images.count == 1)
    }

    @Test func neverReachesForAnImageOutsideTheFile() throws {
        let doc = try kmzFile([
            "doc.kml": text(
                kml(
                    place(point) + ground("http://example.test/a.png") + ground("//example.test/a.png") + ground("file:///etc/passwd")
                        + ground("data:image/png;base64,AAAA")))
        ])
        #expect(doc.images.isEmpty)
        #expect(doc.leftOut.remoteImages == 4)
    }

    @Test func doesNotLeaveTheArchiveByAClimbingPath() throws {
        #expect(try kmzFile(["doc.kml": text(kml(place(point) + ground("../../../etc/passwd")))]).leftOut.badImages == 1)
    }

    @Test func refusesWhatIsNamedAPictureAndIsNot() throws {
        let doc = try kmzFile(["doc.kml": text(kml(place(point) + ground("a.png"))), "a.png": text("<svg onload=alert(1)>")])
        #expect(doc.images.isEmpty)
        #expect(doc.leftOut.badImages == 1)
    }

    @Test func leavesOutARotatedImageAndSaysSo() throws {
        let quad =
            "<GroundOverlay><Icon><href>a.png</href></Icon><gx:LatLonQuad><coordinates>-84,34 -83,34 -83,35 -84,35</coordinates></gx:LatLonQuad></GroundOverlay>"
        let doc = try kmzFile([
            "doc.kml": text(
                kml(
                    place(point)
                        + ground("a.png", "<north>35</north><south>34</south><east>-83</east><west>-84</west><rotation>30</rotation>")
                        + quad)),
            "a.png": png(),
        ])
        #expect(doc.leftOut.rotatedImages == 2)
        #expect(Kmz.leftOutWords(doc.leftOut)[0].contains("rotated images"))
    }

    @Test(arguments: [
        "<north>34</north><south>35</south><east>-83</east><west>-84</west>",
        "<north>95</north><south>34</south><east>-83</east><west>-84</west>",
        "<north>x</north><south>34</south><east>-83</east><west>-84</west>",
    ])
    func refusesABoxThatEnclosesNothingOrIsNotOnEarth(_ box: String) throws {
        #expect(try kmzFile(["doc.kml": text(kml(place(point) + ground("a.png", box))), "a.png": png()]).leftOut.badImages == 1)
    }

    @Test func willNotAskTheAppToAllocateAHugePictureItsHeaderClaims() {
        #expect(Kmz.imageInfo(png(20000, 20000)) == nil)
        #expect(Kmz.imageInfo(png(0, 10)) == nil)
        #expect(Kmz.imageInfo(png(4000, 4000)) == Kmz.ImageInfo(mime: "image/png", width: 4000, height: 4000))
        // Past what 32 bits multiplied hold, still refused rather than wrapped round.
        #expect(Kmz.imageInfo(png(UInt32.max, UInt32.max)) == nil)
        #expect(Kmz.imageInfo(jpeg) == Kmz.ImageInfo(mime: "image/jpeg", width: 32, height: 16))
    }

    @Test func stopsTakingImagesPastTheLimit() throws {
        let doc = try kmzFile(["doc.kml": text(kml(ground("a.png") + ground("a.png"))), "a.png": png()], limits: limits { $0.images = 1 })
        #expect(doc.images.count == 1)
        #expect(doc.leftOut.badImages == 1)
    }

    // MARK: What is said about the rest

    @Test func countsWhatItLeavesOut() throws {
        let doc = try kmlFile(
            kml(
                "\(place(point))<NetworkLink><Link><href>http://example.test/x.kml</href></Link></NetworkLink><ScreenOverlay/><PhotoOverlay/>\(place("<Model/>"))"
            ))
        #expect(doc.leftOut.networkLinks == 1)
        #expect(doc.leftOut.screenOverlays == 1)
        #expect(doc.leftOut.photoOverlays == 1)
        #expect(doc.leftOut.models == 1)
        #expect(Kmz.leftOutWords(doc.leftOut) == ["1 network link", "1 3D model", "1 screen overlay", "1 photo overlay"])
        #expect(doc.summary == "1 point · 4 left out")
    }

    @Test func saysWhyAFileCameToNothing() {
        #expect(refusal { try kmlFile(kml("<NetworkLink/>")) } == "\(Kmz.nothingToDraw) It holds 1 network link.")
        #expect(refusal { try kmlFile(kml("")) } == Kmz.nothingToDraw)
    }

    @Test func skipsACoordinateThatIsNoPlaceAndDrawsTheRest() throws {
        let doc = try kmlFile(
            kml(place("<LineString><coordinates>-84,34 abc,def -200,34 -84,95 0x10,20 -83,34</coordinates></LineString>")))
        #expect(doc.features[0].geometry == .line([LatLon(lat: 34, lon: -84), LatLon(lat: 34, lon: -83)]))
        #expect(doc.leftOut.unreadable == 4)
    }

    @Test func doesNotMakeUpAPlaceForAnEmptyPoint() {
        // The web holds only that it starts so (`toThrow` takes a part of the message).
        #expect(
            refusal { try kmlFile(kml(place("<Point><coordinates> </coordinates></Point>"))) }
                == "\(Kmz.nothingToDraw) It holds 1 unreadable item.")
    }

    @Test func takesADescriptionAsWords() {
        #expect(Kmz.plainDescription("<table><tr><td>Grid</td><td>16S</td></tr></table>") == "Grid 16S")
        #expect(Kmz.plainDescription("<script>alert(1)</script>Ridge &amp; road<img src=x onerror=alert(1)>") == "Ridge & road")
        #expect(Kmz.plainDescription("a<br>b") == "a\nb")
        // The script's end in another case is its end, as JavaScript's backreference under /i reads it; the long s is not an s.
        #expect(Kmz.plainDescription("<SCRIPT type=x>alert(1)</script >kept") == "kept")
        #expect(Kmz.plainDescription("&AMP;lt; a &nbsp; b") == "&lt; a b")
        #expect(Kmz.plainDescription("a < b and c") == "a < b and c")
        #expect(Kmz.plainDescription("one \n\u{3000}\n two") == "one\ntwo")
    }

    @Test func aLongNameOrDescriptionIsCutWithAnEllipsis() throws {
        let doc = try kmlFile(
            kml(
                "<Placemark><name>\(String(repeating: "N", count: 250))</name><description>\(String(repeating: "d ", count: 800))</description>\(point)</Placemark>"
            ))
        #expect(doc.features[0].name == String(repeating: "N", count: 199) + "…")
        #expect(doc.features[0].description.utf16.count == 1000)
        #expect(doc.features[0].description.hasSuffix("d…"))
    }

    // MARK: Hostile files

    @Test func refusesADocumentTypeAndAnEntityByTheirText() throws {
        #expect(refusal { try kmlFile(kml(place(point), head: "<!DOCTYPE kml [<!ENTITY a \"aaaa\">]>")) } == Kmz.declaresDtd)
        #expect(refusal { try kmzFile(["doc.kml": text(kml(place(point), head: "<!DOCTYPE kml>"))]) } == Kmz.declaresDtd)
    }

    @Test func isNotFooledByADeclarationBetweenACommentAndACdataSection() {
        #expect(refusal { try kmlFile(kml(place(point), head: "<!-- <![CDATA[ --><!DOCTYPE kml><!-- ]]> -->")) } == Kmz.declaresDtd)
    }

    @Test func readsADescriptionThatOnlyQuotesADocumentType() throws {
        let doc = try kmlFile(kml(place(point, "<description><![CDATA[what <!DOCTYPE means]]></description>")))
        #expect(doc.features.count == 1)
        // The tag is never closed, so it is words.
        #expect(doc.features[0].description == "what <!DOCTYPE means")
    }

    @Test func refusesWhatIsNotXmlAndXmlThatIsNotKml() {
        #expect(refusal { try kmlFile("<kml><unclosed>") } == Kmz.notXml)
        #expect(refusal { try kmlFile("<gpx version=\"1.1\"/>", "route.kml") } == Kmz.notKml)
    }

    @Test func refusesAnArchiveHoldingNoKmlAndOneThatIsDamaged() {
        #expect(refusal { try kmzFile(["readme.txt": text("hello")]) } == Kmz.notKml)
        #expect(refusal { try Kmz.read(Data([0x50, 0x4B, 1, 2, 3]), fileName: "bad.kmz") } == Kmz.damaged)
    }

    @Test func refusesAFileTooLargeBeforeReadingIt() {
        var asked = false
        #expect(
            refusal {
                try Kmz.read(fileName: "big.kml", claimedSize: Kmz.Limits.standard.fileBytes + 1) {
                    asked = true
                    return Data()
                }
            } == Kmz.tooLarge)
        #expect(!asked)
        #expect(
            refusal { try Kmz.read(fileName: "big.kml", claimedSize: 10) { Data(count: Kmz.Limits.standard.fileBytes + 1) } }
                == Kmz.tooLarge)
    }

    @Test func countsWhatUnpacksWhateverTheArchiveSaysItWillComeTo() throws {
        // Highly compressible, and its headers claim a dozen bytes: only counting as it inflates can catch it.
        let bomb = lieAboutSizes(
            try zipped(["doc.kml": text(kml(place(point), head: "<!-- \(String(repeating: "a", count: 200_000)) -->"))]), 12)
        #expect(refusal { try Kmz.read(bomb, fileName: "bomb.kmz", limits: limits { $0.inflatedBytes = 1000 }) } == Kmz.inflatesTooFar)
    }

    @Test func countsTheImagesAgainstTheSameBudgetAsTheKml() throws {
        var huge = Data(count: 4096)
        huge.replaceSubrange(0..<32, with: png())
        let file = try zipped(["doc.kml": text(kml(place(point) + ground("a.png"))), "a.png": huge])
        #expect(refusal { try Kmz.read(file, fileName: "peach.kmz", limits: limits { $0.inflatedBytes = 2048 }) } == Kmz.inflatesTooFar)
        // With room for both it is read.
        #expect(try Kmz.read(file, fileName: "peach.kmz").images.count == 1)
    }

    @Test func refusesTooManyEntriesPlacemarksOrCoordinates() {
        #expect(
            refusal {
                try kmzFile(
                    ["doc.kml": text(kml(place(point))), "a.txt": text("a"), "b.txt": text("b")], limits: limits { $0.entries = 2 })
            }?.contains("too many files") == true)
        #expect(
            refusal { try kmlFile(kml(place(point) + place(point)), limits: limits { $0.features = 1 }) }?.contains(
                "more than the map can draw") == true)
        #expect(
            refusal { try kmlFile(kml(place(line)), limits: limits { $0.coordinates = 1 }) }?.contains("more than the map can draw") == true
        )
    }

    @Test func refusesNestingDeeperThanARealFiles() {
        let depth = Kmz.Limits.standard.depth + 2
        let folders = String(repeating: "<Folder>", count: depth) + place(point) + String(repeating: "</Folder>", count: depth)
        #expect(refusal { try kmlFile(kml(folders)) } == Kmz.notKml)
        let multi = String(repeating: "<MultiGeometry>", count: depth) + point + String(repeating: "</MultiGeometry>", count: depth)
        #expect(refusal { try kmlFile(kml(place(multi))) } == Kmz.notKml)
    }

    @Test func keepsAFilesWordsAsText() throws {
        let name = "<img src=x onerror=alert(1)>"
        let doc = try kmlFile(kml("<Placemark><name>\(name.replacingOccurrences(of: "<", with: "&lt;"))</name>\(point)</Placemark>"))
        #expect(doc.features[0].name == name)
    }

    // MARK: Which KML a KMZ is about

    @Test func isDocKmlWhateverElseIsThere() {
        #expect(Kmz.mainKml(in: ["a.kml", "doc.kml"]) == "doc.kml")
        #expect(Kmz.mainKml(in: ["a.kml", "DOC.KML"]) == "DOC.KML")
    }

    @Test func isOtherwiseTheShallowest() {
        #expect(Kmz.mainKml(in: ["deep/down/a.kml", "top.kml"]) == "top.kml")
        #expect(Kmz.mainKml(in: ["b/one.kml", "a/two.KML"]) == "b/one.kml")
    }

    @Test func isNoneWhereThereIsNone() {
        #expect(Kmz.mainKml(in: ["a.txt"]) == nil)
    }

    @Test func aKmzsMainKmlIsFoundThroughItsArchive() throws {
        let doc = try kmzFile(["deep/down/a.kml": text(kml(place(point))), "top.kml": text(kml(place(point) + place(point)))])
        #expect(doc.features.count == 2)
    }
}
