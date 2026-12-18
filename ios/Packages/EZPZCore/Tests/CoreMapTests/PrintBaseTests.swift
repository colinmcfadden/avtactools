import CoreGeo
import CoreModel
import Testing

@testable import CoreMap

@Suite struct PrintBaseTests {
    private let target = LatLon(lat: 34.6947, lon: -84.4822)
    private func shown(_ id: String) -> MapBaseStyle { MapStyles.byId(id, "pk.test") }

    @Test func aCardIsNeverOnMapbox() {
        let box = CaptureArea(around: target).box
        for style in MapStyles.available("pk.test") {
            let base = PrintBase.of(style, box: box, width: 1989, height: 1665)
            #expect(!base.style.tiles.contains("mapbox"))
            #expect(!base.style.needsMapboxToken)
        }
        let satellite = PrintBase.of(shown("satellite"), box: box, width: 1989, height: 1665)
        #expect(satellite.style == PrintBase.imagery)
        #expect(satellite.words == PrintBase.Words.naipTiles)
        #expect(satellite.wordsWithNaip == PrintBase.Words.naip)
        let topo = PrintBase.of(shown("topo"), box: box, width: 1989, height: 1665)
        #expect(topo == PrintBase(style: PrintBase.topo, words: PrintBase.Words.topo))
    }

    @Test func theFaasChartIsDrawnAsItShows() {
        let vfr = shown("vfr-sectional")
        #expect(PrintBase.of(vfr, box: CaptureArea(around: target).box, width: 100, height: 100) == PrintBase(style: vfr))
    }

    @Test func outsideTheLowerFortyEightThereIsNoImagery() {
        for at in [LatLon(lat: 61.2, lon: -149.9), LatLon(lat: 21.3, lon: -157.8), LatLon(lat: 49.599, lon: -100)] {
            let base = PrintBase.of(shown("satellite"), box: CaptureArea(around: at).box, width: 100, height: 100)
            #expect(base == PrintBase(style: PrintBase.topo, words: PrintBase.Words.noImagery))
        }
    }

    /// The corners as pyproj gives them in EPSG:3857, to the centimetre the web writes.
    @Test func naipIsAskedForTheBoxInWebMercator() throws {
        let box = ChartBox(-84.5, 34.5, -84.4, 34.6)
        let url = try #require(PrintBase.naipURL(box, width: 5000, height: 2500)?.absoluteString)
        #expect(url.hasPrefix(PrintBase.naipExport + "?bbox=-9406496.97,4096139.04,-9395365.02,4109654.73&"))
        #expect(url.hasSuffix("&bboxSR=3857&imageSR=3857&size=4000,2000&format=jpg&f=image"))
    }

    @Test func aPlacesPointIsOnThePicture() {
        for scale in CaptureArea.scales {
            let area = CaptureArea(around: target, scale: scale)
            let middle = area.point(target)
            #expect(abs(middle.x - CaptureArea.width / 2) < 1e-6 && abs(middle.y - CaptureArea.height / 2) < 1e-6)
            let corner = area.point(LatLon(lat: area.box.north, lon: area.box.west))
            // The picture's shape is the box's to within a point: Mercator stretches its north a little more than its south.
            #expect(abs(corner.x) < 1e-6 && abs(corner.y) < 1)
        }
    }

    @Test func theAreaIsTheWebsAndGrowsToHoldTheLz() {
        let area = CaptureArea(around: target)
        #expect(abs(area.box.north - area.box.south - 0.005) < 1e-12)
        #expect(area.holds(target))
        #expect(CaptureArea.scale(around: target, holding: []) == 1)
        let far = LatLon(lat: target.lat + 0.004, lon: target.lon)
        #expect(CaptureArea.scale(around: target, holding: [target, far]) == 2)
        #expect(CaptureArea.scale(around: target, holding: [LatLon(lat: target.lat + 1, lon: target.lon)]) == 4)
    }
}
