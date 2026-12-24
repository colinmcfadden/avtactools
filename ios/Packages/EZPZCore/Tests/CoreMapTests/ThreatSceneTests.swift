import CoreGeo
import CoreJS
import CoreModel
import Foundation
import Testing

@testable import CoreMap

/// Android's `ThreatSceneTest` and `ThreatHitTestTest`.
@Suite struct ThreatSceneTests {
    private func entry(_ id: String, lat: Double = 34.5, lon: Double = -84.2, visible: Bool = true) -> ThreatEntry {
        ThreatEntry(
            id: id,
            threat: Threat(
                name: id, milstdId: "SHGPEWMAI------", lat: lat, lon: lon, information: "", source: "", radars: Radars.defaultPair()),
            visible: visible)
    }

    @Test func aHiddenThreatDrawsNothingAndRingsOffLeavesItsMarker() {
        let mask = ThreatScene.Mask(id: "a-0", south: 1, west: 1, north: 2, east: 2, dataUri: "data:image/png;base64,AAAA")
        let scene = ThreatScene.of(
            [entry("a"), entry("b", visible: false), entry("c"), entry("d", lat: .nan)], held: "c", masks: ["a": [mask], "b": [mask]],
            ringsOff: ["c"])
        #expect(scene.pins.map(\.id) == ["a", "c"])
        #expect(scene.pins.map(\.held) == [false, true])
        #expect(scene.rings.map(\.threatId) == ["a", "a"])
        #expect(scene.rings.map(\.dashed) == [true, false])
        #expect(scene.rings.map(\.color) == ["#FBBF24", "#EF4444"])
        #expect(scene.masks == [mask])
        #expect(mask.image.png?.count == 3)
    }

    @Test func aRadarWithNoRingOrNoRangeDrawsNone() {
        var e = entry("a")
        e.threat.radars[0].showRangeRings = false
        e.threat.radars[1].rangeNmi = 0
        #expect(ThreatScene.of([e]).rings.isEmpty)
    }

    @Test func aRingIsItsRangeFromTheThreatOnFourContinentsAndDoesNotJumpTheAntimeridian() throws {
        for at in [LatLon(lat: 34.5, lon: -84.2), LatLon(lat: -33.9, lon: 151.2), LatLon(lat: 69, lon: 18), LatLon(lat: 10, lon: 179.9)] {
            let ring = ThreatScene.circle(at, radiusNmi: 25)
            #expect(ring.count == 97)
            for p in ring { #expect(abs(GreatCircle.distanceNm(at.lat, at.lon, p.lat, p.lon) - 25) < 0.15) }
            for (a, b) in zip(ring, ring.dropFirst()) { #expect(abs(a.lon - b.lon) < 1) }
        }
        let json = try JSONTree.parse(ThreatScene.of([entry("a")]).ringsGeoJson())
        #expect(json.objectValue?["features"]?.arrayValue?.count == 2)
    }

    @Test func theNearestWithinReachIsHitAndALaterOneWinsATie() {
        let project: (LatLon) -> ScreenPoint? = { ScreenPoint(x: $0.lon, y: $0.lat) }
        let scene = ThreatScene.of([entry("a", lat: 10, lon: 10), entry("b", lat: 10, lon: 10), entry("c", lat: 40, lon: 10)])
        #expect(ThreatHitTest.pick(scene, at: ScreenPoint(x: 10, y: 12), reach: 24, project: project)?.id == "b")
        #expect(ThreatHitTest.pick(scene, at: ScreenPoint(x: 10, y: 38), reach: 24, project: project)?.id == "c")
        #expect(ThreatHitTest.pick(scene, at: ScreenPoint(x: 100, y: 38), reach: 24, project: project) == nil)
    }
}
