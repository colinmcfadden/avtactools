import CoreJS
import CoreModel
import Foundation

/// What a file someone brought in is, worked out from its content rather than its name: the web's `detectImport.js`. An AMPS file
/// mailed around often loses its extension, or gains `.zip`, so a zip holding a mission's parts is a mission (`.msnx`) and one holding a
/// KML is a map overlay (`.kmz`); a SQLite database is local points (`.LPS`) or threats (`.ths`) by the tables it holds; an XML file is
/// what its root element says (a KML, a GPX or a Garmin flight plan). The name only decides which to try first. Each is read once here so
/// the review can say what is in it, and what was read goes on to the import. A document (`DocumentDetect`) is told by its content too.
public enum ImportDetect {
    /// What a file comes to: one of the kinds the app brings in, with what was read of it.
    public enum Found: Sendable {
        case mission(Mission)
        /// An `.LPS`'s points, or a GPX that holds nothing but waypoints.
        case points(LocalPointSet)
        case threats([Threat])
        case routes(RouteFiles.RouteFile)
        case overlay(Overlay)
        /// A document for the server to keep as a PDF; its type as the server names it, or `office` for a legacy file its name does not
        /// settle.
        case document(type: String)
    }

    /// One file as the review shows it: what it is, a line saying what is in it, the name it would be brought in under, and anything
    /// left out of it. `found` is nil when nothing will be brought in, and `error` says why in words.
    public struct Detected: Sendable {
        public var found: Found?
        public var summary: String
        public var name: String
        public var notes: [String]
        public var error: String?

        public var label: String {
            switch found {
            case .mission: "Mission file"
            case .points: "Local points"
            case .threats: "Threats"
            case .routes: "Route file"
            case .overlay: "Map overlay"
            case .document: "Document"
            case nil: "Not brought in"
            }
        }
    }

    private static let overlayExtensions: Set<String> = ["kmz", "kml"]
    private static let routeExtensions: Set<String> = ["gpx", "fpl"]
    private static let layerExtensions: Set<String> = ["tif", "tiff", "geotiff", "pgw", "jgw", "tfw", "mbtiles"]
    static let layers = "Map layers (a GeoTIFF, an MBTiles, a georeferenced PDF) can be brought in on the web only, for now."

    /// The file named `fileName` whose bytes are `bytes`. Never throws: a file that cannot be read says so in `error`.
    public static func detect(fileName: String, bytes: Data) -> Detected {
        let ext = extensionOf(fileName)
        do {
            if let type = DocumentDetect.marked(bytes, ext: ext) { return try document(fileName, bytes, type) }
            if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return try zip(fileName, bytes) }
            if DocumentDetect.isTiff(bytes) { return refused(layers) }
            if bytes.starts(with: SqliteReader.magic) {
                let order: [(String, Data) throws -> Detected] = ext == "ths" ? [threats, points] : [points, threats]
                do {
                    return try order[0](fileName, bytes)
                } catch let first {
                    if let second = try? order[1](fileName, bytes) { return second }
                    throw first
                }
            }
            // After the formats whose mark is at the very start: a PDF's may be a little way in.
            if DocumentDetect.isPdf(bytes) { return try document(fileName, bytes, "pdf") }
            let root = rootElement(bytes)
            if root == "kml" { return try overlay(fileName, bytes) }
            if root == "gpx" || root == "flight-plan" { return try routeFile(fileName, bytes) }
            // Named as one but not one: the reader for what it claims to be says what is wrong with it.
            if overlayExtensions.contains(ext) { return try overlay(fileName, bytes) }
            if routeExtensions.contains(ext) { return try routeFile(fileName, bytes) }
            if ext == "txt" || ext == "csv" {
                guard DocumentDetect.readsAsText(bytes) else { return refused("This file is named as text but is not text.") }
                guard bytes.count <= DocumentDetect.textMaxBytes else {
                    return refused("This file is larger than 5 MB, the most a text or CSV document can be.")
                }
                return try document(fileName, bytes, ext)
            }
        } catch {
            let words = (error as? FormatError)?.message ?? "\(error)"
            return refused(words.hasPrefix("This file ") ? words : "This file could not be read: \(words)")
        }
        return refused(layerExtensions.contains(ext) ? layers : notOurs)
    }

    /// What is said of a file the app does not bring in, and of a document to an account without documents.
    public static let notOurs =
        "This isn't a file EZ/PZ brings in: a mission (.msnx), local points (.LPS), threats (.ths), a route (.gpx, .fpl) or a map overlay (.kmz, .kml)."

    private static func document(_ fileName: String, _ bytes: Data, _ type: String) throws -> Detected {
        guard bytes.count <= DocumentDetect.maxBytes else { throw FormatError(DocumentDetect.tooLarge) }
        return Detected(
            found: .document(type: type), summary: DocumentDetect.labels[type] ?? "Document", name: documentName(fileName), notes: [],
            error: nil)
    }

    /// The name a document would be given: the file's less its extension, as typed (an OPORD's title keeps its case), at most 100
    /// characters.
    public static func documentName(_ fileName: String) -> String {
        let base = String(fileName.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }.last ?? "")
        let stem = base.lastIndex(of: ".").flatMap { $0 > base.startIndex ? String(base[..<$0]) : nil } ?? base
        let trimmed = String(String.UnicodeScalarView(Js.trim(stem).unicodeScalars.prefix(100)))
        return trimmed.isEmpty ? "DOCUMENT" : trimmed
    }

    private static func refused(_ words: String) -> Detected {
        Detected(found: nil, summary: "", name: "", notes: [], error: words)
    }

    private static func mission(_ fileName: String, _ bytes: Data) throws -> Detected {
        let mission = try MsnxReader.read(bytes)
        guard !mission.routes.isEmpty else { throw FormatError("This mission file has no routes.") }
        let points = mission.routes.reduce(0) { $0 + $1.points.count }
        return Detected(
            found: .mission(mission), summary: "\(plural(mission.routes.count, "route")) · \(plural(points, "point"))",
            name: strip(fileName, "msnx"), notes: [], error: nil)
    }

    private static func threats(_ fileName: String, _ bytes: Data) throws -> Detected {
        let threats = try ThsReader.read(bytes)
        guard !threats.isEmpty else { throw FormatError("No threats found in this file.") }
        return Detected(
            found: .threats(threats), summary: plural(threats.count, "threat"), name: upper(strip(fileName, "ths")), notes: [],
            error: nil)
    }

    private static func points(_ fileName: String, _ bytes: Data) throws -> Detected {
        let set = try LpsReader.read(bytes, fileName: fileName)
        guard !set.points.isEmpty else { throw FormatError("No points found in this file.") }
        let name = set.name.isEmpty ? strip(fileName, "lps") : set.name
        return Detected(
            found: .points(LocalPointSet(name: upper(name), points: set.points)), summary: plural(set.points.count, "point"),
            name: upper(name), notes: [], error: nil)
    }

    private static func overlay(_ fileName: String, _ bytes: Data) throws -> Detected {
        let overlay = try Kmz.read(bytes, fileName: fileName)
        return Detected(
            found: .overlay(overlay), summary: overlay.summary, name: upper(overlay.name), notes: Kmz.leftOutWords(overlay.leftOut),
            error: nil)
    }

    private static func routeFile(_ fileName: String, _ bytes: Data) throws -> Detected {
        let file = try RouteFiles.read(bytes, fileName: fileName)
        // A GPX with nothing but waypoints is a set of local points.
        if file.routes.isEmpty {
            let name = upper(strip(strip(fileName, "gpx"), "xml"))
            let points = file.points.map {
                LocalPoint(
                    name: $0.name, description: $0.description, group: $0.group, icon: $0.icon, elevationFt: $0.elevationFt, lat: $0.lat,
                    lon: $0.lon)
            }
            return Detected(
                found: .points(LocalPointSet(name: name, points: points)), summary: file.summary, name: name, notes: [], error: nil)
        }
        return Detected(found: .routes(file), summary: file.summary, name: file.name, notes: [], error: nil)
    }

    /// A zip is told apart by what it holds: an `.msnx` holds XML too, and may be called anything. A mission first; a zip that is not
    /// one but holds a KML is an overlay; anything else is refused in the mission reader's words.
    private static func zip(_ fileName: String, _ bytes: Data) throws -> Detected {
        if let type = DocumentDetect.office(bytes) { return try document(fileName, bytes, type) }
        do {
            return try mission(fileName, bytes)
        } catch let asMission {
            if let overlay = try? overlay(fileName, bytes) { return overlay }
            throw asMission
        }
    }

    /// The name of an XML file's root element, from its first 4 KB, or nil if it does not look like XML.
    static func rootElement(_ bytes: Data) -> String? {
        var text = HostileXml.decode(bytes.prefix(4096))
        for (open, close) in [("<?", "?>"), ("<!--", "-->")] {
            while let start = text.range(of: open), let end = text.range(of: close, range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        let units = Array(text.utf16)
        var i = 0
        func isSpace(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D || u == 0xFEFF || u == 0xA0 }
        func isStart(_ u: UInt16) -> Bool { (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F }
        func isName(_ u: UInt16) -> Bool { isStart(u) || (u >= 0x30 && u <= 0x39) || u == 0x2E || u == 0x2D }
        while i < units.count, isSpace(units[i]) { i += 1 }
        guard i < units.count, units[i] == 0x3C else { return nil }
        i += 1
        while i < units.count, isSpace(units[i]) { i += 1 }
        func word() -> [UInt16]? {
            guard i < units.count, isStart(units[i]) else { return nil }
            let start = i
            while i < units.count, isName(units[i]) { i += 1 }
            return Array(units[start..<i])
        }
        guard var name = word() else { return nil }
        // A prefix (`gpx:gpx`): the name after the colon.
        if i < units.count, units[i] == 0x3A {
            i += 1
            guard let local = word() else { return nil }
            name = local
        }
        return String(decoding: name, as: UTF16.self)
    }

    static func extensionOf(_ name: String) -> String {
        guard let dot = name.lastIndex(of: ".") else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    /// `name` without a final `.ext`, matched without regard to case.
    static func strip(_ name: String, _ ext: String) -> String {
        name.lowercased().hasSuffix(".\(ext)") ? String(name.dropLast(ext.count + 1)) : name
    }

    /// Upper case as JavaScript's `toUpperCase` does it (no locale).
    static func upper(_ s: String) -> String { s.uppercased(with: Locale(identifier: "en_US_POSIX")) }

    static func plural(_ n: Int, _ one: String) -> String { "\(withCommas(n)) \(n == 1 ? one : one + "s")" }

    static func withCommas(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return n < 0 ? "-" + out : out
    }
}

/// Local points as a file to share: the web's `customPoints.js`.
public enum PointFiles {
    private static let feetPerMetre = 3.28084

    /// The points as GPX waypoints, which this app (and the web) read back as local points. Nothing about them goes anywhere but where
    /// the person sends the file.
    public static func gpx(name: String, points: [SetPoint]) -> String {
        let waypoints = points.map { p -> String in
            var parts: [String] = []
            if let ft = p.elevationFt { parts.append("<ele>\(JsNumber.toFixed(ft / feetPerMetre, 2))</ele>") }
            parts.append("<name>\(escape(p.name))</name>")
            if !p.description.isEmpty { parts.append("<desc>\(escape(p.description))</desc>") }
            parts.append("<type>\(escape(groupOf(p)))</type>")
            return "  <wpt lat=\"\(JsNumber.toFixed(p.lat, 6))\" lon=\"\(JsNumber.toFixed(p.lon, 6))\">\(parts.joined())</wpt>"
        }
        return
            ([
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
                "<gpx version=\"1.1\" creator=\"EZ/PZ\" xmlns=\"http://www.topografix.com/GPX/1/1\">",
                "  <metadata><name>\(escape(name))</name></metadata>",
            ] + waypoints + ["</gpx>", ""]).joined(separator: "\n")
    }

    public static let defaultGroup = "Default"

    static func groupOf(_ p: SetPoint) -> String { p.group.isEmpty ? defaultGroup : p.group }

    /// A file name for an export: what a file system or a chat app trips over made an underscore (`exportFileName`).
    public static func fileName(_ name: String, _ ext: String) -> String {
        var safe = ""
        var inRun = false
        for scalar in name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            let ok = (scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar)))
            if ok {
                safe.unicodeScalars.append(scalar)
                inRun = false
            } else if !inRun {
                safe.append("_")
                inRun = true
            }
        }
        while let first = safe.first, first == "." || first == "_" { safe.removeFirst() }
        while let last = safe.last, last == "." || last == "_" { safe.removeLast() }
        return "\(safe.isEmpty ? "local_points" : safe).\(ext)"
    }

    private static func escape(_ text: String) -> String {
        var out = ""
        for c in text {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(c)
            }
        }
        return out
    }
}
