import CoreFormats
import CoreJS
import CoreModel
import Foundation

/// The local points shown on the map (Android's `PointScene`): every shown set's points as dots in its colour, the held one larger with
/// an amber ring. Their names are drawn over the map from `labelled`, as the routes' are.
public struct PointScene: Equatable, Sendable {
    public struct Pin: Equatable, Sendable {
        public var setId: String
        public var pointId: String
        public var name: String
        public var color: String
        public var at: LatLon
        public var held: Bool

        public init(setId: String, pointId: String, name: String, color: String, at: LatLon, held: Bool) {
            self.setId = setId
            self.pointId = pointId
            self.name = name
            self.color = color
            self.at = at
            self.held = held
        }
    }

    public var pins: [Pin]

    public init(pins: [Pin] = []) { self.pins = pins }

    public func geoJson() -> String {
        LzScene.collection(
            pins.map {
                LzScene.feature(["role": .string("point"), "color": .string($0.color), "held": .bool($0.held)], LzScene.point($0.at))
            })
    }

    /// Names are drawn from MapLibre zoom 11 (Leaflet's 12), at most 40, nearest the middle of the view first, one that would sit on a
    /// name already placed left out; the held one always.
    public static let namesFromZoom = 11.0
    public static let maxNames = 40

    public func labelled(
        zoom: Double, middle: ScreenPoint, most: Int = maxNames, project: (LatLon) -> ScreenPoint?
    ) -> [(pin: Pin, at: ScreenPoint)] {
        var placed: [(pin: Pin, at: ScreenPoint)] = []
        let projected = pins.compactMap { pin -> (Pin, ScreenPoint)? in
            guard !pin.name.isEmpty, let p = project(pin.at) else { return nil }
            return (pin, p)
        }
        for (pin, p) in projected where pin.held { placed.append((pin, p)) }
        guard zoom >= Self.namesFromZoom else { return placed }
        let rest = projected.filter { !$0.0.held }.sorted {
            hypot($0.1.x - middle.x, $0.1.y - middle.y) < hypot($1.1.x - middle.x, $1.1.y - middle.y)
        }
        for (pin, p) in rest {
            if placed.count >= most { break }
            // A name is about 70 by 16 points: one closer than that to another's place would sit on it.
            if placed.contains(where: { abs($0.at.x - p.x) < 70 && abs($0.at.y - p.y) < 18 }) { continue }
            placed.append((pin, p))
        }
        return placed
    }
}

public enum PointHitTest {
    /// The point under the finger, the nearest within reach.
    public static func pick(
        _ scene: PointScene, at finger: ScreenPoint, reach: Double, project: (LatLon) -> ScreenPoint?
    )
        -> PointScene.Pin?
    {
        var best: PointScene.Pin?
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

/// The map overlays brought in from a KMZ or a KML, as MapLibre draws them: their placemarks as GeoJSON in the file's colours, and their
/// north-up pictures laid on their boxes.
public struct OverlayScene: Equatable, Sendable {
    public struct Picture: Equatable, Sendable {
        public var id: String
        public var box: OverlayBox
        public var opacity: Double
        public var bytes: Data
    }

    public var features: [OverlayFeature]
    public var pictures: [Picture]

    public init(_ overlays: [(id: String, overlay: Overlay)] = []) {
        features = overlays.flatMap(\.overlay.features)
        pictures = overlays.flatMap { item in
            item.overlay.images.map { Picture(id: "\(item.id)-\($0.id)", box: $0.bounds, opacity: $0.opacity, bytes: $0.bytes) }
        }
    }

    public func geoJson() -> String {
        LzScene.collection(
            features.map { f in
                let geometry: JSONTree =
                    switch f.geometry {
                    case .point(let p): LzScene.point(p)
                    case .line(let line): LzScene.line(line)
                    case .polygon(let rings):
                        .object([
                            "type": .string("Polygon"), "coordinates": .array(rings.map { .array($0.map(LzScene.position)) }),
                        ])
                    }
                return LzScene.feature(
                    [
                        "kind": .string(f.kind), "color": .string(f.color), "opacity": .number(f.opacity), "width": .number(f.width ?? 2),
                        "fillColor": .string(f.fill?.color ?? f.color), "fillOpacity": .number(f.fill?.opacity ?? 0),
                        "filled": .bool(f.fill?.filled ?? false), "outlined": .bool(f.fill?.outlined ?? true),
                    ], geometry)
            })
    }
}
