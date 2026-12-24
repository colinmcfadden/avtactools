import CoreGeo
import CoreJS
import CoreModel
import CorePlanning
import Foundation

/// A placed aircraft, as drawn: where, turned how, as big as its rotor, and red if too close to another (Android's `SceneAircraft`).
public struct SceneAircraft: Equatable, Sendable {
    public var ref: GraphicRef
    public var at: LatLon
    public var rotationDeg: Double
    public var diameterM: Double
    /// The tip clearance it needs from another's rotor: the keep-out ring round it is its rotor radius plus this.
    public var clearanceM: Double
    public var iconKey: String
    public var designation: String
    public var violating: Bool
    public var selected: Bool
    /// What the crew calls it (a chalk or tail number), written under it; nil with none.
    public var name: String?
}

/// The line between two aircraft's rotor tips and what it says, in feet; red when too close.
public struct SceneSeparation: Equatable, Sendable {
    public var from: LatLon
    public var to: LatLon
    public var gapFt: Double
    public var violating: Bool
    public var label: String { "\(Int64(max(0, Js.round(gapFt)))) ft" }
    public var middle: LatLon { LatLon(lat: (from.lat + to.lat) / 2, lon: (from.lon + to.lon) / 2) }
}

/// A PZ marker: an arrow from its anchor to its tip.
public struct ScenePz: Equatable, Sendable {
    public var ref: GraphicRef
    public var anchor: LatLon
    public var tip: LatLon
    public var selected: Bool
}

public struct SceneSector: Equatable, Sendable {
    public var ref: GraphicRef
    public var ring: [LatLon]
    public var selected: Bool
}

/// A go-around arrow; `direction` the web's "left" or "right".
public struct SceneGoAround: Equatable, Sendable {
    public var ref: GraphicRef
    public var at: LatLon
    public var rotationDeg: Double
    public var direction: String?
    public var selected: Bool
}

/// A doghouse: the label box beside the LZ, turned by its heading, saying what the web's box says.
public struct SceneDoghouse: Equatable, Sendable {
    public var ref: GraphicRef
    public var at: LatLon
    public var rotationDeg: Double
    public var label: String
    public var heading: String
    public var minutes: String
    public var seconds: String
    public var distanceKm: String
    public var airspeedKts: String
    public var selected: Bool
}

/// A unit: a MIL-STD-2525C symbol with its labels at `at`; `sidc` nil for an older unit that was an image (a plain marker).
public struct SceneUnit: Equatable, Sendable {
    public var ref: GraphicRef
    public var at: LatLon
    public var sidc: String?
    public var uniqueDesignation: String
    public var higherFormation: String
    public var selected: Bool
}

/// A backstop's arrow, read-only here, and the words of its label (`186°T · 1.8 km`).
public struct SceneBackstop: Equatable, Sendable {
    public var ref: GraphicRef
    public var line: [LatLon]
    public var tail: LatLon
    public var tip: LatLon
    public var label: String?
    public var selected: Bool
}

/// The LZ's orange measurement line: its corner, the ends of its length and width, and whether it is held.
public struct SceneMeasure: Equatable, Sendable {
    public var line: LzMeasure.Line
    public var selected: Bool
    /// The web's labels, `Math.round(dist) + " ft"`, with no thousands separator.
    public var lengthText: String { "\(line.lengthFt) ft" }
    public var widthText: String { "\(line.widthFt) ft" }
}

/// What a long press on the map picks up (the web's handles): a graphic whole, a PZ marker's tip, a backstop's arrow by its head (to
/// aim it) or along its shaft (to move it), or a part of the measurement line.
public enum PressTarget: Equatable, Sendable {
    case graphic(GraphicRef)
    case pzTip(GraphicRef)
    case backstopTip(GraphicRef)
    case backstopArrow(GraphicRef)
    case measure(LzMeasure.Part)
}

/// A contour line's piece: its height in feet, whether every fifth (major), whether inside the LZ, its points and where its number goes.
public struct ContourPiece: Equatable, Sendable {
    public var elevationFt: Int
    public var major: Bool
    public var inside: Bool
    public var points: [LatLon]
    public var label: LatLon?
    public init(elevationFt: Int, major: Bool, inside: Bool, points: [LatLon], label: LatLon? = nil) {
        self.elevationFt = elevationFt
        self.major = major
        self.inside = inside
        self.points = points
        self.label = label
    }
}

/// The slope map: a PNG as a data URI and the box it covers, and the contours of the ground drawn over it. Shown and hidden together.
public struct SlopeImage: Equatable, Sendable {
    public var south, west, north, east: Double
    public var dataUri: String
    public var contours: [ContourPiece]
    public init(south: Double, west: Double, north: Double, east: Double, dataUri: String, contours: [ContourPiece] = []) {
        (self.south, self.west, self.north, self.east) = (south, west, north, east)
        self.dataUri = dataUri
        self.contours = contours
    }

    /// The PNG's bytes, or nil when the data URI is not a base-64 PNG.
    public var png: Data? {
        guard let comma = dataUri.firstIndex(of: ","), dataUri[..<comma].hasSuffix(";base64") else { return nil }
        return Data(base64Encoded: String(dataUri[dataUri.index(after: comma)...]))
    }

    public func contourGeoJson() -> String {
        let features: [JSONTree] = contours.filter { $0.points.count >= 2 }.map { piece in
            LzScene.feature(
                ["major": .bool(piece.major), "inside": .bool(piece.inside), "elevationFt": .number(Double(piece.elevationFt))],
                LzScene.line(piece.points))
        }
        return LzScene.collection(features)
    }

    public static let noContours = #"{"type":"FeatureCollection","features":[]}"#
}

/// What the map draws for the open LZ/PZ, as plain data (Android's `LzScene` with `GraphicsScene`), so what is drawn is tested
/// without a GPU. The vector part goes to MapLibre as GeoJSON, each feature carrying a `role` its layer chooses by; the aircraft,
/// doghouses, units, arrows and words are drawn over the map, projected from their places.
public struct LzScene: Equatable, Sendable {
    public var target: LatLon?
    /// The analysis boundary, not closed.
    public var boundary: [LatLon]
    /// A boundary the person drew and has not analysed: a line (two points) or a polygon.
    public var drawn: [LatLon]
    public var slope: SlopeImage?
    /// The corners of a boundary being drawn now, in order.
    public var draft: [LatLon]
    public var heldCorner: BoundaryCornerRef?
    /// The diagram's own view, `view.showLZOutline` (the web's *LZ Box*).
    public var boundaryShown: Bool

    public var aircraft: [SceneAircraft] = []
    public var separations: [SceneSeparation] = []
    public var pzMarkers: [ScenePz] = []
    public var sectors: [SceneSector] = []
    public var goArounds: [SceneGoAround] = []
    public var doghouses: [SceneDoghouse] = []
    public var units: [SceneUnit] = []
    public var backstops: [SceneBackstop] = []
    /// A backstop's line being drawn now, in order.
    public var backstopDraft: [LatLon] = []
    public var measure: SceneMeasure?
    /// Whether the boundary's corners are drawn, to be held; not on a card, where nothing can be.
    public var handles = true
    /// The zoom (Leaflet's) at which the doghouses, go-arounds and units are drawn full size (`GraphicScale.referenceZoom`).
    public var referenceZoom: Double = GraphicScale.defaultReference

    public static let empty = LzScene(
        target: nil, boundary: [], drawn: [], slope: nil, draft: [], heldCorner: nil, boundaryShown: true)

    public var isEmpty: Bool {
        target == nil && boundary.isEmpty && drawn.isEmpty && slope == nil && draft.isEmpty && aircraft.isEmpty && pzMarkers.isEmpty
            && sectors.isEmpty && goArounds.isEmpty && doghouses.isEmpty && units.isEmpty && backstops.isEmpty && backstopDraft.isEmpty
            && measure == nil
    }

    public var boundaryCornersShown: Bool { handles && boundaryShown || heldCorner?.drawn == false }

    /// Where the selection's halo sits: the held graphic's place. A backstop and the measurement line show their handles instead.
    public var selectedAt: LatLon? {
        if let a = aircraft.first(where: \.selected) { return a.at }
        if let p = pzMarkers.first(where: \.selected) { return p.anchor }
        if let g = goArounds.first(where: \.selected) { return g.at }
        if let d = doghouses.first(where: \.selected) { return d.at }
        if let u = units.first(where: \.selected) { return u.at }
        guard let s = sectors.first(where: \.selected), !s.ring.isEmpty else { return nil }
        let n = Double(s.ring.count)
        return LatLon(lat: s.ring.map(\.lat).reduce(0, +) / n, lon: s.ring.map(\.lon).reduce(0, +) / n)
    }

    // MARK: Made from a diagram

    /// The scene of `diagram`: what each placed aircraft is by `profiles` and `active`, the graphic held, a boundary being drawn.
    public static func of(
        _ diagram: Diagram?, slope: SlopeImage? = nil, profiles: [AircraftProfile] = [], active: AircraftProfile = .fallback,
        selected: GraphicRef? = nil, draft: [LatLon] = [], heldCorner: BoundaryCornerRef? = nil, backstopDraft: [LatLon] = []
    ) -> LzScene {
        guard let diagram else { return .empty }
        var scene = LzScene(
            target: diagram.target.map { LatLon(lat: $0.lat, lon: $0.lon) }, boundary: DiagramGeometry.boundary(diagram),
            drawn: DiagramGeometry.drawn(diagram), slope: slope, draft: draft, heldCorner: heldCorner,
            boundaryShown: diagram.view.showLZOutline)
        scene.referenceZoom = GraphicScale.referenceZoom(diagram.analysis.detectedLZ)
        scene.backstopDraft = backstopDraft
        // The web draws the line wherever the analysis has a boundary (`detectedLZ &&`).
        if Js.truthy(diagram.analysis.detectedLZ), let line = LzMeasure.line(diagram.graphics.measurements, diagram.analysis.detectedLZ) {
            scene.measure = SceneMeasure(line: line, selected: selected == LzHitTest.measureRef)
        }
        let g = diagram.graphics
        let placed = g.helicopters.compactMap { saved in PlanningGraphics.Aircraft.of(saved).map { (saved, $0) } }
        let resolve = { (a: PlanningGraphics.Aircraft) in AircraftLookup.profileForAsset(a.profileRef, profiles, active) }
        var violating = Set<String>()
        for i in placed.indices {
            for j in placed.indices where j > i {
                let a = placed[i].1
                let b = placed[j].1
                let pa = resolve(a)
                let pb = resolve(b)
                let edge = PlanningGraphics.rotorEdge(a.at, b.at, AircraftGeometry.rotorRadiusFt(pa), AircraftGeometry.rotorRadiusFt(pb))
                let tooClose = edge.edgeDistFt < AircraftGeometry.pairSeparation(pa, pb).requiredClearanceFt
                scene.separations.append(SceneSeparation(from: edge.start, to: edge.end, gapFt: edge.edgeDistFt, violating: tooClose))
                if tooClose {
                    violating.insert(DiagramOps.idText(a.id))
                    violating.insert(DiagramOps.idText(b.id))
                }
            }
        }
        scene.aircraft = placed.map { saved, a in
            let profile = resolve(a)
            let key = DiagramOps.idText(a.id)
            let ref = GraphicRef(collection: "helicopters", key: key)
            return SceneAircraft(
                ref: ref, at: a.at, rotationDeg: number(saved["rotation"]) ?? 0, diameterM: profile.rotorDiameterM,
                clearanceM: profile.rotorTipClearanceM, iconKey: profile.iconKey, designation: profile.designation,
                violating: violating.contains(key), selected: ref == selected, name: saved.objectValue.flatMap(AircraftName.of))
        }
        scene.pzMarkers = g.pzMarkers.compactMap { saved in
            guard let lat = number(saved["lat"]), let lon = number(saved["lon"]) else { return nil }
            // The web draws a marker with no tip 0.001 degrees west of its anchor.
            let tip = LatLon(lat: number(saved["tipLat"]) ?? lat, lon: number(saved["tipLon"]) ?? (lon - 0.001))
            let ref = GraphicRef(collection: "pzMarkers", key: DiagramOps.idText(saved["id"]))
            return ScenePz(ref: ref, anchor: LatLon(lat: lat, lon: lon), tip: tip, selected: ref == selected)
        }
        scene.sectors = g.sectorsOfFire.compactMap { saved in
            let points = (saved["points"]?.arrayValue ?? JSONArray()).compactMap { p -> LatLon? in
                guard let lat = number(p["lat"]), let lng = number(p["lng"]) else { return nil }
                return LatLon(lat: lat, lon: lng)
            }
            guard points.count >= 3 else { return nil }
            let ref = GraphicRef(collection: "sectorsOfFire", key: DiagramOps.idText(saved["id"]))
            return SceneSector(ref: ref, ring: points, selected: ref == selected)
        }
        scene.goArounds = g.goArounds.compactMap { saved in
            guard let lat = number(saved["lat"]), let lon = number(saved["lon"]) else { return nil }
            let ref = GraphicRef(collection: "goArounds", key: DiagramOps.idText(saved["id"]))
            return SceneGoAround(
                ref: ref, at: LatLon(lat: lat, lon: lon), rotationDeg: number(saved["rotation"]) ?? 0,
                direction: saved["direction"]?.stringValue, selected: ref == selected)
        }
        scene.doghouses = g.doghouses.compactMap { saved in
            guard let o = saved.objectValue, let lat = number(o["lat"]), let lon = number(o["lon"]) else { return nil }
            let ref = GraphicRef(collection: "doghouses", key: DiagramOps.idText(o["id"]))
            let rotation = Doghouses.rotation(o)
            let shown = Doghouses.display(o, rotation)
            return SceneDoghouse(
                ref: ref, at: LatLon(lat: lat, lon: lon), rotationDeg: rotation, label: shown.id ?? "", heading: shown.heading,
                minutes: shown.minutes, seconds: shown.seconds, distanceKm: shown.distanceText, airspeedKts: shown.airspeedText,
                selected: ref == selected)
        }
        scene.units = g.units.compactMap { saved in
            guard let lat = number(saved["lat"]), let lon = number(saved["lon"]) else { return nil }
            let ref = GraphicRef(collection: "units", key: DiagramOps.idText(saved["id"]))
            let sidc = saved["sidc"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            return SceneUnit(
                ref: ref, at: LatLon(lat: lat, lon: lon), sidc: sidc, uniqueDesignation: text(saved["uniqueDesignation"]),
                higherFormation: text(saved["higherFormation"]), selected: ref == selected)
        }
        let targetTree: JSONTree? = diagram.target.map { .array([.number($0.lat), .number($0.lon)]) }
        scene.backstops = (g.backstops ?? []).compactMap { saved in
            guard let arrow = Backstops.arrow(saved, target: targetTree) else { return nil }
            let ref = GraphicRef(collection: "backstops", key: DiagramOps.idText(saved["id"]))
            return SceneBackstop(
                ref: ref, line: Backstops.points(saved), tail: arrow.tail, tip: arrow.tip, label: Backstops.reading(arrow)?.text,
                selected: ref == selected)
        }
        return scene
    }

    // MARK: GeoJSON for the map

    /// The vector part as GeoJSON, `[longitude, latitude]`, a polygon's ring closed, each feature with its `role`.
    public func geoJson() -> String {
        var features: [JSONTree] = []
        if boundary.count >= 3 && boundaryShown { features.append(Self.feature(["role": .string("boundary")], Self.polygon(boundary))) }
        if drawn.count >= 3 {
            features.append(Self.feature(["role": .string("drawn")], Self.polygon(drawn)))
        } else if drawn.count == 2 {
            features.append(Self.feature(["role": .string("drawn")], Self.line(drawn)))
        }
        if boundary.count >= 3 && boundaryCornersShown {
            for (i, p) in boundary.enumerated() {
                features.append(
                    Self.feature(
                        ["role": .string("corner"), "held": .bool(heldCorner == BoundaryCornerRef(drawn: false, index: i))], Self.point(p)))
            }
        }
        if drawn.count >= 3 {
            for (i, p) in drawn.enumerated() {
                features.append(
                    Self.feature(
                        ["role": .string("corner"), "held": .bool(heldCorner == BoundaryCornerRef(drawn: true, index: i))], Self.point(p)))
            }
        }
        if draft.count >= 2 { features.append(Self.feature(["role": .string("drawn")], Self.line(draft))) }
        for p in draft { features.append(Self.feature(["role": .string("vertex")], Self.point(p))) }
        for s in sectors {
            features.append(Self.feature(["role": .string("sector"), "selected": .bool(s.selected)], Self.polygon(s.ring)))
        }
        for a in aircraft where a.selected {
            features.append(
                Self.feature(["role": .string("ring")], Self.polygon(Array(Self.circle(a.at, a.diameterM / 2 + a.clearanceM).dropLast()))))
        }
        for s in separations {
            features.append(Self.feature(["role": .string("sep"), "violating": .bool(s.violating)], Self.line([s.from, s.to])))
        }
        for pz in pzMarkers {
            features.append(Self.feature(["role": .string("pz"), "selected": .bool(pz.selected)], Self.line([pz.anchor, pz.tip])))
        }
        for b in backstops where b.line.count >= 2 {
            features.append(Self.feature(["role": .string("backstop"), "selected": .bool(b.selected)], Self.line(b.line)))
        }
        if backstopDraft.count >= 2 { features.append(Self.feature(["role": .string("backstop")], Self.line(backstopDraft))) }
        for p in backstopDraft { features.append(Self.feature(["role": .string("backstop-vertex")], Self.point(p))) }
        if let m = measure {
            features.append(Self.feature(["role": .string("measure")], Self.line([m.line.corner, m.line.lengthTip])))
            features.append(Self.feature(["role": .string("measure")], Self.line([m.line.corner, m.line.widthTip])))
        }
        if let target { features.append(Self.feature(["role": .string("target")], Self.point(target))) }
        return Self.collection(features)
    }

    static func feature(_ properties: KeyValuePairs<String, JSONTree>, _ geometry: JSONTree) -> JSONTree {
        .object(["type": .string("Feature"), "properties": .object(properties), "geometry": geometry])
    }

    static func collection(_ features: [JSONTree]) -> String {
        JSONTree.object(["type": .string("FeatureCollection"), "features": .array(features)]).serialized
    }

    static func position(_ p: LatLon) -> JSONTree { .array([.number(p.lon), .number(p.lat)]) }
    static func point(_ p: LatLon) -> JSONTree { .object(["type": .string("Point"), "coordinates": position(p)]) }
    static func line(_ points: [LatLon]) -> JSONTree {
        .object(["type": .string("LineString"), "coordinates": .array(points.map(position))])
    }
    static func polygon(_ points: [LatLon]) -> JSONTree {
        .object(["type": .string("Polygon"), "coordinates": .array([.array((points + [points[0]]).map(position))])])
    }

    static func number(_ value: JSONTree?) -> Double? {
        if case .number(let n)? = value, n.value.isFinite { return n.value }
        return nil
    }

    static func text(_ value: JSONTree?) -> String {
        switch value {
        case .string(let s)?: s
        case .number(let n)?: n.text
        case .bool(let b)?: b ? "true" : "false"
        default: ""
        }
    }

    /// A circle of `radiusM` round `center` as a closed ring on the map's own sphere (radius 6,378,137 m).
    public static func circle(_ center: LatLon, _ radiusM: Double, steps: Int = 48) -> [LatLon] {
        let r = 6_378_137.0
        let dLat = radiusM / r
        let dLon = radiusM / (r * cos(center.lat * .pi / 180))
        let ring = (0..<steps).map { i in
            let angle = 2 * Double.pi * Double(i) / Double(steps)
            return LatLon(lat: center.lat + dLat * cos(angle) * 180 / .pi, lon: center.lon + dLon * sin(angle) * 180 / .pi)
        }
        return ring + [ring[0]]
    }

    /// The bearing from one point to another, degrees clockwise from north, for an arrow's head.
    public static func bearing(_ from: LatLon, _ to: LatLon) -> Double {
        let dLon = (to.lon - from.lon) * .pi / 180
        let lat1 = from.lat * .pi / 180
        let lat2 = to.lat * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Points on the screen per metre on the ground at `lat` and MapLibre's `zoom` (512-point tiles).
    public static func pointsPerMetre(lat: Double, zoom: Double) -> Double {
        pow(2, zoom) / (78_271.516964 * cos(lat * .pi / 180))
    }
}

/// What a tap or a press on the map is on (Android's `GraphicHitTest` and `CornerHitTest`): anything with a point within a finger's
/// reach of it (an aircraft anywhere on its rotor disc), the nearest winning; a sector only when nothing with a point was.
public enum LzHitTest {
    /// A finger's reach, in points.
    public static let reach: Double = 24

    public static func graphic(_ scene: LzScene, at tap: ScreenPoint, zoom: Double, project: (LatLon) -> ScreenPoint?) -> GraphicRef? {
        var best: (GraphicRef, Double)?
        func consider(_ ref: GraphicRef, _ at: LatLon, radius: Double = reach) {
            guard let p = project(at) else { return }
            let d = hypot(p.x - tap.x, p.y - tap.y)
            if d <= radius, d < (best?.1 ?? .infinity) { best = (ref, d) }
        }
        for a in scene.aircraft {
            consider(a.ref, a.at, radius: max(reach, a.diameterM / 2 * LzScene.pointsPerMetre(lat: a.at.lat, zoom: zoom)))
        }
        for p in scene.pzMarkers {
            consider(p.ref, p.anchor)
            consider(p.ref, p.tip)
        }
        for g in scene.goArounds { consider(g.ref, g.at) }
        for d in scene.doghouses { consider(d.ref, d.at, radius: reach * 1.5) }
        for u in scene.units { consider(u.ref, u.at) }
        for b in scene.backstops {
            consider(b.ref, b.tail)
            consider(b.ref, b.tip)
        }
        if let m = scene.measure {
            for part in LzMeasure.Part.allCases { consider(measureRef, LzMeasure.position(m.line, part)) }
        }
        if let best { return best.0 }
        // Then along a line: a backstop's arrow, the measurement's sides, a backstop's sketched line.
        var nearest: (GraphicRef, Double)?
        func along(_ ref: GraphicRef, _ points: [LatLon]) {
            let screen = points.compactMap(project)
            guard screen.count == points.count, screen.count >= 2 else { return }
            for (a, b) in zip(screen, screen.dropFirst()) {
                let d = distance(tap, a, b)
                if d <= reach, d < (nearest?.1 ?? .infinity) { nearest = (ref, d) }
            }
        }
        for b in scene.backstops { along(b.ref, [b.tail, b.tip]) }
        if let m = scene.measure {
            along(measureRef, [m.line.corner, m.line.lengthTip])
            along(measureRef, [m.line.corner, m.line.widthTip])
        }
        for b in scene.backstops { along(b.ref, b.line) }
        if let nearest { return nearest.0 }
        for s in scene.sectors {
            let ring = s.ring.compactMap(project)
            if ring.count == s.ring.count, contains(ring, tap) { return s.ref }
        }
        return nil
    }

    /// The measurement line as a thing to hold: one per LZ/PZ, by its fixed id.
    public static let measureRef = GraphicRef(collection: "measurements", key: LzMeasure.id)

    /// What a long press at `tap` picks up: a PZ marker's tip, a backstop's head, a part of the measurement line, then a graphic
    /// whole (a backstop by its arrow). Nil for nothing there; the measurement's sides are held by a tap, not picked up.
    public static func press(_ scene: LzScene, at tap: ScreenPoint, zoom: Double, project: (LatLon) -> ScreenPoint?) -> PressTarget? {
        func near(_ at: LatLon) -> Double? {
            guard let p = project(at) else { return nil }
            let d = hypot(p.x - tap.x, p.y - tap.y)
            return d <= reach ? d : nil
        }
        func nearest<T>(_ items: [(T, LatLon)]) -> T? {
            items.compactMap { item in near(item.1).map { (item.0, $0) } }.min { $0.1 < $1.1 }?.0
        }
        if let pz = nearest(scene.pzMarkers.map { ($0.ref, $0.tip) }) { return .pzTip(pz) }
        if let head = nearest(scene.backstops.map { ($0.ref, $0.tip) }) { return .backstopTip(head) }
        if let m = scene.measure, let part = nearest(LzMeasure.Part.allCases.map { ($0, LzMeasure.position(m.line, $0)) }) {
            return .measure(part)
        }
        guard let ref = graphic(scene, at: tap, zoom: zoom, project: project) else { return nil }
        if ref == measureRef { return nil }
        return ref.collection == "backstops" ? .backstopArrow(ref) : .graphic(ref)
    }

    /// How far `p` is from the segment `a`–`b`, in points.
    static func distance(_ p: ScreenPoint, _ a: ScreenPoint, _ b: ScreenPoint) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length2 = dx * dx + dy * dy
        let t = length2 == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// The corner of a boundary under the tap, if one is drawn there: the drawn boundary's first, then the analysis one's.
    public static func corner(_ scene: LzScene, at tap: ScreenPoint, project: (LatLon) -> ScreenPoint?) -> BoundaryCornerRef? {
        var best: (BoundaryCornerRef, Double)?
        func consider(_ list: [LatLon], drawn: Bool) {
            for (i, p) in list.enumerated() {
                guard let s = project(p) else { continue }
                let d = hypot(s.x - tap.x, s.y - tap.y)
                if d <= reach, d < (best?.1 ?? .infinity) { best = (BoundaryCornerRef(drawn: drawn, index: i), d) }
            }
        }
        if scene.drawn.count >= 3 { consider(scene.drawn, drawn: true) }
        if scene.boundary.count >= 3 && scene.boundaryCornersShown { consider(scene.boundary, drawn: false) }
        return best?.0
    }

    static func contains(_ ring: [ScreenPoint], _ p: ScreenPoint) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in ring.indices {
            let a = ring[i]
            let b = ring[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
}

/// What the map draws of the open LZ/PZ, and how the person likes the slope map: shown or not, and its opacity (a percentage).
public struct LzMapContent: Equatable, Sendable {
    public var scene: LzScene
    public var slopeShown: Bool
    public var slopeOpacity: Int
    public init(scene: LzScene = .empty, slopeShown: Bool = true, slopeOpacity: Int = 55) {
        self.scene = scene
        self.slopeShown = slopeShown
        self.slopeOpacity = slopeOpacity
    }
}

/// A tap or a press on the map: where on the ground and on the screen, the map's zoom (MapLibre's), and how to project another place
/// onto the screen as the map is drawn now, so what is under the finger can be worked out.
@MainActor
public struct MapTap {
    public let at: LatLon
    public let point: ScreenPoint
    public let zoom: Double
    public let project: (LatLon) -> ScreenPoint?
    public init(at: LatLon, point: ScreenPoint, zoom: Double, project: @escaping (LatLon) -> ScreenPoint?) {
        self.at = at
        self.point = point
        self.zoom = zoom
        self.project = project
    }
}

/// Who the map asks about a tap, a press and a drag before it does anything of its own: the LZ/PZ's graphics take a tap on them, and
/// a press on one picks it up. Answering false leaves it to the map (a tap is the frame's, a press opens the map's menu).
@MainActor
public protocol MapInteraction: AnyObject {
    func mapTapped(_ tap: MapTap) -> Bool
    func mapPressed(_ tap: MapTap) -> Bool
    func mapDragged(_ tap: MapTap)
    func mapDragEnded()
    /// Whether Apple Pencil draws now (a boundary is being drawn), and a point it drew.
    var takesPencil: Bool { get }
    func mapPencil(_ tap: MapTap)
    /// Whether every tap is a drawing's now (a boundary's corner, a backstop's point, a tool's graphic): each lands at once, and two
    /// quick ones are two, not MapLibre's double-tap zoom.
    var takesTaps: Bool { get }
}
