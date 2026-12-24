import CoreFormats
import CoreModel
import Foundation

// What an LZ card shows of each scene: all of it, with nothing held, and nothing being drawn.

extension LzScene {
    public var unheld: LzScene {
        var scene = self
        scene.heldCorner = nil
        scene.draft = []
        scene.backstopDraft = []
        scene.handles = false
        for i in scene.aircraft.indices { scene.aircraft[i].selected = false }
        for i in scene.pzMarkers.indices { scene.pzMarkers[i].selected = false }
        for i in scene.sectors.indices { scene.sectors[i].selected = false }
        for i in scene.goArounds.indices { scene.goArounds[i].selected = false }
        for i in scene.doghouses.indices { scene.doghouses[i].selected = false }
        for i in scene.units.indices { scene.units[i].selected = false }
        for i in scene.backstops.indices { scene.backstops[i].selected = false }
        scene.measure?.selected = false
        return scene
    }
}

extension RouteScene {
    public var unheld: RouteScene {
        var scene = self
        scene.draft = []
        for i in scene.routes.indices {
            scene.routes[i].selected = false
            for j in scene.routes[i].pins.indices { scene.routes[i].pins[j].selected = false }
        }
        return scene
    }
}

extension MeasuresScene {
    public var unheld: MeasuresScene {
        var scene = self
        scene.draft = []
        for i in scene.lines.indices { scene.lines[i].held = false }
        return scene
    }
}

extension PointScene {
    public var unheld: PointScene {
        var scene = self
        for i in scene.pins.indices { scene.pins[i].held = false }
        return scene
    }
}

extension ThreatScene {
    public var unheld: ThreatScene {
        var scene = self
        for i in scene.pins.indices { scene.pins[i].held = false }
        return scene
    }
}

/// Pictures laid on the ground (terrain masks, imported images) kept only where they are in a picture drawn off the screen. MapLibre never
/// counts an image source wholly out of view as loaded, so its snapshotter waited for ever: a threat hundreds of miles from an LZ/PZ left
/// it with no card (found on the simulator, 2026-12-24).
extension OverlayBox {
    /// Whether two boxes share more than a sliver, either side of the antimeridian.
    func shares(_ other: OverlayBox) -> Bool {
        let (h, w) = ((north - south) / 1000, (east - west) / 1000)
        guard other.north > south + h, other.south < north - h else { return false }
        return [-360.0, 0, 360].contains { other.east + $0 > west + w && other.west + $0 < east - w }
    }
}

extension ThreatScene {
    public func pictured(in box: OverlayBox) -> ThreatScene {
        var scene = self
        scene.masks = masks.filter {
            box.shares(OverlayBox(south: $0.image.south, west: $0.image.west, north: $0.image.north, east: $0.image.east))
        }
        return scene
    }
}

extension OverlayScene {
    public func pictured(in box: OverlayBox) -> OverlayScene {
        var scene = self
        scene.pictures = pictures.filter { box.shares($0.box) }
        return scene
    }
}

extension CaptureArea {
    public var center: LatLon { LatLon(lat: (box.south + box.north) / 2, lon: (box.west + box.east) / 2) }

    /// MapLibre's zoom (512 points round the world at 0) at which the area is the picture's width across.
    public var zoom: Double { log2(360 / (box.east - box.west) * Self.width / 512) }

    /// Where a place is on the picture, in points from its top left, the picture north up at `zoom` round `center`.
    public func point(_ at: LatLon) -> ScreenPoint {
        func mercator(_ lat: Double) -> Double { log(tan(.pi / 4 + lat * .pi / 360)) }
        let perDegree = 512 * pow(2, zoom) / 360
        return ScreenPoint(
            x: Self.width / 2 + (at.lon - center.lon) * perDegree,
            y: Self.height / 2 - (mercator(at.lat) - mercator(center.lat)) * 180 / .pi * perDegree)
    }
}
