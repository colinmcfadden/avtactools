import CoreGeo
import CoreJS
import CoreModel
import Foundation

/// The ground an LZ card shows, the shape of the card's picture (663 by 555, the space the workbook gives it).
public struct CaptureArea: Equatable, Sendable {
    public var box: ChartBox
    /// The picture's size in points: at the standard area, about a point to the metre.
    public static let width = 663.0
    public static let height = 555.0
    /// How much of the standard area (0.0025° of latitude either side, about 550 m in all) may be asked for.
    public static let scales = [0.5, 1, 2, 4]

    public init(around target: LatLon, scale: Double = 1) {
        let dLat = 0.0025 * scale
        let dLon = dLat * (Self.width / Self.height) / cos(target.lat * (Double.pi / 180))
        box = ChartBox(target.lon - dLon, target.lat - dLat, target.lon + dLon, target.lat + dLat)
    }

    public func holds(_ at: LatLon) -> Bool { at.lat >= box.south && at.lat <= box.north && at.lon >= box.west && at.lon <= box.east }

    /// The smallest scale from the standard one up that holds every point of `boundary`, or the largest there is.
    public static func scale(around target: LatLon, holding boundary: [LatLon]) -> Double {
        scales.first { s in
            let area = CaptureArea(around: target, scale: s)
            return s >= 1 && boundary.allSatisfy(area.holds)
        } ?? scales.last!
    }
}

/// What an LZ card is drawn on (the web's `printBase.js`). **Never Mapbox's maps**: its terms allow no printed or static copy, and a card
/// is one, so where the screen shows one its public-domain twin is drawn instead (the owner, 2026-12-06): USDA's NAIP imagery for the
/// satellite, USGS's topographic map for Topo. Any other map is drawn as the screen shows it.
public struct PrintBase: Equatable, Sendable {
    /// The map under the card.
    public var style: MapBaseStyle
    /// NAIP's own image of the area, laid over `style` when it comes: sharper than the tiles, whose levels stop at 16.
    public var naip: URL?
    /// The map the card is on, in words, when it is not the screen's; `wordsWithNaip` once its image was laid.
    public var words: String?
    public var wordsWithNaip: String?

    public enum Words {
        public static let naip = "USDA NAIP imagery, from USGS The National Map"
        public static let naipTiles =
            "USDA NAIP imagery at 2 m, from USGS The National Map (NAIP's sharper image service did not answer)"
        public static let topo = "USGS topographic map, from The National Map"
        public static let noImagery = "USGS topographic map: there is no public-domain imagery here"
    }

    static let usgs = "https://basemap.nationalmap.gov/arcgis/rest/services"
    static let naipExport = "https://imagery.nationalmap.gov/arcgis/rest/services/USGSNAIPImagery/ImageServer/exportImage"
    static let naipMaxPixels = 4000.0
    /// NAIP is flown over the lower 48 alone, and USGS's imagery elsewhere is not all public domain.
    static let lower48 = ChartBox(-125, 24, -66.5, 49.6)
    /// How long the card waits for NAIP's image before it keeps the tiles.
    public static let naipWait = 20.0

    private static func tiles(_ id: String, _ service: String) -> MapBaseStyle {
        MapBaseStyle(
            id: id, label: "USGS", tiles: "\(usgs)/\(service)/MapServer/tile/{z}/{y}/{x}", attribution: "USGS The National Map",
            tileSize: 256, minZoom: 0, maxZoom: 16, needsMapboxToken: false)
    }

    public static let imagery = tiles("usgs-imagery", "USGSImageryOnly")
    public static let topo = tiles("usgs-topo", "USGSTopo")

    /// What to draw the card on where the screen shows `shown`, the picture `pixels` in size.
    public static func of(_ shown: MapBaseStyle, box: ChartBox, width: Double, height: Double) -> PrintBase {
        guard shown.needsMapboxToken else { return PrintBase(style: shown) }
        guard shown.id == "satellite" else { return PrintBase(style: topo, words: Words.topo) }
        guard box.west >= lower48.west, box.east <= lower48.east, box.south >= lower48.south, box.north <= lower48.north else {
            return PrintBase(style: topo, words: Words.noImagery)
        }
        return PrintBase(
            style: imagery, naip: naipURL(box, width: width, height: height), words: Words.naipTiles, wordsWithNaip: Words.naip)
    }

    /// NAIP's image service asked for the box, brought within its 4,000 pixels a side with the shape kept.
    static func naipURL(_ box: ChartBox, width: Double, height: Double) -> URL? {
        func mercator(_ lat: Double, _ lon: Double) -> [Double] {
            let r = 6_378_137.0
            return [r * lon * .pi / 180, r * log(tan(.pi / 4 + lat * .pi / 360))]
        }
        let fit = min(1, naipMaxPixels / max(width, height))
        func side(_ n: Double) -> String { String(Int(max(1, (n * fit).rounded()))) }
        let corners = mercator(box.south, box.west) + mercator(box.north, box.east)
        let bbox = corners.map { JsNumber.toFixed($0, 2) }.joined(separator: ",")
        return URL(
            string: "\(naipExport)?bbox=\(bbox)&bboxSR=3857&imageSR=3857&size=\(side(width)),\(side(height))&format=jpg&f=image")
    }
}
