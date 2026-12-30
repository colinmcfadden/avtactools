import CoreFormats
import CoreJS
import Foundation

/// A mission overlay's arithmetic, apart from the map: the web's `feature/missionOverlay/overlayPlan.js`, held to
/// `contracts/fixtures/overlay/plan.json`. At what zoom an area is drawn, where it lies in that zoom's pixels, how many pieces and tiles
/// that is, and what it comes to on the ground.
///
/// Everything here is in device pixels, two to the point (`pixelRatio`), so a device zoom is the web map's zoom plus one, and MapLibre's
/// plus two.
public struct OverlayPlan: Equatable, Sendable {
    public enum Format: String, Sendable, CaseIterable {
        case mbtiles, geotiff

        public var fileExtension: String { self == .mbtiles ? "mbtiles" : "tif" }
        public var title: String { self == .mbtiles ? "MBTiles" : "GeoTIFF" }
    }

    /// Never satellite and never Mapbox's topo: their terms forbid putting them in a file.
    public enum Base: String, Sendable, CaseIterable {
        case none
        case usgsTopo = "usgs-topo"
    }

    public enum Limit: String, Sendable { case zoom, size, base }

    public var zoom: Double
    /// The area in the zoom's global pixels.
    public var left: Double
    public var top: Double
    public var width: Double
    public var height: Double
    public var format: Format
    public var base: Base
    public var columns: Int
    public var rows: Int
    /// The tiles of an MBTiles file at every zoom; nil for a GeoTIFF.
    public var tiles: Int?
    public var metresPerPixel: Double

    public var pieces: Int { columns * rows }

    public static let pixelRatio = 2.0
    /// Device pixels a side of each piece, and its points.
    public static let piece = 2048.0
    public static let piecePoints = piece / pixelRatio
    static let tile = 256.0
    /// Points round the area, so a symbol or label on its edge is not cut through.
    static let margin = 48.0
    static let marginPx = margin * pixelRatio
    /// Past this a pixel is under 30 cm and shows nothing more of what is planned.
    static let maxZoom = 19.0
    public static let usgsMaxZoom = 16.0
    public static let geotiffSide = 10_000.0
    static let mbtilesTiles = 64_000.0
    static let maxLevels = 8.0
    /// What the pieces are sent in, a request at a time: well under the server's 90 MB for one.
    public static let batchBytes = 24 * 1024 * 1024
    private static let earthCircumferenceM = 40_075_016.686
    private static let earthRadiusM = 6_371_008.8
    private static let maxLat = 85.0511287798

    /// Leaflet's projection at zoom 0.
    public static func project0(_ lat: Double, _ lon: Double) -> (x: Double, y: Double) {
        let s = sin(max(-maxLat, min(maxLat, lat)) * .pi / 180)
        return ((lon + 180) / 360 * 256, (0.5 - log((1 + s) / (1 - s)) / (4 * .pi)) * 256)
    }

    /// On a tenth, without a double's last digit (15.3 is never 15.299999).
    private static func tenth(_ zoom: Double) -> Double { Js.round(zoom * 10) / 10 }

    private typealias Area = (left: Double, top: Double, width: Double, height: Double)

    private static func area(_ b: OverlayBox, _ zoom: Double, _ format: Format) -> Area {
        let scale = pow(2, zoom)
        let world = tile * scale
        let nw = project0(b.north, b.west)
        let se = project0(b.south, b.east)
        let step = format == .mbtiles ? tile : 2
        func down(_ v: Double) -> Double { (v / step).rounded(.down) * step }
        func up(_ v: Double) -> Double { (v / step).rounded(.up) * step }
        let left = down(nw.x * scale - marginPx)
        let right = max(left + step, up(se.x * scale + marginPx))
        let top = max(0, down(nw.y * scale - marginPx))
        let bottom = max(top + step, min(down(world), up(se.y * scale + marginPx)))
        return (left, top, right - left, bottom - top)
    }

    private static func fits(_ a: Area, _ format: Format) -> Bool {
        format == .mbtiles ? (a.width / tile) * (a.height / tile) <= mbtilesTiles : max(a.width, a.height) <= geotiffSide
    }

    private static func finestZoom(_ b: OverlayBox, _ format: Format, _ cap: Double) -> Double {
        if format == .mbtiles {
            var zoom = cap.rounded(.down)
            while zoom > 1, !fits(area(b, zoom, format), format) { zoom -= 1 }
            return max(1, zoom)
        }
        var zoom = tenth((cap * 10 + 1e-6).rounded(.down) / 10)
        let nw = project0(b.north, b.west)
        let se = project0(b.south, b.east)
        let longest = max(se.x - nw.x, se.y - nw.y)
        if longest > 0 { zoom = min(zoom, tenth((log2((geotiffSide - 2 * marginPx) / longest) * 10).rounded(.down) / 10 + 0.2)) }
        while zoom > 1, !fits(area(b, zoom, format), format) { zoom = tenth(zoom - 0.1) }
        return max(1, zoom)
    }

    private static func pyramidTiles(_ a: Area, _ top: Double) -> Int {
        let columns = a.width / tile
        let rows = a.height / tile
        let x0 = (a.left / tile).rounded(.down)
        let y0 = (a.top / tile).rounded(.down)
        var bottom = top
        while bottom > 0, top - bottom < maxLevels, max(columns, rows) / pow(2, top - bottom) > 1 { bottom -= 1 }
        var total = 0.0
        var zoom = top
        while zoom >= bottom {
            let shift = pow(2, top - zoom)
            let across = ((x0 + columns - 1) / shift).rounded(.down) - (x0 / shift).rounded(.down) + 1
            let down = ((y0 + rows - 1) / shift).rounded(.down) - (y0 / shift).rounded(.down) + 1
            total += across * down
            zoom -= 1
        }
        return Int(total)
    }

    /// The details an overlay of `box` can be made at: `finest`, as fine as the format and the base map allow, `lighter`, a level coarser,
    /// and what held the finest back: the base map (it goes no finer), the zoom (finer shows nothing more) or the file's size.
    public static func plans(
        _ box: OverlayBox, format: Format, base: Base
    ) -> (finest: OverlayPlan, lighter: OverlayPlan?, limitedBy: Limit) {
        let cap = base == .usgsTopo ? usgsMaxZoom : maxZoom
        let finest = finestZoom(box, format, cap)
        func plan(_ zoom: Double) -> OverlayPlan {
            let a = area(box, zoom, format)
            return OverlayPlan(
                zoom: zoom, left: a.left, top: a.top, width: a.width, height: a.height, format: format, base: base,
                columns: Int((a.width / piece).rounded(.up)), rows: Int((a.height / piece).rounded(.up)),
                tiles: format == .mbtiles ? pyramidTiles(a, zoom) : nil,
                metresPerPixel: earthCircumferenceM * cos((box.north + box.south) / 2 * .pi / 180) / (tile * pow(2, zoom)))
        }
        let lighter = tenth(finest - 1)
        return (plan(finest), lighter >= 1 ? plan(lighter) : nil, finest < cap ? .size : base == .usgsTopo ? .base : .zoom)
    }

    // MARK: The words

    private static func haversine(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let rad = Double.pi / 180
        let a =
            pow(sin((lat2 - lat1) * rad / 2), 2) + cos(lat1 * rad) * cos(lat2 * rad) * pow(sin((lon2 - lon1) * rad / 2), 2)
        return 2 * earthRadiusM * asin(min(1, a.squareRoot()))
    }

    /// `24 × 18 km`
    public static func words(area b: OverlayBox) -> String {
        func km(_ v: Double) -> String { v >= 10 ? JsNumber.toText(Js.round(v)) : JsNumber.toFixed(v, v >= 1 ? 1 : 2) }
        let middle = (b.north + b.south) / 2
        return "\(km(haversine(middle, b.west, middle, b.east) / 1000)) × \(km(haversine(b.south, b.west, b.north, b.west) / 1000)) km"
    }

    /// `about 0.6 m a pixel`
    public var resolutionWords: String {
        "about \(metresPerPixel >= 10 ? JsNumber.toText(Js.round(metresPerPixel)) : JsNumber.toFixed(metresPerPixel, 1)) m a pixel"
    }

    /// The scale a pixel comes to on an iPad's screen, to two figures: `1:20,000` for 2 m a pixel.
    public var scaleWords: String {
        let denominator = metresPerPixel * 10_000
        let figures = pow(10, max(0, log10(denominator).rounded(.down) - 1))
        return "1:\(Self.commas(Int(Js.round(denominator / figures) * figures)))"
    }

    /// `9,800 × 7,400`
    public var pixelWords: String { "\(Self.commas(Int(width))) × \(Self.commas(Int(height)))" }

    /// What an MBTiles file on the USGS map comes to, and how long the server takes over it (measured 2026-11-15: about 15 KB and a
    /// sixtieth of a second a tile); nil where it cannot be said ahead.
    public var estimate: (bytes: Double, seconds: Double)? {
        guard base == .usgsTopo, let tiles else { return nil }
        return (Double(tiles) * 15 * 1024, Double(tiles) / 60)
    }

    public static func words(bytes: Double) -> String {
        let mb = bytes / (1024 * 1024)
        if mb >= 1000 { return "about \(JsNumber.toFixed(mb / 1024, 1)) GB" }
        return "about \(JsNumber.toText(mb >= 10 ? Js.round(mb / 10) * 10 : max(1, Js.round(mb)))) MB"
    }

    public static func words(seconds: Double) -> String {
        if seconds < 60 { return "under a minute" }
        let minutes = Js.round(seconds / 60)
        return minutes == 1 ? "about a minute" : "about \(JsNumber.toText(minutes)) minutes"
    }

    public static func commas(_ n: Int) -> String {
        var out = ""
        let digits = String(abs(n))
        for (i, c) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return n < 0 ? "-" + out : out
    }

    /// What ForeFlight lists the layer as, and the file's name, as the server makes it: letters, digits, spaces and `_ . ( ) -`, at most
    /// 60 characters, never empty.
    public static func layerName(_ typed: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in typed.unicodeScalars {
            let kept =
                switch s.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber,
                    .otherNumber:
                    true
                default: "_.()-".unicodeScalars.contains(s)
                }
            if kept { scalars.append(s) } else if scalars.last != " " { scalars.append(" ") }
        }
        func trimmed(_ s: Substring.UnicodeScalarView, front: Bool) -> Substring.UnicodeScalarView {
            var s = s
            while let last = s.last, last == " " || last == "." { s.removeLast() }
            if front { while let first = s.first, first == " " || first == "." { s.removeFirst() } }
            return s
        }
        let whole = trimmed(scalars[...], front: true)
        let cut = String(String.UnicodeScalarView(trimmed(whole.prefix(60), front: false)))
        return cut.isEmpty ? "MISSION OVERLAY" : cut
    }

    public static func fileName(_ typed: String, _ format: Format) -> String { "\(layerName(typed)).\(format.fileExtension)" }
}
