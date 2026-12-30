import CoreJS
import CoreModel
import Foundation
import ZIPFoundation

/// A box on the map: its south and north latitudes, its west and east longitudes.
public struct OverlayBox: Equatable, Sendable {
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

/// What a placemark draws: a point, a line (a LineString, a LinearRing, a track) or a polygon, its outer ring first and its holes
/// after.
public enum OverlayGeometry: Equatable, Sendable {
    case point(LatLon)
    case line([LatLon])
    case polygon([[LatLon]])
}

/// How a polygon is filled: KML's PolyStyle.
public struct OverlayFill: Equatable, Sendable {
    public var color: String
    public var opacity: Double
    /// `<fill>0</fill>` says none.
    public var filled: Bool
    /// `<outline>0</outline>` says none.
    public var outlined: Bool

    public init(color: String, opacity: Double, filled: Bool, outlined: Bool) {
        self.color = color
        self.opacity = opacity
        self.filled = filled
        self.outlined = outlined
    }
}

/// One thing an overlay draws, with its colours: a point's from its IconStyle, a line's and a polygon's edge from its LineStyle.
public struct OverlayFeature: Equatable, Sendable {
    /// `f<n>`, by its place in the file.
    public var id: String
    public var name: String
    /// Plain words, never HTML (`Kmz.plainDescription`).
    public var description: String
    public var geometry: OverlayGeometry
    public var bbox: OverlayBox
    /// `#rrggbb`.
    public var color: String
    public var opacity: Double
    /// The line's width in pixels; nil for a point.
    public var width: Double?
    /// A polygon's fill; nil for anything else.
    public var fill: OverlayFill?

    /// `point`, `line` or `polygon`, as the web names a feature's kind.
    public var kind: String {
        switch geometry {
        case .point: "point"
        case .line: "line"
        case .polygon: "polygon"
        }
    }
}

/// A north-up picture laid on the map over `bounds`. `bytes` are a PNG's or a JPEG's, whatever the file called them.
public struct OverlayImage: Equatable, Sendable {
    public var id: String
    public var name: String
    public var bounds: OverlayBox
    public var opacity: Double
    public var bytes: Data
    /// `image/png` or `image/jpeg`.
    public var mime: String
}

/// What a file held that is not drawn, counted so the review can say so.
public struct OverlayLeftOut: Equatable, Sendable {
    public var rotatedImages = 0
    public var remoteImages = 0
    public var badImages = 0
    public var networkLinks = 0
    public var models = 0
    public var screenOverlays = 0
    public var photoOverlays = 0
    public var unreadable = 0

    public init() {}

    public var total: Int {
        rotatedImages + remoteImages + badImages + networkLinks + models + screenOverlays + photoOverlays + unreadable
    }
}

/// What in a KMZ or a KML can be drawn.
public struct Overlay: Equatable, Sendable {
    public var name: String
    public var features: [OverlayFeature]
    public var images: [OverlayImage]
    /// Round everything drawn; nil where nothing is.
    public var bounds: OverlayBox?
    public var leftOut: OverlayLeftOut
    /// `1 point · 3 lines · 1 area`.
    public var summary: String
}

/// Reads a KMZ (or a bare KML) into what the map can draw: the web's `parseKmz.js`. A KMZ comes from whoever sent it, so it is read
/// as hostile input: the zip's inflated size is counted as it inflates (the sizes its headers claim are the attacker's), a document
/// type is refused by its text, nothing is ever fetched, and names and descriptions are only ever text.
///
/// Drawn: placemarks (Point, LineString, LinearRing, Polygon with its holes, MultiGeometry, gx:Track as a line), their Style and
/// StyleMap colours and widths, and ground overlays that are a PNG or JPEG inside the archive with a north-up LatLonBox.
///
/// Left out, and counted so the review can say so: a rotated ground overlay or a gx:LatLonQuad (the map lays an image on a north-up
/// box), anything a network link would fetch, any image outside the archive (a remote address is never loaded), icon pictures (a
/// point is drawn as a dot in its colour), models, screen and photo overlays. Altitude is ignored, as the map is flat, and so is
/// `<visibility>`: a file brought in is drawn whole.
public enum Kmz {
    public struct Limits: Sendable {
        public var fileBytes = 32 * 1024 * 1024
        public var inflatedBytes = 64 * 1024 * 1024
        public var entries = 5000
        public var features = 20000
        public var coordinates = 500_000
        public var images = 32
        public var imagePixels = 64 * 1000 * 1000
        public var depth = 64

        public init() {}

        public static let standard = Limits()
    }

    public static let tooLarge = "This file is too large to be drawn (over 32 MB)."
    public static let inflatesTooFar = "This KMZ unpacks to more than 64 MB, so it was not read."
    public static let notKml = "This is not a KML or KMZ file."
    public static let nothingToDraw = "Nothing in this file can be drawn on the map."
    public static let damaged = "This KMZ is damaged and could not be unpacked."
    public static let tooManyEntries = "This KMZ holds too many files to be read."
    public static let notXml = HostileXml.notXml
    public static let declaresDtd = HostileXml.declaresDtdWords
    static let tooMany = "This file holds more than the map can draw: at most 20,000 placemarks and 500,000 coordinates."

    static let nameLength = 200
    static let descriptionLength = 1000
    static let rawDescriptionLength = 16000

    /// The file's bytes as the person chose them. `claimedSize` is what the file system says, checked before anything is read; the
    /// bytes `load` hands back are counted again, since a size is only what something claims.
    public static func read(
        fileName: String, claimedSize: Int, limits: Limits = .standard, bytes load: () throws -> Data
    ) throws
        -> Overlay
    {
        if claimedSize > limits.fileBytes { throw FormatError(tooLarge) }
        return try read(try load(), fileName: fileName, limits: limits)
    }

    /// The KMZ or KML whose bytes are `data`. Throws a refusal in words for anything else.
    public static func read(_ data: Data, fileName: String, limits: Limits = .standard) throws(FormatError) -> Overlay {
        if data.count > limits.fileBytes { throw FormatError(tooLarge) }
        let isZip = data.count >= 2 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4B
        if !isZip { return try readDocument(HostileXml.decode(data), opened: nil, fileName: fileName, limits: limits) }
        let archive: Archive
        do {
            archive = try Archive(data: data, accessMode: .read)
        } catch {
            throw FormatError(damaged)
        }
        let zip = Zip(archive)
        if zip.names.count > limits.entries { throw FormatError(tooManyEntries) }
        guard let kmlName = mainKml(in: zip.names.filter { !zip.isDirectory($0) }), let entry = zip.entry(kmlName) else {
            throw FormatError(notKml)
        }
        var budget = limits.inflatedBytes
        let bytes = try inflate(entry, from: zip, budget: &budget, limits: limits)
        return try readDocument(
            HostileXml.decode(bytes), opened: Opened(zip: zip, kmlName: kmlName, budget: budget), fileName: fileName, limits: limits)
    }

    // MARK: The archive

    /// An archive's entries by name, as JSZip's `files` holds them: a later entry of a name takes the earlier one's place.
    struct Zip {
        let archive: Archive
        private(set) var names: [String] = []
        private var byName: [UTF16Key: Entry] = [:]

        init(_ archive: Archive) {
            self.archive = archive
            for entry in archive {
                let key = UTF16Key(entry.path)
                if byName[key] == nil { names.append(entry.path) }
                byName[key] = entry
            }
        }

        func entry(_ name: String) -> Entry? { byName[UTF16Key(name)] }
        func isDirectory(_ name: String) -> Bool { entry(name)?.type == .directory }
    }

    private struct Opened {
        let zip: Zip
        let kmlName: String
        var budget: Int
        var cache: [UTF16Key: Data] = [:]
    }

    private struct OverBudget: Error {}

    /// One entry's bytes, counted as they inflate and stopped once the archive's budget is spent: a zip's own uncompressed sizes are
    /// whatever its author wrote there. The checksum is not asked for, as JSZip does not ask.
    private static func inflate(_ entry: Entry, from zip: Zip, budget: inout Int, limits: Limits) throws(FormatError) -> Data {
        var out = Data()
        let left = budget
        do {
            _ = try zip.archive.extract(entry, skipCRC32: true) { chunk in
                if out.count + chunk.count > left { throw OverBudget() }
                out.append(chunk)
            }
        } catch is OverBudget {
            throw FormatError(inflatesTooFar)
        } catch {
            throw FormatError(damaged)
        }
        budget -= out.count
        return out
    }

    /// The KML a KMZ is about: `doc.kml` by convention, else the first at the shallowest level. `names` are its files' (not its
    /// folders').
    static func mainKml(in names: [String]) -> String? {
        let kmls = names.filter { hasSuffix($0, ".kml") }
        guard let first = kmls.first else { return nil }
        if let doc = kmls.first(where: { same($0.lowercased(), "doc.kml") }) { return doc }
        func depth(_ name: String) -> Int { name.unicodeScalars.count { $0 == "/" } + 1 }
        return kmls.reduce(first) { best, name in depth(name) < depth(best) ? name : best }
    }

    /// Whether `name` ends in `suffix` in any ASCII case (`/\.kml$/i`).
    private static func hasSuffix(_ name: String, _ suffix: String) -> Bool {
        let u = Array(name.utf16)
        let s = Array(suffix.utf16)
        guard u.count >= s.count else { return false }
        return zip(u[(u.count - s.count)...], s).allSatisfy { ($0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0) == $1 }
    }

    /// A path inside the archive with `\` as `/`, `.` dropped and `..` climbing, never above the top.
    private static func normalise(_ path: String) -> String {
        var out: [Substring] = []
        let slashed = String(String.UnicodeScalarView(path.unicodeScalars.map { $0 == "\\" ? "/" : $0 }))
        for part in slashed.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." { continue }
            if part == ".." { _ = out.popLast() } else { out.append(part) }
        }
        return out.joined(separator: "/")
    }

    private static func entryFor(_ zip: Zip, _ kmlName: String, _ href: String) -> Entry? {
        let scalars = href.unicodeScalars
        var path = String(String.UnicodeScalarView(scalars.prefix { $0 != "?" && $0 != "#" }))
        // Not percent-encoded after all: the name as it stands.
        path = path.removingPercentEncoding ?? path
        let folder: String
        if let slash = kmlName.unicodeScalars.lastIndex(of: "/") {
            folder = String(kmlName.unicodeScalars[...slash])
        } else {
            folder = ""
        }
        let candidates = [normalise(folder + path), normalise(path)]
        for candidate in candidates where !zip.isDirectory(candidate) {
            if let entry = zip.entry(candidate) { return entry }
        }
        // Windows tools write a KMZ with the case of a file's name changed.
        let wanted = Set(candidates.map { UTF16Key($0.lowercased()) })
        let found = zip.names.first { wanted.contains(UTF16Key($0.lowercased())) && !zip.isDirectory($0) }
        return found.flatMap(zip.entry)
    }

    // MARK: Images

    public struct ImageInfo: Equatable, Sendable {
        public var mime: String
        public var width: Int
        public var height: Int
    }

    /// What an image's bytes are, whatever its name says, or nil if it is not one the map will decode. A picture's header is enough
    /// to make the app allocate width × height × 4 bytes, so one past `imagePixels` is nil too.
    public static func imageInfo(_ data: Data, limits: Limits = .standard) -> ImageInfo? {
        let b = [UInt8](data)
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let isPng = b.count >= 8 && Array(b[0..<8]) == pngMagic
        let isJpeg = b.count >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF
        guard isPng || isJpeg, let (width, height) = isPng ? pngSize(b) : jpegSize(b) else { return nil }
        guard width > 0, height > 0, UInt64(width) * UInt64(height) <= UInt64(limits.imagePixels) else { return nil }
        return ImageInfo(mime: isPng ? "image/png" : "image/jpeg", width: width, height: height)
    }

    private static func pngSize(_ b: [UInt8]) -> (Int, Int)? {
        guard b.count >= 24 else { return nil }
        func read(_ at: Int) -> Int { Int(UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])) }
        return (read(16), read(20))
    }

    private static func jpegSize(_ b: [UInt8]) -> (Int, Int)? {
        var i = 2
        while i + 8 < b.count {
            if b[i] != 0xFF {
                i += 1
                continue
            }
            let marker = b[i + 1]
            if marker == 0xFF {
                i += 1
                continue
            }
            if marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC {
                return (Int(b[i + 7]) << 8 | Int(b[i + 8]), Int(b[i + 5]) << 8 | Int(b[i + 6]))
            }
            if marker == 0xD9 || marker == 0xDA { return nil }
            if (marker >= 0xD0 && marker <= 0xD7) || marker == 0x01 {
                i += 2
                continue
            }
            i += 2 + (Int(b[i + 2]) << 8 | Int(b[i + 3]))
        }
        return nil
    }

    // MARK: Styles

    private struct Color {
        var color: String
        var opacity: Double
    }

    /// The parts of a style a file stated: a field it did not state is nil, so a placemark's own style lays only what it says over
    /// the one it names (the web's object spread).
    private struct Style {
        var lineColor: Color?
        var lineWidth: Double?
        var polyColor: Color?
        var polyFill: Bool?
        var polyOutline: Bool?
        var iconColor: Color?

        func over(_ shared: Style?) -> Style {
            Style(
                lineColor: lineColor ?? shared?.lineColor, lineWidth: lineWidth ?? shared?.lineWidth,
                polyColor: polyColor ?? shared?.polyColor, polyFill: polyFill ?? shared?.polyFill,
                polyOutline: polyOutline ?? shared?.polyOutline, iconColor: iconColor ?? shared?.iconColor)
        }
    }

    /// KML colours are `aabbggrr`.
    private static func readColor(_ text: String) -> Color? {
        var scalars = Substring(Js.trim(text)).unicodeScalars
        if scalars.first == "#" { scalars = scalars.dropFirst() }
        let isHex: (Unicode.Scalar) -> Bool = { ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) }
        guard scalars.count == 8, scalars.allSatisfy(isHex) else { return nil }
        let hex = Array(String(String.UnicodeScalarView(scalars)).lowercased())
        let alpha = Int(String(hex[0..<2]), radix: 16)!
        return Color(color: "#" + String(hex[6..<8]) + String(hex[4..<6]) + String(hex[2..<4]), opacity: Double(alpha) / 255)
    }

    private static func readStyle(_ element: XmlElement) -> Style {
        var style = Style()
        if let line = element.child("LineStyle") {
            style.lineColor = readColor(line.childText("color"))
            if let width = strictNumber(line.childText("width")), width >= 0 { style.lineWidth = width }
        }
        if let poly = element.child("PolyStyle") {
            style.polyColor = readColor(poly.childText("color"))
            if same(poly.childText("fill"), "0") { style.polyFill = false }
            if same(poly.childText("outline"), "0") { style.polyOutline = false }
        }
        if let icon = element.child("IconStyle") { style.iconColor = readColor(icon.childText("color")) }
        return style
    }

    /// Every style the document names, so a placemark's `#id` finds it. Only an id in this file: never an address.
    private struct Styles {
        var styles: [UTF16Key: Style] = [:]
        var maps: [UTF16Key: (inline: Style?, target: String?)] = [:]

        init(_ root: XmlElement) {
            for element in root.descendants("Style") {
                if let id = element.attribute("id"), !id.isEmpty { styles[UTF16Key(id)] = readStyle(element) }
            }
            for element in root.descendants("StyleMap") {
                guard let id = element.attribute("id"), !id.isEmpty else { continue }
                let pairs = element.children("Pair")
                guard let pair = pairs.first(where: { same($0.childText("key"), "normal") }) ?? pairs.first else { continue }
                maps[UTF16Key(id)] = (pair.child("Style").map(readStyle), Styles.localId(pair.childText("styleUrl")))
            }
        }

        static func localId(_ url: String) -> String? {
            url.unicodeScalars.first == "#" ? String(url.unicodeScalars.dropFirst()) : nil
        }

        func style(_ url: String) -> Style? {
            guard let id = Styles.localId(url) else { return nil }
            if let style = styles[UTF16Key(id)] { return style }
            guard let map = maps[UTF16Key(id)] else { return nil }
            return map.inline ?? map.target.flatMap { styles[UTF16Key($0)] }
        }
    }

    // MARK: Text

    /// `text` cut to `length` UTF-16 units with an ellipsis, its trailing space trimmed first; never through an emoji.
    static func cut(_ text: String, _ length: Int) -> String {
        guard Js.length(text) > length else { return text }
        return trimEnd(Js.cut(text, length - 1)) + "…"
    }

    private static func trimEnd(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let last = scalars.lastIndex(where: { !Js.isSpace($0) }) else { return "" }
        return String(scalars[...last])
    }

    /// A description as plain words. Balloon text is often an HTML table; here it only ever becomes text, so what a crude strip
    /// misses is seen as characters and cannot run.
    ///
    /// The web's chain of regular expressions, step by step. JavaScript's `\s`, `\d` and `\b` are spelled out (ICU's are Unicode's),
    /// and its `/i` as both cases of each letter, since ICU's folds the long s onto `s`; the steps that would scan to the end from
    /// every `<` are walked by hand.
    public static func plainDescription(_ raw: String) -> String {
        var text = Js.cut(raw, rawDescriptionLength)
        text = replace(text, scriptOrStyle, " ")
        text = replace(text, blockEnd, "\n")
        text = replace(text, cellEnd, "  ")
        text = withoutTags(text)
        text = withEntities(text)
        text = collapsingSpaces(text)
        text = collapsingLineBreaks(text)
        return cut(Js.trim(text), descriptionLength)
    }

    /// JavaScript's `\s`, as a class inside ICU's brackets.
    private static let space = "\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF"

    /// Both cases of each ASCII letter: `[Ss][Cc]…`.
    private static func anyCase(_ word: String) -> String {
        word.map { c in c.isLetter ? "[\(c.uppercased())\(c.lowercased())]" : String(c) }.joined()
    }

    private static func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text) }

    /// `/<(script|style)\b[\s\S]*?<\/\1\s*>/gi`: the backreference matches the name in any case, so each name is its own
    /// alternative.
    private static let scriptOrStyle = pattern(
        ["script", "style"].map { "<\(anyCase($0))(?![A-Za-z0-9_])[\\s\\S]*?</\(anyCase($0))[\(space)]*>" }.joined(separator: "|"))

    /// `/<\/(p|div|tr|li|h\d)\s*>|<br\s*\/?>/gi`.
    private static let blockEnd = pattern(
        "</(\(anyCase("p"))|\(anyCase("div"))|\(anyCase("tr"))|\(anyCase("li"))|\(anyCase("h"))[0-9])[\(space)]*>|<\(anyCase("br"))[\(space)]*/?>"
    )

    /// `/<\/t[dh]\s*>/gi`.
    private static let cellEnd = pattern("</\(anyCase("t"))[DdHh][\(space)]*>")

    private static func replace(_ text: String, _ expression: NSRegularExpression, _ with: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return expression.stringByReplacingMatches(
            in: text, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: with))
    }

    /// `/<[^>]*>/g`: a `<` with no `>` after it is left, and so is every `<` after it.
    private static func withoutTags(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "<", let close = scalars[(i + 1)...].firstIndex(of: ">") {
                i = close + 1
                continue
            }
            if scalars[i] == "<" {
                out.append(contentsOf: scalars[i...])
                break
            }
            out.append(scalars[i])
            i += 1
        }
        return String(out)
    }

    private static let entities: [(String, String)] = [
        ("amp", "&"), ("lt", "<"), ("gt", ">"), ("quot", "\""), ("#39", "'"), ("apos", "'"), ("nbsp", " "),
    ]

    /// `/&(amp|lt|gt|quot|#39|apos|nbsp);/gi`, in one pass: `&amp;lt;` is `&lt;`, not `<`.
    private static func withEntities(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        outer: while i < scalars.count {
            if scalars[i] == "&" {
                for (name, value) in entities {
                    let n = Array(name.unicodeScalars)
                    let end = i + 1 + n.count
                    guard end < scalars.count, scalars[end] == ";" else { continue }
                    let matches = (0..<n.count).allSatisfy { k in
                        let c = scalars[i + 1 + k]
                        return c == n[k] || (("A"..."Z").contains(c) && Unicode.Scalar(c.value + 0x20) == n[k])
                    }
                    if matches {
                        out.append(contentsOf: value.unicodeScalars)
                        i = end + 1
                        continue outer
                    }
                }
            }
            out.append(scalars[i])
            i += 1
        }
        return String(out)
    }

    /// `/[ \t ]+/g` to one space.
    private static func collapsingSpaces(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var inRun = false
        for scalar in text.unicodeScalars {
            if scalar == " " || scalar == "\t" || scalar == "\u{A0}" {
                if !inRun { out.append(" ") }
                inRun = true
            } else {
                out.append(scalar)
                inRun = false
            }
        }
        return String(out)
    }

    /// `/\s*\n\s*/g` to one line break: a run of JavaScript's white space with a line feed in it becomes that one line feed.
    private static func collapsingLineBreaks(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var run: [Unicode.Scalar] = []
        func flush() {
            if run.contains("\n") { out.append("\n") } else { out.append(contentsOf: run) }
            run.removeAll()
        }
        for scalar in text.unicodeScalars {
            if Js.isSpace(scalar) {
                run.append(scalar)
            } else {
                flush()
                out.append(scalar)
            }
        }
        flush()
        return String(out)
    }

    // MARK: The document

    private struct GroundPending {
        var name: String
        var href: String
        var bounds: OverlayBox
        var opacity: Double
    }

    private struct Context {
        let limits: Limits
        let styles: Styles
        var features: [OverlayFeature] = []
        var grounds: [GroundPending] = []
        var leftOut = OverlayLeftOut()
        var coordinates = 0

        mutating func add(_ feature: OverlayFeature) throws(FormatError) {
            var feature = feature
            feature.id = "f\(features.count)"
            features.append(feature)
            if features.count > limits.features { throw FormatError(tooMany) }
        }

        mutating func counted(_ points: Int) throws(FormatError) {
            coordinates += points
            if coordinates > limits.coordinates { throw FormatError(tooMany) }
        }
    }

    private static func boxOf(_ points: [LatLon]) -> OverlayBox {
        var box = OverlayBox(south: points[0].lat, west: points[0].lon, north: points[0].lat, east: points[0].lon)
        for p in points {
            if p.lat < box.south { box.south = p.lat }
            if p.lat > box.north { box.north = p.lat }
            if p.lon < box.west { box.west = p.lon }
            if p.lon > box.east { box.east = p.lon }
        }
        return box
    }

    /// JavaScript's `split(/\s+/)` of text already trimmed, empty pieces dropped.
    private static func words(_ text: String) -> [String] {
        text.unicodeScalars.split(whereSeparator: Js.isSpace).map { String(String.UnicodeScalarView($0)) }
    }

    /// `lon,lat[,alt] lon,lat …`, spaces round a comma allowed. A tuple that is no place is counted and left out.
    private static func readCoordinates(_ text: String, _ ctx: inout Context) throws(FormatError) -> [LatLon] {
        // `.replace(/\s*,\s*/g, ",")`: the spaces either side of each comma go.
        var joined = String.UnicodeScalarView()
        var pending: [Unicode.Scalar] = []
        var afterComma = false
        for scalar in text.unicodeScalars {
            if scalar == "," {
                pending.removeAll()
                joined.append(",")
                afterComma = true
            } else if Js.isSpace(scalar) {
                if !afterComma { pending.append(scalar) }
            } else {
                joined.append(contentsOf: pending)
                pending.removeAll()
                afterComma = false
                joined.append(scalar)
            }
        }
        joined.append(contentsOf: pending)
        var points: [LatLon] = []
        for tuple in words(Js.trim(String(joined))) {
            let parts = tuple.unicodeScalars.split(separator: ",", omittingEmptySubsequences: false).map {
                String(String.UnicodeScalarView($0))
            }
            if let position = readPosition(parts.count > 1 ? parts[1] : nil, parts[0]) {
                points.append(LatLon(lat: position.lat, lon: position.lon))
            } else {
                ctx.leftOut.unreadable += 1
            }
        }
        try ctx.counted(points.count)
        return points
    }

    private static func coordinatesIn(_ element: XmlElement?, _ ctx: inout Context) throws(FormatError) -> [LatLon] {
        try readCoordinates(childText(element, "coordinates"), &ctx)
    }

    private struct Base {
        var name: String
        var description: String
    }

    private static func lineFeature(_ path: [LatLon], _ base: Base, _ style: Style) -> OverlayFeature {
        OverlayFeature(
            id: "", name: base.name, description: base.description, geometry: .line(path), bbox: boxOf(path),
            color: style.lineColor?.color ?? "#ffffff", opacity: style.lineColor?.opacity ?? 1, width: style.lineWidth ?? 2, fill: nil)
    }

    private static func addGeometry(
        _ element: XmlElement, _ base: Base, _ style: Style, _ ctx: inout Context, _ depth: Int
    )
        throws(FormatError)
    {
        if depth > ctx.limits.depth { throw FormatError(notKml) }
        switch element.name {
        case "Point":
            guard let at = try coordinatesIn(element, &ctx).first else {
                ctx.leftOut.unreadable += 1
                return
            }
            try ctx.add(
                OverlayFeature(
                    id: "", name: base.name, description: base.description, geometry: .point(at),
                    bbox: OverlayBox(south: at.lat, west: at.lon, north: at.lat, east: at.lon), color: style.iconColor?.color ?? "#ffffff",
                    opacity: style.iconColor?.opacity ?? 1, width: nil, fill: nil))
        case "LineString":
            let path = try coordinatesIn(element, &ctx)
            if path.count < 2 { ctx.leftOut.unreadable += 1 } else { try ctx.add(lineFeature(path, base, style)) }
        case "LinearRing":
            let path = try coordinatesIn(element, &ctx)
            if path.count < 3 { ctx.leftOut.unreadable += 1 } else { try ctx.add(lineFeature(path, base, style)) }
        case "Polygon":
            func ring(_ boundary: XmlElement?) throws(FormatError) -> [LatLon] {
                guard let boundary else { return [] }
                return try coordinatesIn(boundary.child("LinearRing"), &ctx)
            }
            let outer = try ring(element.child("outerBoundaryIs"))
            if outer.count < 3 {
                ctx.leftOut.unreadable += 1
                return
            }
            var holes: [[LatLon]] = []
            for boundary in element.children("innerBoundaryIs") {
                let hole = try ring(boundary)
                if hole.count >= 3 { holes.append(hole) }
            }
            try ctx.add(
                OverlayFeature(
                    id: "", name: base.name, description: base.description, geometry: .polygon([outer] + holes), bbox: boxOf(outer),
                    color: style.lineColor?.color ?? "#ffffff", opacity: style.lineColor?.opacity ?? 1, width: style.lineWidth ?? 2,
                    fill: OverlayFill(
                        color: style.polyColor?.color ?? "#ffffff",
                        // KML's default is an opaque white fill, which would hide the map under a file that states no style.
                        opacity: style.polyColor?.opacity ?? 0.25, filled: style.polyFill != false, outlined: style.polyOutline != false)))
        case "MultiGeometry":
            for child in element.children { try addGeometry(child, base, style, &ctx, depth + 1) }
        case "Track":
            var path: [LatLon] = []
            for coord in element.children("coord") {
                let parts = words(Js.trim(coord.textContent))
                if let position = readPosition(parts.count > 1 ? parts[1] : nil, parts.first) {
                    path.append(LatLon(lat: position.lat, lon: position.lon))
                } else {
                    ctx.leftOut.unreadable += 1
                }
            }
            try ctx.counted(path.count)
            if path.count < 2 { ctx.leftOut.unreadable += 1 } else { try ctx.add(lineFeature(path, base, style)) }
        case "MultiTrack":
            for child in element.children("Track") { try addGeometry(child, base, style, &ctx, depth + 1) }
        case "Model":
            ctx.leftOut.models += 1
        default:
            break
        }
    }

    private static let geometry = ["Point", "LineString", "LinearRing", "Polygon", "MultiGeometry", "Track", "MultiTrack", "Model"]

    private static func addPlacemark(_ element: XmlElement, _ ctx: inout Context) throws(FormatError) {
        let shared = ctx.styles.style(element.childText("styleUrl"))
        let style = (element.child("Style").map(readStyle) ?? Style()).over(shared)
        let base = Base(name: cut(element.childText("name"), nameLength), description: plainDescription(element.childText("description")))
        let geometries = element.children.filter { child in geometry.contains { same(child.name, $0) } }
        if geometries.isEmpty { ctx.leftOut.unreadable += 1 }
        for geometry in geometries { try addGeometry(geometry, base, style, &ctx, 0) }
    }

    /// A ground overlay as far as can be said without its bytes, or nil.
    private static func readGroundOverlay(_ element: XmlElement, _ ctx: inout Context) -> GroundPending? {
        if element.child("LatLonQuad") != nil {
            ctx.leftOut.rotatedImages += 1
            return nil
        }
        let href = childText(element.child("Icon"), "href")
        guard let box = element.child("LatLonBox"), !href.isEmpty else {
            ctx.leftOut.badImages += 1
            return nil
        }
        let rotation = strictNumber(box.childText("rotation")) ?? 0
        if abs(rotation) > 0.01 {
            ctx.leftOut.rotatedImages += 1
            return nil
        }
        guard let north = strictNumber(box.childText("north")), let south = strictNumber(box.childText("south")),
            let east = strictNumber(box.childText("east")), let west = strictNumber(box.childText("west")),
            abs(north) <= 90, abs(south) <= 90, abs(east) <= 180, abs(west) <= 180, north > south, east > west
        else {
            ctx.leftOut.badImages += 1
            return nil
        }
        // Anything with a scheme, or starting //, is somewhere else, and nothing here goes there.
        if isElsewhere(href) {
            ctx.leftOut.remoteImages += 1
            return nil
        }
        return GroundPending(
            name: cut(element.childText("name"), nameLength), href: href,
            bounds: OverlayBox(south: south, west: west, north: north, east: east),
            opacity: readColor(element.childText("color"))?.opacity ?? 1)
    }

    /// `/^([a-z][a-z0-9+.-]*:|\/\/)/i`.
    private static func isElsewhere(_ href: String) -> Bool {
        let s = Array(href.unicodeScalars)
        if s.count >= 2 && s[0] == "/" && s[1] == "/" { return true }
        func letter(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("A"..."Z").contains(c) }
        guard let first = s.first, letter(first) else { return false }
        for c in s.dropFirst() {
            if c == ":" { return true }
            if !(letter(c) || ("0"..."9").contains(c) || c == "+" || c == "." || c == "-") { return false }
        }
        return false
    }

    private static func walk(_ element: XmlElement, _ ctx: inout Context, _ depth: Int) throws(FormatError) {
        if depth > ctx.limits.depth { throw FormatError(notKml) }
        for child in element.children {
            switch child.name {
            case "Document", "Folder": try walk(child, &ctx, depth + 1)
            case "Placemark": try addPlacemark(child, &ctx)
            case "GroundOverlay": if let pending = readGroundOverlay(child, &ctx) { ctx.grounds.append(pending) }
            case "NetworkLink": ctx.leftOut.networkLinks += 1
            case "ScreenOverlay": ctx.leftOut.screenOverlays += 1
            case "PhotoOverlay": ctx.leftOut.photoOverlays += 1
            default: break
            }
        }
    }

    private static func documentName(_ root: XmlElement) -> String {
        cut(childText(root.child("Document") ?? root.child("Folder"), "name"), nameLength)
    }

    /// Why the things left out were left out, in words, for the review.
    public static func leftOutWords(_ leftOut: OverlayLeftOut) -> [String] {
        var words: [String] = []
        if leftOut.rotatedImages > 0 { words.append("\(plural(leftOut.rotatedImages, "rotated image")) (only north-up images are drawn)") }
        if leftOut.remoteImages > 0 { words.append("\(plural(leftOut.remoteImages, "image")) outside the file") }
        if leftOut.badImages > 0 { words.append("\(plural(leftOut.badImages, "image")) that could not be read") }
        if leftOut.networkLinks > 0 { words.append(plural(leftOut.networkLinks, "network link")) }
        if leftOut.models > 0 { words.append(plural(leftOut.models, "3D model")) }
        if leftOut.screenOverlays > 0 { words.append(plural(leftOut.screenOverlays, "screen overlay")) }
        if leftOut.photoOverlays > 0 { words.append(plural(leftOut.photoOverlays, "photo overlay")) }
        if leftOut.unreadable > 0 { words.append(plural(leftOut.unreadable, "unreadable item")) }
        return words
    }

    private static func summary(_ features: [OverlayFeature], _ images: [OverlayImage], _ leftOut: OverlayLeftOut) -> String {
        func count(_ kind: String) -> Int { features.count { $0.kind == kind } }
        var parts: [String] = []
        if count("point") > 0 { parts.append(plural(count("point"), "point")) }
        if count("line") > 0 { parts.append(plural(count("line"), "line")) }
        if count("polygon") > 0 { parts.append(plural(count("polygon"), "area")) }
        if !images.isEmpty { parts.append(plural(images.count, "image")) }
        if leftOut.total > 0 { parts.append("\(withCommas(leftOut.total)) left out") }
        return parts.joined(separator: " · ")
    }

    private static func boundsOf(_ features: [OverlayFeature], _ images: [OverlayImage]) -> OverlayBox? {
        let boxes = features.map(\.bbox) + images.map(\.bounds)
        guard var all = boxes.first else { return nil }
        for box in boxes.dropFirst() {
            all = OverlayBox(
                south: Swift.min(all.south, box.south), west: Swift.min(all.west, box.west), north: Swift.max(all.north, box.north),
                east: Swift.max(all.east, box.east))
        }
        return all
    }

    private static func readDocument(
        _ text: String, opened: Opened?, fileName: String, limits: Limits
    ) throws(FormatError)
        -> Overlay
    {
        let root = try HostileXml.parse(text)
        if !same(root.name, "kml") { throw FormatError(notKml) }
        var ctx = Context(limits: limits, styles: Styles(root))
        try walk(root, &ctx, 0)

        var opened = opened
        var images: [OverlayImage] = []
        for ground in ctx.grounds {
            if images.count >= limits.images {
                ctx.leftOut.badImages += 1
                continue
            }
            guard var archive = opened, let entry = entryFor(archive.zip, archive.kmlName, ground.href) else {
                ctx.leftOut.badImages += 1
                continue
            }
            let key = UTF16Key(entry.path)
            let bytes: Data
            if let cached = archive.cache[key] {
                bytes = cached
            } else {
                bytes = try inflate(entry, from: archive.zip, budget: &archive.budget, limits: limits)
                archive.cache[key] = bytes
            }
            opened = archive
            guard let info = imageInfo(bytes, limits: limits) else {
                ctx.leftOut.badImages += 1
                continue
            }
            images.append(
                OverlayImage(
                    id: "i\(images.count)", name: ground.name, bounds: ground.bounds, opacity: ground.opacity, bytes: bytes, mime: info.mime
                ))
        }

        if ctx.features.isEmpty && images.isEmpty {
            let words = leftOutWords(ctx.leftOut)
            throw FormatError(words.isEmpty ? nothingToDraw : "\(nothingToDraw) It holds \(words.joined(separator: ", ")).")
        }
        let name = documentName(root)
        let base = baseName(fileName)
        return Overlay(
            name: !name.isEmpty ? name : !base.isEmpty ? base : "OVERLAY", features: ctx.features, images: images,
            bounds: boundsOf(ctx.features, images), leftOut: ctx.leftOut, summary: summary(ctx.features, images, ctx.leftOut))
    }

    /// The file's name without `.kmz` or `.kml`, trimmed.
    private static func baseName(_ fileName: String) -> String {
        var units = Array(fileName.utf16)
        for ext in [".kmz", ".kml"] where hasSuffix(fileName, ext) {
            units.removeLast(ext.utf16.count)
            break
        }
        return Js.trim(String(decoding: units, as: UTF16.self))
    }
}
