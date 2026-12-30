import CoreJS
import CoreModel
import Foundation

/// KML for ForeFlight, as text: the web's `feature/foreflight/kml.js`, held byte for byte to contracts/fixtures/foreflight/. Every number
/// is written as JavaScript's `toFixed` writes it and every shape worked out with the same plain arithmetic (docs/IOS_PLAN.md §3.4).
public enum Kml {
    /// Metres in a degree of latitude, and of longitude at the equator: the server's `_circle_coords` figure.
    public static let metresPerDegree = 111320.0

    /// Text for a KML element, escaped as the server's `_xml_escape` escapes it.
    public static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// KML's aabbggrr from `#rrggbb` and an alpha of 0 to 1 (cut, not rounded, as the server cuts it); red for a colour it cannot read.
    public static func color(_ hex: String?, _ alpha: Double = 1) -> String {
        let text = hex ?? ""
        let digits = Array(text.unicodeScalars)
        let readable =
            digits.count == 7 && digits[0] == "#"
            && digits.dropFirst().allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) }
        let h = Array(readable ? String(text.dropFirst()).lowercased() : "ff0000")
        let a = Int((max(0, min(1, alpha)) * 255).rounded(.towardZero))
        let aa = String(a, radix: 16)
        return (aa.count < 2 ? "0" + aa : aa) + String(h[4...5]) + String(h[2...3]) + String(h[0...1])
    }

    /// `lon,lat,0` to six decimals, space-separated.
    public static func coords(_ points: [LatLon]) -> String {
        points.map { "\(JsNumber.toFixed($0.lon, 6)),\(JsNumber.toFixed($0.lat, 6)),0" }.joined(separator: " ")
    }

    /// One file: a Document with a name and its folders, one to a line.
    public static func document(_ name: String, _ folders: [String]) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            + "<kml xmlns=\"http://www.opengis.net/kml/2.2\" xmlns:gx=\"http://www.google.com/kml/ext/2.2\"><Document>"
            + "<name>\(escape(name))</name>\n" + folders.map { $0 + "\n" }.joined() + "</Document></kml>\n"
    }

    public static func folder(_ name: String, _ placemarks: [String]) -> String {
        "<Folder><name>\(escape(name))</name>\(placemarks.joined())</Folder>"
    }

    private static func lineString(_ points: [LatLon]) -> String {
        "<LineString><tessellate>1</tessellate><coordinates>\(coords(points))</coordinates></LineString>"
    }

    private static func lineStyle(_ color: String, _ width: Double, _ labelled: Bool) -> String {
        "<LineStyle><color>\(color)</color><width>\(JsNumber.toText(width))</width>"
            + (labelled ? "<gx:labelVisibility>1</gx:labelVisibility>" : "") + "</LineStyle>"
    }

    private static func description(_ text: String) -> String { text.isEmpty ? "" : "<description>\(escape(text))</description>" }

    /// A line, or several drawn as one, labelled with its name when `labelled`.
    public static func line(
        _ name: String, _ lines: [[LatLon]], color: String, width: Double = 2, labelled: Bool = false, text: String = ""
    )
        -> String
    {
        let geometry =
            lines.count == 1 ? lineString(lines[0]) : "<MultiGeometry>\(lines.map(lineString).joined())</MultiGeometry>"
        return
            "<Placemark><name>\(escape(name))</name>\(description(text))<Style>\(lineStyle(color, width, labelled))</Style>\(geometry)</Placemark>"
    }

    /// A filled polygon from an open ring (its first point is written again at the end).
    public static func polygon(_ name: String, _ ring: [LatLon], line: String, fill: String, width: Double = 2, text: String = "") -> String
    {
        "<Placemark><name>\(escape(name))</name>\(description(text))<Style>\(lineStyle(line, width, false))"
            + "<PolyStyle><color>\(fill)</color></PolyStyle></Style>"
            + "<Polygon><outerBoundaryIs><LinearRing><coordinates>\(coords(ring + [ring[0]]))</coordinates></LinearRing></outerBoundaryIs></Polygon></Placemark>"
    }

    /// A named point.
    public static func point(_ name: String, _ at: LatLon, color: String, scale: Double = 1, text: String = "") -> String {
        "<Placemark><name>\(escape(name))</name>\(description(text))<Style><IconStyle><color>\(color)</color><scale>\(JsNumber.toText(scale))</scale></IconStyle></Style>"
            + "<Point><coordinates>\(coords([at]))</coordinates></Point></Placemark>"
    }

    // MARK: Places on a flat frame of metres about an origin

    private static func cosLat(_ lat: Double) -> Double { cos(lat * Double.pi / 180) }

    /// A place in metres east (`x`) and north (`y`) of `origin`.
    public static func toLocal(_ origin: LatLon, _ p: LatLon) -> (x: Double, y: Double) {
        ((p.lon - origin.lon) * metresPerDegree * cosLat(origin.lat), (p.lat - origin.lat) * metresPerDegree)
    }

    /// The place `x` metres east and `y` north of `origin`.
    public static func fromLocal(_ origin: LatLon, _ x: Double, _ y: Double) -> LatLon {
        LatLon(lat: origin.lat + y / metresPerDegree, lon: origin.lon + x / (metresPerDegree * cosLat(origin.lat)))
    }

    /// A ring round a place, `n` + 1 points from north clockwise, the last on the first: the server's `_circle_coords`.
    public static func circle(_ at: LatLon, radius: Double, n: Int = 72) -> [LatLon] {
        (0...n).map { i in
            let th = 2 * Double.pi * Double(i) / Double(n)
            let dlat = (radius / metresPerDegree) * cos(th)
            let dlon = (radius / (metresPerDegree * cosLat(at.lat))) * sin(th)
            return LatLon(lat: at.lat + dlat, lon: at.lon + dlon)
        }
    }

    /// An arrow from `tail` to `tip`: its shaft and its head of two strokes. Nil for one with no length.
    public static func arrow(
        _ tail: LatLon, _ tip: LatLon, headM: Double = 150, headShare: Double = 0.2, angleDeg: Double = 25
    ) -> [[LatLon]]? {
        let d = toLocal(tip, tail)
        let length = hypot(d.x, d.y)
        guard length > 0 else { return nil }
        let (ux, uy) = (d.x / length, d.y / length)
        let head = min(headM, max(20, length * headShare))
        let a = angleDeg * Double.pi / 180
        func side(_ sign: Double) -> LatLon {
            fromLocal(tip, head * (ux * cos(a) - sign * uy * sin(a)), head * (sign * ux * sin(a) + uy * cos(a)))
        }
        return [[tail, tip], [side(1), tip, side(-1)]]
    }

    /// A line cut into dashes of `dashM` with gaps of `gapM`, measured along it, each a line of its own.
    public static func dashes(_ points: [LatLon], dashM: Double = 80, gapM: Double = 50) -> [[LatLon]] {
        guard points.count >= 2 else { return [] }
        let origin = points[0]
        let local = points.map { toLocal(origin, $0) }
        var dashes: [[(x: Double, y: Double)]] = []
        var current: [(x: Double, y: Double)] = []
        var along = 0.0
        var drawing = true
        for i in 1..<local.count {
            let (a, b) = (local[i - 1], local[i])
            let leg = hypot(b.x - a.x, b.y - a.y)
            guard leg > 0 else { continue }
            var at = 0.0
            if drawing && current.isEmpty { current.append(a) }
            while at < leg {
                let left = (drawing ? dashM : gapM) - along
                if at + left <= leg {
                    at += left
                    let p = (x: a.x + (b.x - a.x) * at / leg, y: a.y + (b.y - a.y) * at / leg)
                    if drawing {
                        current.append(p)
                        dashes.append(current)
                        current = []
                    } else {
                        current = [p]
                    }
                    drawing.toggle()
                    along = 0
                } else {
                    along += leg - at
                    at = leg
                    if drawing { current.append(b) }
                }
            }
        }
        if drawing && current.count >= 2 { dashes.append(current) }
        return dashes.map { $0.map { fromLocal(origin, $0.x, $0.y) } }
    }
}
