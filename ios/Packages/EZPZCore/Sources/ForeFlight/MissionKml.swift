import CoreGeo
import CoreJS
import CoreModel
import CorePlanning
import Foundation

/// A KML file of the mission's, and what could not be written in it (a ring that is not simple).
public struct KmlFile: Equatable, Sendable {
    public let text: String
    public let skipped: [String]
    /// For the grid, the zones it names (`MGRS 16S 17S`), what its file is called.
    public let name: String?

    public init(text: String, skipped: [String], name: String? = nil) {
        self.text = text
        self.skipped = skipped
        self.name = name
    }
}

/// Reading the mission's JSON as the web's `missionKml.js` reads it: loosely, as JavaScript would.
enum Loose {
    /// `typeof v === "number" ? v : NaN`.
    static func num(_ v: JSONTree?) -> Double { v?.numberValue?.value ?? .nan }

    /// `typeof v === "string" ? v.trim() : ""`.
    static func text(_ v: JSONTree?) -> String { v?.stringValue.map(Js.trim) ?? "" }

    static func list(_ v: JSONTree?) -> [JSONTree] { v?.arrayValue?.elements ?? [] }

    /// A place from `{lat, lon}`, `{lat, lng}` or `[lat, lon]`, or nil.
    static func place(_ p: JSONTree?) -> LatLon? {
        let lat: Double
        let lon: Double
        switch p {
        case .array(let a)?:
            lat = num(a[safe: 0])
            lon = num(a[safe: 1])
        case .object(let o)?:
            lat = num(o["lat"])
            // `p.lon ?? p.lng`: the second only where the first is missing or null.
            let first = o["lon"]
            lon = num(first == nil || first?.isNull == true ? o["lng"] : first)
        default:
            return nil
        }
        return lat.isFinite && lon.isFinite ? LatLon(lat: lat, lon: lon) : nil
    }

    static func places(_ v: JSONTree?) -> [LatLon] { list(v).compactMap(place) }
}

/// The mission's layers for ForeFlight: the web's `missionKml.js` (docs/IOS_PLAN.md §3.2 to 3.4), each a KML file, held byte for byte
/// to contracts/fixtures/foreflight/pack.json.
public enum MissionKml {
    static let colors = (
        boundary: "#f97316", target: "#ef4444", rotor: "#64f338", pz: "#3b82f6", sector: "#ef4444", goAround: "#facc15",
        doghouse: "#ffffff", unit: "#2563eb", backstop: "#dc2626", casing: "#ffffff", flot: "#2563eb", phaseLine: "#0b0f14",
        grid: "#000000"
    )

    /// The UH-60L's rotor, for an aircraft naming an airframe the mission does not know.
    public static let defaultRotorM = 16.357

    // MARK: Routes

    private static func drawable(_ set: JSONTree) -> [JSONTree] {
        Loose.list(set["routes"]).filter { Loose.places($0["points"]).count >= 2 }
    }

    /// One Folder per route set, and in it one per route: its line through every point in its colour, its named points labelled.
    public static func routes(_ title: String, _ routeSets: JSONTree?) -> KmlFile {
        var folders: [String] = []
        for set in Loose.list(routeSets) {
            let routes = drawable(set)
            if routes.isEmpty { continue }
            let inner = routes.enumerated().map { r, route in
                let name = Loose.text(route["name"]).nonEmpty ?? "ROUTE \(r + 1)"
                let color = Kml.color(route["color"]?.stringValue, 1)
                let points = Loose.list(route["points"]).filter { Loose.place($0) != nil }
                var marks = [Kml.line(name, [points.compactMap(Loose.place)], color: color, width: 3, labelled: true)]
                for (i, p) in points.enumerated() where p["kind"]?.stringValue == "amps" {
                    marks.append(
                        Kml.point(
                            Loose.text(p["name"]).nonEmpty ?? "WP\(i + 1)", Loose.place(p)!, color: color, text: Loose.text(p["ptType"])))
                }
                return Kml.folder(name, marks)
            }
            folders.append(Kml.folder(Loose.text(set["name"]).nonEmpty ?? "ROUTES", inner))
        }
        return KmlFile(text: Kml.document(title, folders), skipped: [])
    }

    // MARK: LZ/PZs

    /// The boundary an LZ/PZ was analysed for, else one drawn by hand.
    public static func boundary(_ diagram: JSONTree) -> [LatLon] {
        let analysed = Loose.places(diagram["analysis"]?["detectedLZ"])
        return analysed.count >= 3 ? analysed : Loose.places(diagram["analysis"]?["customLZ"])
    }

    private static func lzFolder(_ diagram: JSONTree, _ i: Int, _ rotors: JSONTree?, _ skipped: inout [String]) -> String {
        let name = Loose.text(diagram["name"]).nonEmpty ?? "LZ/PZ \(i + 1)"
        let graphics = diagram["graphics"]
        var marks: [String] = []
        let target = Loose.place(diagram["target"])

        let ring = boundary(diagram)
        if ring.count >= 3 {
            if SimpleRing.isSimple(ring) {
                marks.append(
                    Kml.polygon("\(name) boundary", ring, line: Kml.color(colors.boundary, 1), fill: Kml.color(colors.boundary, 0.2)))
            } else {
                skipped.append("\(name): its boundary crosses itself")
            }
        }
        if let target {
            marks.append(
                Kml.point(name, target, color: Kml.color(colors.target, 1), scale: 1.2, text: Loose.text(diagram["target"]?["mgrs"])))
        }
        for (n, helo) in Loose.list(graphics?["helicopters"]).enumerated() {
            guard let at = Loose.place(helo) else { continue }
            // `rotors?.[helo.profileId]`: the slug as JavaScript turns a key into text.
            let diameter = Loose.num(Js.prop(rotors, Js.text(helo["profileId"])))
            let radius = (diameter.isFinite && diameter > 0 ? diameter : defaultRotorM) / 2
            marks.append(
                Kml.line(
                    Loose.text(helo["label"]).nonEmpty ?? "Aircraft \(n + 1)", [Kml.circle(at, radius: radius)],
                    color: Kml.color(colors.rotor, 1),
                    text: Loose.text(helo["profileId"])))
        }
        for pz in Loose.list(graphics?["pzMarkers"]) {
            let at = Loose.place(pz)
            let tip = Loose.place(.object(["lat": pz["tipLat"] ?? .null, "lon": pz["tipLon"] ?? .null]))
            if let at, let tip, let lines = Kml.arrow(at, tip) {
                marks.append(Kml.line("PZ marker", lines, color: Kml.color(colors.pz, 1), width: 3))
            }
        }
        for (n, sector) in Loose.list(graphics?["sectorsOfFire"]).enumerated() {
            let ring = Loose.places(sector["points"])
            if ring.count < 3 { continue }
            let label = "Sector of fire \(n + 1)"
            if !SimpleRing.isSimple(ring) {
                skipped.append("\(name): \(label) crosses itself")
                continue
            }
            let color = Js.truthy(sector["color"]) ? Js.text(sector["color"]) : colors.sector
            marks.append(Kml.polygon(label, ring, line: Kml.color(color, 1), fill: Kml.color(color, 0.25)))
        }
        for ga in Loose.list(graphics?["goArounds"]) {
            guard let at = Loose.place(ga) else { continue }
            let side = ga["direction"]?.stringValue == "right" ? "right" : "left"
            marks.append(Kml.point("Go-around \(side)", at, color: Kml.color(colors.goAround, 1)))
        }
        for dh in Loose.list(graphics?["doghouses"]) {
            guard let at = Loose.place(dh) else { continue }
            let words =
                [Loose.text(dh["id_val"]), Loose.text(dh["heading"])].filter { !$0.isEmpty }.joined(separator: " ").nonEmpty ?? "Doghouse"
            let facts = [Loose.text(dh["time"]), Loose.text(dh["dist"]), Loose.text(dh["airspeed"])].filter { !$0.isEmpty }.joined(
                separator: " · ")
            marks.append(Kml.point(words, at, color: Kml.color(colors.doghouse, 1), text: facts))
        }
        for unit in Loose.list(graphics?["units"]) {
            guard let at = Loose.place(unit) else { continue }
            marks.append(
                Kml.point(
                    Loose.text(unit["uniqueDesignation"]).nonEmpty ?? "Unit", at, color: Kml.color(colors.unit, 1),
                    text: Loose.text(unit["sidc"])))
        }
        for (n, backstop) in Loose.list(graphics?["backstops"]).enumerated() {
            let label = "Backstop \(n + 1)"
            let line = Backstops.points(backstop)
            if line.count >= 2 {
                let dashes = Kml.dashes(line)
                if !dashes.isEmpty {
                    marks.append(Kml.line(label, dashes, color: Kml.color(colors.casing, 1), width: 5))
                    marks.append(Kml.line(label, dashes, color: Kml.color(colors.backstop, 1), width: 3))
                }
            }
            let aim: JSONTree? = target.map { .array([.number($0.lat), .number($0.lon)]) }
            if let arrow = Backstops.arrow(backstop, target: aim), let lines = Kml.arrow(arrow.tail, arrow.tip),
                let reading = Backstops.reading(arrow)?.text
            {
                marks.append(Kml.line(reading, lines, color: Kml.color(colors.casing, 1), width: 5))
                marks.append(Kml.line(reading, lines, color: Kml.color(colors.backstop, 1), width: 3, labelled: true))
            }
        }
        return Kml.folder(name, marks)
    }

    /// One Folder per LZ/PZ: its boundary, target, aircraft rotor discs, PZ arrows, sectors, go-arounds, doghouses, units and backstops.
    /// `rotors` is each airframe's rotor diameter in metres, by slug.
    public static func lzs(_ title: String, _ diagrams: JSONTree?, rotors: JSONTree?) -> KmlFile {
        var skipped: [String] = []
        let folders = Loose.list(diagrams).enumerated().map { lzFolder($1, $0, rotors, &skipped) }
        return KmlFile(text: Kml.document(title, folders), skipped: skipped)
    }

    // MARK: Control measures

    /// A FLOT's scallops: half-circles a fixed size on the ground.
    public static let scallopM = 300.0

    /// The scallops along a line, on the right of the way it was drawn, or the left when flipped.
    public static func scallops(_ points: [LatLon], flipped: Bool = false, diameterM: Double = scallopM) -> [[LatLon]] {
        guard points.count >= 2 else { return [] }
        let origin = points[0]
        let local = points.map { Kml.toLocal(origin, $0) }
        var lines: [[LatLon]] = []
        for i in 1..<local.count {
            let (a, b) = (local[i - 1], local[i])
            let leg = hypot(b.x - a.x, b.y - a.y)
            guard leg > 0 else { continue }
            let (ux, uy) = ((b.x - a.x) / leg, (b.y - a.y) / leg)
            let (nx, ny) = flipped ? (-uy, ux) : (uy, -ux)
            let count = max(1, Int(Js.round(leg / diameterM)))
            let step = leg / Double(count)
            let r = step / 2
            for k in 0..<count {
                let cx = a.x + ux * (Double(k) + 0.5) * step
                let cy = a.y + uy * (Double(k) + 0.5) * step
                lines.append(
                    (0...12).map { s in
                        let t = Double.pi - Double.pi * Double(s) / 12
                        return Kml.fromLocal(origin, cx + ux * r * cos(t) + nx * r * sin(t), cy + uy * r * cos(t) + ny * r * sin(t))
                    })
            }
        }
        return lines
    }

    private static func beyond(_ end: LatLon, _ before: LatLon, _ beyondM: Double = 200) -> LatLon {
        let d = Kml.toLocal(end, before)
        let length = hypot(d.x, d.y)
        guard length > 0 else { return end }
        return Kml.fromLocal(end, -d.x / length * beyondM, -d.y / length * beyondM)
    }

    /// One Folder per set of lines: each FLOT blue with its scallops, each phase line black on white with `PL <NAME>` beyond its ends.
    public static func measures(_ title: String, _ sets: JSONTree?) -> KmlFile {
        var folders: [String] = []
        for set in Loose.list(sets) {
            var marks: [String] = []
            for flot in Loose.list(set["flots"]) {
                let line = Loose.places(flot["points"])
                if line.count < 2 { continue }
                let flipped = flot["flipped"]?.boolValue == true
                marks.append(
                    Kml.line("FLOT", [line] + scallops(line, flipped: flipped), color: Kml.color(colors.flot, 1), width: 3, labelled: true))
            }
            for pl in Loose.list(set["phaseLines"]) {
                let line = Loose.places(pl["points"])
                if line.count < 2 { continue }
                let label = PhaseLines.label(pl)
                marks.append(Kml.line(label, [line], color: Kml.color(colors.casing, 1), width: 8))
                marks.append(Kml.line(label, [line], color: Kml.color(colors.phaseLine, 1), width: 4))
                let last = line.count - 1
                marks.append(Kml.point(label, beyond(line[0], line[1]), color: Kml.color(colors.phaseLine, 1), scale: 0.6))
                marks.append(Kml.point(label, beyond(line[last], line[last - 1]), color: Kml.color(colors.phaseLine, 1), scale: 0.6))
            }
            if !marks.isEmpty { folders.append(Kml.folder(Loose.text(set["name"]).nonEmpty ?? "CONTROL MEASURES", marks)) }
        }
        return KmlFile(text: Kml.document(title, folders), skipped: [])
    }

    // MARK: MGRS grid

    public static let gridFineMaxKm = 100.0
    public static let gridMaxKm = 1000.0
    private static let sampleM = 10000.0

    public struct Box: Equatable, Sendable {
        public var south: Double
        public var west: Double
        public var north: Double
        public var east: Double

        public init(south: Double, west: Double, north: Double, east: Double) {
            self.south = south
            self.west = west
            self.north = north
            self.east = east
        }
    }

    private static func clip(_ points: [LatLon], _ box: Box) -> [[LatLon]] {
        func inside(_ p: LatLon) -> Bool { p.lat >= box.south && p.lat <= box.north && p.lon >= box.west && p.lon <= box.east }
        var runs: [[LatLon]] = []
        var run: [LatLon] = []
        for i in 1..<max(1, points.count) {
            let (a, b) = (points[i - 1], points[i])
            var t0 = 0.0
            var t1 = 1.0
            let dLat = b.lat - a.lat
            let dLon = b.lon - a.lon
            let edges = [(-dLon, a.lon - box.west), (dLon, box.east - a.lon), (-dLat, a.lat - box.south), (dLat, box.north - a.lat)]
            var out = false
            for (p, q) in edges {
                if p == 0 {
                    if q < 0 { out = true }
                } else {
                    let r = q / p
                    if p < 0 { t0 = max(t0, r) } else { t1 = min(t1, r) }
                }
            }
            if out || t0 > t1 {
                if run.count >= 2 { runs.append(run) }
                run = []
                continue
            }
            let start = t0 == 0 ? a : LatLon(lat: a.lat + dLat * t0, lon: a.lon + dLon * t0)
            let end = t1 == 1 ? b : LatLon(lat: a.lat + dLat * t1, lon: a.lon + dLon * t1)
            if run.isEmpty { run.append(start) }
            run.append(end)
            if t1 < 1 || !inside(b) {
                if run.count >= 2 { runs.append(run) }
                run = []
            }
        }
        if run.count >= 2 { runs.append(run) }
        return runs
    }

    private static func range(_ from: Double, _ to: Double, _ step: Double) -> [Double] {
        var out: [Double] = []
        var v = (from / step).rounded(.up) * step
        while v <= to {
            out.append(v)
            v += step
        }
        return out
    }

    private static func samples(_ from: Double, _ to: Double) -> [Double] {
        [from] + range(from, to, sampleM).filter { $0 > from && $0 < to } + [to]
    }

    private struct GridLine {
        let points: [LatLon]
        let label: String
        let major: Bool
    }

    private static func zoneGrid(_ zone: Int, _ part: Box, _ spacing: Double) -> [GridLine] {
        let southern = !(part.south >= 0)
        let midLon = (part.west + part.east) / 2
        let midLat = (part.south + part.north) / 2
        let corners = [
            (part.south, part.west), (part.south, part.east), (part.north, part.west), (part.north, part.east), (part.south, midLon),
            (part.north, midLon), (midLat, part.west), (midLat, part.east),
        ].map { MgrsConverter.toUtmInZone($0.0, $0.1, zone) }
        if corners.contains(where: { $0 == nil }) { return [] }
        let utm = corners.compactMap { $0 }
        let eMin = utm.map(\.easting).min()!
        let eMax = utm.map(\.easting).max()!
        let nMin = utm.map(\.northing).min()!
        let nMax = utm.map(\.northing).max()!
        func at(_ e: Double, _ n: Double) -> LatLon? { MgrsConverter.fromUtm(zone, southern: southern, easting: e, northing: n) }
        func digits(_ v: Double) -> String {
            let km = (v / 1000).rounded(.down)
            if spacing == 10000 { return JsNumber.toText(((km / 10).rounded(.down)).truncatingRemainder(dividingBy: 10)) }
            let text = JsNumber.toText(km.truncatingRemainder(dividingBy: 100))
            return text.count < 2 ? "0" + text : text
        }
        var lines: [GridLine] = []
        for e in range(eMin, eMax, spacing) {
            let points = samples(nMin, nMax).compactMap { at(e, $0) }
            for run in clip(points, part) {
                lines.append(GridLine(points: run, label: digits(e), major: e.truncatingRemainder(dividingBy: 10000) == 0))
            }
        }
        for n in range(nMin, nMax, spacing) {
            let points = samples(eMin, eMax).compactMap { at($0, n) }
            for run in clip(points, part) {
                lines.append(GridLine(points: run, label: digits(n), major: n.truncatingRemainder(dividingBy: 10000) == 0))
            }
        }
        return lines
    }

    /// MGRS grid lines over a box: 1 km apart over a box up to `gridFineMaxKm` either way, else 10 km, and none past `gridMaxKm`. In each
    /// standard zone (Norway's and Svalbard's exceptions are not drawn), each line labelled with its principal digits at its first end.
    /// Nil for no grid.
    public static func grid(_ title: String?, _ box: Box?) -> KmlFile? {
        guard let box, [box.south, box.west, box.north, box.east].allSatisfy(\.isFinite) else { return nil }
        if box.south >= box.north || box.west >= box.east || box.south < -80 || box.north > 84 { return nil }
        let mid = (box.south + box.north) / 2
        let wide = (box.east - box.west) * Kml.metresPerDegree * cos(mid * Double.pi / 180) / 1000
        let high = (box.north - box.south) * Kml.metresPerDegree / 1000
        if wide > gridMaxKm || high > gridMaxKm { return nil }
        let spacing = wide <= gridFineMaxKm && high <= gridFineMaxKm ? 1000.0 : 10000.0
        var folders: [String] = []
        var names: [String] = []
        let firstZone = Int(((box.west + 180) / 6).rounded(.down)) + 1
        let lastZone = min(60, Int(((box.east + 180) / 6).rounded(.down)) + 1)
        var zone = max(1, firstZone)
        while zone <= lastZone {
            defer { zone += 1 }
            let zoneWest = Double((zone - 1) * 6 - 180)
            let west = max(box.west, zoneWest)
            let east = min(box.east, zoneWest + 6)
            if !(west < east) { continue }
            let parts = [(box.south, min(box.north, 0)), (max(box.south, 0), box.north)].filter { $0.0 < $0.1 }
            var marks: [String] = []
            for (south, north) in parts {
                for line in zoneGrid(zone, Box(south: south, west: west, north: north, east: east), spacing) {
                    let color = Kml.color(colors.grid, line.major ? 0.8 : 0.5)
                    marks.append(Kml.line(line.label, [line.points], color: color, width: line.major ? 2 : 1))
                    marks.append(Kml.point(line.label, line.points[0], color: color, scale: 0.5))
                }
            }
            if marks.isEmpty { continue }
            let zoneName = "\(zone)\(MgrsConverter.bandFor(mid))"
            names.append(zoneName)
            folders.append(Kml.folder("Zone \(zoneName)", marks))
        }
        if folders.isEmpty { return nil }
        let name = "MGRS \(names.joined(separator: " "))"
        return KmlFile(text: Kml.document(title ?? name, folders), skipped: [], name: name)
    }
}

extension String {
    /// The text, or nil when it is empty: JavaScript's `text || fallback`.
    var nonEmpty: String? { isEmpty ? nil : self }
}
