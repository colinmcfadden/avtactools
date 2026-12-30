import CoreFormats
import CoreModel
import CorePlanning
import Foundation

/// What a mission overlay draws, by where it lies (the web's `captureOverlay.js`, from the scenes rather than Leaflet's layers): the
/// routes with their doghouses, the control measures, the threats with their rings and masks, the local points and the overlays brought
/// in. **Never an LZ/PZ** (the owner, 2026-11-16), nor what is the screen's alone: the grid, what is held, a line being drawn.
public struct OverlayContent: Equatable, Sendable {
    public enum Shape: Equatable, Sendable {
        /// A symbol, a label or a doghouse, which reaches well past its place.
        case point(LatLon)
        case line([LatLon])
        /// A picture or a filled shape, everywhere in its box.
        case box(OverlayBox)
    }

    public var planned: [Shape]
    public var imported: [Shape]

    /// Device pixels a shape is drawn past its place.
    static let pointReach = 256 * OverlayPlan.pixelRatio
    static let lineReach = 64 * OverlayPlan.pixelRatio

    public init(planned: [Shape] = [], imported: [Shape] = []) {
        self.planned = planned
        self.imported = imported
    }

    public init(
        routes: RouteScene = .init(), doghouses: [RouteDoghouses.Doghouse] = [], measures: MeasuresScene = .init(),
        threats: ThreatScene = .init(), points: PointScene = .init(), overlays: OverlayScene = .init()
    ) {
        planned = routes.routes.flatMap { r in [.line(r.line)] + r.pins.filter(\.amps).map { .point($0.at) } }
        planned += doghouses.map { .point(LatLon(lat: $0.lat, lon: $0.lon)) }
        for line in measures.lines {
            // A phase line's name is written past each end, as long as it is.
            planned += [.line(line.points)] + [line.points.first, line.points.last].compactMap { $0.map(Shape.point) }
        }
        planned += threats.pins.map { .point($0.at) }
        planned += threats.rings.map { .line(ThreatScene.circle($0.at, radiusNmi: $0.rangeNmi)) }
        planned += threats.masks.map {
            .box(OverlayBox(south: $0.image.south, west: $0.image.west, north: $0.image.north, east: $0.image.east))
        }
        planned += points.pins.map { .point($0.at) }
        imported = overlays.pictures.map { .box($0.box) }
        imported += overlays.features.map { feature in
            switch feature.geometry {
            case .point(let at): .point(at)
            case .line(let line): .line(line)
            case .polygon: .box(feature.bbox)
            }
        }
    }

    /// Where everything planned lies, or nil for nothing. Overlays brought in count only when nothing else is drawn: one can cover a whole
    /// country, and the mission is what was planned.
    public var bounds: OverlayBox? { Self.bounds(planned) ?? Self.bounds(imported) }

    private static func bounds(_ shapes: [Shape]) -> OverlayBox? {
        var found: OverlayBox?
        func take(_ south: Double, _ west: Double, _ north: Double, _ east: Double) {
            guard south.isFinite, west.isFinite, north.isFinite, east.isFinite else { return }
            guard let f = found else { return found = OverlayBox(south: south, west: west, north: north, east: east) }
            found = OverlayBox(south: min(f.south, south), west: min(f.west, west), north: max(f.north, north), east: max(f.east, east))
        }
        for shape in shapes {
            switch shape {
            case .point(let p): take(p.lat, p.lon, p.lat, p.lon)
            case .line(let line): for p in line { take(p.lat, p.lon, p.lat, p.lon) }
            case .box(let b): take(b.south, b.west, b.north, b.east)
            }
        }
        return found
    }

    public struct Piece: Hashable, Sendable {
        public let column: Int
        public let row: Int

        public init(column: Int, row: Int) {
            self.column = column
            self.row = row
        }
    }

    /// The pieces of a plan with something in them, row by row: a line along its length, a picture over its box, a point round its place.
    /// A piece not drawn is not sent, and the server takes it as see-through.
    public func pieces(of plan: OverlayPlan) -> [Piece] {
        var found = Set<Piece>()
        let scale = pow(2, plan.zoom)
        let world = 256 * scale
        let side = OverlayPlan.piece
        func at(_ p: LatLon) -> (x: Double, y: Double) {
            let q = OverlayPlan.project0(p.lat, p.lon)
            return (q.x * scale, q.y * scale)
        }
        // A box in the plan's global pixels, and its copies a world east and west (an area across the antimeridian).
        func box(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
            guard x0.isFinite, y0.isFinite, x1.isFinite, y1.isFinite else { return }
            func index(_ v: Double, _ most: Int) -> Int { Int(max(-1, min(Double(most), (v / side).rounded(.down)))) }
            for shift in [-world, 0, world] {
                let c0 = max(0, index(x0 + shift - plan.left, plan.columns))
                let c1 = min(plan.columns - 1, index(x1 + shift - plan.left, plan.columns))
                let r0 = max(0, index(y0 - plan.top, plan.rows))
                let r1 = min(plan.rows - 1, index(y1 - plan.top, plan.rows))
                guard c0 <= c1, r0 <= r1 else { continue }
                for row in r0...r1 { for column in c0...c1 { found.insert(Piece(column: column, row: row)) } }
            }
        }
        func around(_ x: Double, _ y: Double, _ reach: Double) { box(x - reach, y - reach, x + reach, y + reach) }
        for shape in planned + imported {
            if found.count == plan.pieces { break }
            switch shape {
            case .point(let p):
                let q = at(p)
                around(q.x, q.y, Self.pointReach)
            case .box(let b):
                let nw = at(LatLon(lat: b.north, lon: b.west))
                let se = at(LatLon(lat: b.south, lon: b.east))
                box(nw.x - Self.lineReach, nw.y - Self.lineReach, se.x + Self.lineReach, se.y + Self.lineReach)
            case .line(let line):
                let pixels = line.map(at)
                if let only = pixels.first, pixels.count == 1 { around(only.x, only.y, Self.lineReach) }
                for (a, b) in zip(pixels, pixels.dropFirst()) {
                    // Steps of a quarter piece: every piece the line passes through, and none its bounding box only spans.
                    let length = hypot(b.x - a.x, b.y - a.y)
                    guard length.isFinite else { continue }
                    let steps = max(1, Int((length / (side / 4)).rounded(.up)))
                    for step in 0...steps {
                        let t = Double(step) / Double(steps)
                        around(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, Self.lineReach)
                    }
                }
            }
        }
        return found.sorted { ($0.row, $0.column) < ($1.row, $1.column) }
    }
}

extension OverlayPlan {
    /// MapLibre's zoom for it: tiles of 512 points, where the plan's are 256 device pixels at two to the point.
    public var mapZoom: Double { zoom - 2 }

    /// The place at a piece's middle.
    public func center(of piece: OverlayContent.Piece) -> LatLon { place(Double(piece.column) + 0.5, Double(piece.row) + 0.5) }

    /// The ground a piece covers.
    public func box(of piece: OverlayContent.Piece) -> OverlayBox {
        let nw = place(Double(piece.column), Double(piece.row))
        let se = place(Double(piece.column + 1), Double(piece.row + 1))
        return OverlayBox(south: se.lat, west: nw.lon, north: nw.lat, east: se.lon)
    }

    private func place(_ column: Double, _ row: Double) -> LatLon {
        let scale = pow(2, zoom)
        let x = (left + column * Self.piece) / scale
        let y = (top + row * Self.piece) / scale
        return LatLon(lat: atan(sinh(Double.pi * (1 - 2 * y / 256))) * 180 / .pi, lon: x / 256 * 360 - 180)
    }

    /// Where a place is on a piece, in points from its top left; the nearer of the world's copies.
    public func point(_ at: LatLon, on piece: OverlayContent.Piece) -> ScreenPoint {
        let scale = pow(2, zoom)
        let world = 256 * scale
        let p = Self.project0(at.lat, at.lon)
        var x = p.x * scale - left - Double(piece.column) * Self.piece
        let y = p.y * scale - top - Double(piece.row) * Self.piece
        let middle = Self.piece / 2
        if x - middle > world / 2 { x -= world } else if x - middle < -world / 2 { x += world }
        return ScreenPoint(x: x / Self.pixelRatio, y: y / Self.pixelRatio)
    }

    /// Where a place is in the whole area, in points from its top left.
    public func point(_ at: LatLon) -> ScreenPoint { point(at, on: .init(column: 0, row: 0)) }
}
