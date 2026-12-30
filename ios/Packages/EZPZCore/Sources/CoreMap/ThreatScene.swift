import CoreModel
import Foundation

/// The threats as the map draws them (Android's `ThreatScene`): hidden ones contribute nothing. Markers and names are drawn over the map;
/// range rings are GeoJSON lines, so MapLibre keeps them on the ground while the camera moves; a terrain mask is a picture the server made,
/// drawn under the rings, only while it is still the mask of its threat.
public struct ThreatScene: Equatable, Sendable {
    public struct Pin: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var sidc: String
        public var at: LatLon
        public var held: Bool
    }

    /// One radar's maximum range, drawn round its threat: engagement solid red, detection dashed amber.
    public struct Ring: Equatable, Sendable {
        public var threatId: String
        public var type: Int
        public var at: LatLon
        public var rangeNmi: Double
        public var color: String { type == Radars.engagement ? "#EF4444" : "#FBBF24" }
        public var dashed: Bool { type != Radars.engagement }
    }

    /// One radar's terrain mask over its box. `id` names the threat and the radar, so a mask that has not changed is not drawn again.
    public struct Mask: Equatable, Sendable {
        public var id: String
        public var image: SlopeImage

        public init(id: String, south: Double, west: Double, north: Double, east: Double, dataUri: String) {
            self.id = id
            image = SlopeImage(south: south, west: west, north: north, east: east, dataUri: dataUri)
        }
    }

    public var pins: [Pin]
    public var rings: [Ring]
    public var masks: [Mask]

    public init(pins: [Pin] = [], rings: [Ring] = [], masks: [Mask] = []) {
        self.pins = pins
        self.rings = rings
        self.masks = masks
    }

    /// `masks` are those to draw, by the threat's id; `ringsOff` the threats whose rings this device leaves off (their markers stay).
    public static func of(
        _ entries: [ThreatEntry], held: String? = nil, masks: [String: [Mask]] = [:], ringsOff: Set<String> = []
    ) -> ThreatScene {
        let visible = entries.filter { $0.visible && $0.threat.lat.isFinite && $0.threat.lon.isFinite }
        func at(_ t: Threat) -> LatLon { LatLon(lat: t.lat, lon: t.lon) }
        return ThreatScene(
            pins: visible.map { Pin(id: $0.id, name: $0.threat.name, sidc: $0.threat.milstdId, at: at($0.threat), held: $0.id == held) },
            rings: visible.filter { !ringsOff.contains($0.id) }.flatMap { entry in
                entry.threat.radars.filter { $0.showRangeRings && $0.rangeNmi.isFinite && $0.rangeNmi > 0 }.map {
                    Ring(threatId: entry.id, type: $0.type, at: at(entry.threat), rangeNmi: $0.rangeNmi)
                }
            },
            masks: visible.flatMap { masks[$0.id] ?? [] })
    }

    public func ringsGeoJson() -> String {
        LzScene.collection(
            rings.map {
                LzScene.feature(
                    ["color": .string($0.color), "dashed": .bool($0.dashed)], LzScene.line(Self.circle($0.at, radiusNmi: $0.rangeNmi)))
            })
    }

    static let earthRadiusNmi = 3440.065
    static let ringSegments = 96

    /// A closed loop of points `radiusNmi` from `center` along the surface, starting due north and going clockwise. Its longitudes are not
    /// wrapped into ±180: a ring across the antimeridian stays one line.
    static func circle(_ center: LatLon, radiusNmi: Double) -> [LatLon] {
        let angular = radiusNmi / earthRadiusNmi
        let lat1 = center.lat * .pi / 180
        let lon1 = center.lon * .pi / 180
        return (0...ringSegments).map { i in
            let bearing = Double(i) * 2 * .pi / Double(ringSegments)
            let lat2 = asin(sin(lat1) * cos(angular) + cos(lat1) * sin(angular) * cos(bearing))
            let lon2 = lon1 + atan2(sin(bearing) * sin(angular) * cos(lat1), cos(angular) - sin(lat1) * sin(lat2))
            return LatLon(lat: lat2 * 180 / .pi, lon: lon2 * 180 / .pi)
        }
    }
}

public enum ThreatHitTest {
    /// The nearest visible threat within a finger's reach; a later one wins a tie, being drawn over an earlier one.
    public static func pick(
        _ scene: ThreatScene, at finger: ScreenPoint, reach: Double, project: (LatLon) -> ScreenPoint?
    ) -> ThreatScene.Pin? {
        var best: ThreatScene.Pin?
        var bestDistance = reach
        for pin in scene.pins {
            guard let p = project(pin.at) else { continue }
            let d = hypot(finger.x - p.x, finger.y - p.y)
            if d <= bestDistance {
                best = pin
                bestDistance = d
            }
        }
        return best
    }
}
