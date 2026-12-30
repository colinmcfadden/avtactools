import CoreModel
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// What a file brought in is, by its content (the web's `detectImport.js`).
@Suite struct ImportDetectTests {
    @Test func aMissionLocalPointsAndThreatsAreToldByWhatTheyHold() throws {
        let mission = ImportDetect.detect(fileName: "anything.zip", bytes: try Fixtures.bytes("msnx/sketch-two-routes.msnx"))
        guard case .mission = mission.found else {
            Issue.record("a mission")
            return
        }
        #expect(mission.label == "Mission file")
        #expect(mission.summary.hasPrefix("2 routes · "))

        let points = ImportDetect.detect(fileName: "pts.bin", bytes: try Fixtures.bytes("sqlite/local-points.lps"))
        guard case .points(let set) = points.found else {
            Issue.record("local points")
            return
        }
        #expect(points.summary == "\(set.points.count) point\(set.points.count == 1 ? "" : "s")")
        #expect(points.name == points.name.uppercased())

        let threats = ImportDetect.detect(fileName: "t.ths", bytes: try Fixtures.bytes("sqlite/threats.ths"))
        guard case .threats = threats.found else {
            Issue.record("threats")
            return
        }
    }

    @Test func aGpxWithOnlyWaypointsIsLocalPointsAndOneWithARouteIsRoutes() {
        let waypoints = """
            <?xml version="1.0"?><!-- a note --><gpx version="1.1"><wpt lat="34.5" lon="-84.2"><name>HAWK</name></wpt></gpx>
            """
        let detected = ImportDetect.detect(fileName: "drop.gpx", bytes: Data(waypoints.utf8))
        guard case .points(let set) = detected.found else {
            Issue.record("points: \(detected.error ?? "")")
            return
        }
        #expect(set.points.map(\.name) == ["HAWK"])
        #expect(detected.name == "DROP")

        let route = """
            <gpx version="1.1"><rte><name>EAGLE</name><rtept lat="34.5" lon="-84.2"><name>A</name></rtept>\
            <rtept lat="34.6" lon="-84.3"><name>B</name></rtept></rte></gpx>
            """
        guard case .routes(let file) = ImportDetect.detect(fileName: "x.xml", bytes: Data(route.utf8)).found else {
            Issue.record("routes")
            return
        }
        #expect(file.routes.count == 1)
    }

    @Test func aKmlIsAnOverlayAndAZipOfOneIsToo() throws {
        let kml =
            #"<kml xmlns="http://www.opengis.net/kml/2.2"><Document><name>Peach</name><Placemark><Point><coordinates>-84.25,34.5,0</coordinates></Point></Placemark></Document></kml>"#
        guard case .overlay = ImportDetect.detect(fileName: "peach", bytes: Data(kml.utf8)).found else {
            Issue.record("overlay")
            return
        }
        let kmz = try MsnxTest.zip([(name: "doc.kml", data: Data(kml.utf8))])
        let detected = ImportDetect.detect(fileName: "peach.zip", bytes: kmz)
        guard case .overlay = detected.found else {
            Issue.record("a kmz: \(detected.error ?? "")")
            return
        }
        #expect(detected.name == "PEACH")
    }

    @Test func whatCannotBeReadSaysWhyInWords() {
        let junk = ImportDetect.detect(fileName: "notes.txt", bytes: Data("hello".utf8))
        #expect(junk.found == nil)
        #expect(junk.error?.hasPrefix("This isn't a file EZ/PZ brings in") == true)
        let broken = ImportDetect.detect(fileName: "x.gpx", bytes: Data("<gpx><wpt".utf8))
        #expect(broken.found == nil)
        #expect(broken.error?.hasPrefix("This file") == true)
        #expect(ImportDetect.detect(fileName: "map.tif", bytes: Data([0x49, 0x49, 0x2A, 0])).error?.contains("on the web") == true)
    }

    @Test func theRootElementIsReadPastDeclarationsCommentsAndAPrefix() {
        #expect(ImportDetect.rootElement(Data("\u{FEFF}<?xml version='1.0'?>\n<!-- x -->\n<gpx:gpx>".utf8)) == "gpx")
        #expect(ImportDetect.rootElement(Data("<flight-plan xmlns='x'>".utf8)) == "flight-plan")
        #expect(ImportDetect.rootElement(Data("not xml".utf8)) == nil)
    }

    @Test func pointsGoOutAsGpxWaypointsTheWebsWay() {
        let gpx = PointFiles.gpx(
            name: "A & B",
            points: [
                SetPoint(id: "1", name: "HAWK", description: "<north>", group: "", icon: "", elevationFt: 1000, lat: 34.5, lon: -84.25)
            ])
        #expect(
            gpx.contains(
                #"<wpt lat="34.500000" lon="-84.250000"><ele>304.80</ele><name>HAWK</name><desc>&lt;north&gt;</desc><type>Default</type></wpt>"#
            ))
        #expect(gpx.contains("<metadata><name>A &amp; B</name></metadata>"))
        #expect(PointFiles.fileName(" my pts/2 ", "gpx") == "my_pts_2.gpx")
        #expect(PointFiles.fileName("...", "gpx") == "local_points.gpx")
    }
}
