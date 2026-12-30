import CoreJS
import CoreModel
import Foundation

/// A route as other apps take it: a Garmin flight plan (`.fpl`, ForeFlight's and Garmin Pilot's import) and a GPX 1.1 route (ATAK,
/// Garmin Pilot and most others), written from **all of the route's points**, shaping points included, so the path is the one that is
/// flown; and a whole set of routes as one GPX. A port of the web's `foreflight.js` (Android's `RouteHandoff`), held to
/// `contracts/fixtures/routes/handoff.json` and `handoff-set.json` byte for byte.
///
/// What is easy to get wrong, each in a fixture:
/// - **Identifiers** are uppercase letters and digits only, ten at most (the Garmin convention), a point with none left called
///   `WP<position>`, and duplicates numbered (`CP`, `CP2`, `CP3`; the number takes the place of the last characters so the result
///   stays within ten). Numbered within a route, never across a set's file.
/// - **Coordinates** are `toFixed(6)`, JavaScript's: the exact binary value rounded half up, and a tiny negative written `-0.000000`.
/// - **Names** are XML-escaped for `&`, `<` and `>` only (the web leaves quotes alone), and the route name is uppercased and cut to 25
///   UTF-16 units, as JavaScript counts.
/// - **The FPL's creation time** is `toISOString()`: always three digits of milliseconds, in UTC.
public enum RouteHandoff {
    static let maxIdentifier = 10
    static let maxRouteName = 25

    /// The points handed over: every one, in order.
    public static func points(_ route: SketchRoute) -> [RoutePoint] { route.points }

    /// Waypoint identifiers, one for each of `points`.
    public static func identifiers(_ points: [RoutePoint]) -> [String] {
        var used = Set<String>()
        return points.enumerated().map { index, point in
            // `p.name || "WP<n>"`: an empty name is as good as none. What is left is ASCII, so a Set of Strings keys it exactly.
            let given = point.name.flatMap { $0.isEmpty ? nil : $0 } ?? "WP\(index + 1)"
            var base = String(identifierCharacters(given.uppercased()).prefix(maxIdentifier))
            if base.isEmpty { base = "WP\(index + 1)" }
            var id = base
            var n = 2
            while used.contains(id) {
                let suffix = String(n)
                n += 1
                id = String(base.prefix(maxIdentifier - suffix.count)) + suffix
            }
            used.insert(id)
            return id
        }
    }

    /// Garmin FPL v1, with `now` as its creation time.
    public static func fpl(_ route: SketchRoute, now: Date) -> String {
        let points = points(route)
        let ids = identifiers(points)
        let waypoints = points.enumerated().map { i, p in
            "    <waypoint>\n" + "      <identifier>\(ids[i])</identifier>\n" + "      <type>USER WAYPOINT</type>\n"
                + "      <country-code></country-code>\n" + "      <lat>\(fixed(p.lat))</lat>\n" + "      <lon>\(fixed(p.lon))</lon>\n"
                + "      <comment>\(escape(p.name ?? ""))</comment>\n" + "    </waypoint>"
        }.joined(separator: "\n")
        let routePoints = ids.map { id in
            "    <route-point>\n" + "      <waypoint-identifier>\(id)</waypoint-identifier>\n"
                + "      <waypoint-type>USER WAYPOINT</waypoint-type>\n" + "      <waypoint-country-code></waypoint-country-code>\n"
                + "    </route-point>"
        }.joined(separator: "\n")
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n" + "<flight-plan xmlns=\"http://www8.garmin.com/xmlschemas/FlightPlan/v1\">\n"
            + "  <created>\(isoString(now))</created>\n" + "  <waypoint-table>\n\(waypoints)\n  </waypoint-table>\n" + "  <route>\n"
            + "    <route-name>\(escape(routeName(route)))</route-name>\n" + "    <flight-plan-index>1</flight-plan-index>\n"
            + "\(routePoints)\n" + "  </route>\n" + "</flight-plan>\n"
    }

    /// GPX 1.1: one `<rte>` of named `<rtept>`s, which imports as a single route rather than loose waypoints.
    public static func gpx(_ route: SketchRoute) -> String { gpxDocument([gpxRoute(route)]) }

    /// The routes of a set a file can hold, in the set's order: a route is a line, so one of fewer than two points is left out.
    /// Whether a route is hidden on the map does not come into it.
    public static func exportableRoutes(_ routes: [SketchRoute]) -> [SketchRoute] { routes.filter { $0.points.count >= 2 } }

    /// A set of routes as **one** GPX 1.1 file (`buildSetGpxXml`): a `<rte>` for each of its routes, in the order given, each exactly
    /// what `gpx` writes for that route alone, so a set of one route is that route's file, byte for byte. Identifiers are numbered
    /// within a route, never across the file: the same name in two routes stays the same name in both, which is what comes back when
    /// the file is opened again.
    ///
    /// GPX is the one of these formats that holds more than one route: Garmin's flight plan has one `<route>` in a file and
    /// ForeFlight's address is one route, so a set has neither, and those are made a route at a time.
    public static func setGpx(_ routes: [SketchRoute]) -> String { gpxDocument(exportableRoutes(routes).map(gpxRoute)) }

    /// `lat/lon lat/lon …`: ForeFlight's route search format.
    public static func routeString(_ route: SketchRoute) -> String {
        points(route).map { "\(fixed($0.lat))/\(fixed($0.lon))" }.joined(separator: " ")
    }

    /// ForeFlight's documented URL scheme, which opens the route in its Maps view.
    public static func foreFlightUrl(_ route: SketchRoute) -> String {
        "foreflightmobile://maps/search?q=" + encodeUriComponent(routeString(route))
    }

    /// A file name for a route: its name with each run of anything that is not an ASCII letter, digit, underscore or hyphen made one
    /// underscore, and `route` when there is nothing.
    public static func fileName(_ route: SketchRoute, extension ext: String) -> String {
        fileName(route.name, fallback: "route", extension: ext)
    }

    /// A file name for a set's GPX, named for the set, and `routes` when there is nothing.
    public static func setFileName(_ setName: String) -> String { fileName(setName, fallback: "routes", extension: "gpx") }

    // MARK: The parts

    private static func gpxRoute(_ route: SketchRoute) -> String {
        let points = points(route)
        let ids = identifiers(points)
        let rtepts = points.enumerated().map { i, p in
            "    <rtept lat=\"\(fixed(p.lat))\" lon=\"\(fixed(p.lon))\">\n" + "      <name>\(escape(ids[i]))</name>\n" + "    </rtept>"
        }.joined(separator: "\n")
        return "  <rte>\n" + "    <name>\(escape(routeName(route)))</name>\n" + "\(rtepts)\n" + "  </rte>"
    }

    private static func gpxDocument(_ rtes: [String]) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            + "<gpx version=\"1.1\" creator=\"AV Tac Tools\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n"
            + rtes.joined(separator: "\n") + "\n</gpx>\n"
    }

    /// `name.toUpperCase().slice(0, 25)`. JavaScript's slice can end on half an emoji, and the browser writes that half as U+FFFD
    /// when the file is saved; decoding the cut units here does the same (Android's encoder writes `?`).
    static func routeName(_ route: SketchRoute) -> String {
        String(decoding: Array(route.name.uppercased().utf16.prefix(maxRouteName)), as: UTF16.self)
    }

    private static func fixed(_ degrees: Double) -> String { JsNumber.toFixed(degrees, 6) }

    /// `&`, `<` and `>`, by Unicode scalar: Foundation's search would take `&` with a combining mark after it for another character.
    static func escape(_ text: String) -> String {
        var out = ""
        out.unicodeScalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// `.replace(/[^A-Z0-9]/g, "")`: the ASCII capitals and digits, by UTF-16 unit.
    private static func identifierCharacters(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }))
    }

    /// `String(name).replace(/[^\w-]+/g, "_") || fallback`, then the extension. JavaScript's `\w` is ASCII.
    private static func fileName(_ name: String, fallback: String, extension ext: String) -> String {
        var out = ""
        var inRun = false
        for scalar in name.unicodeScalars {
            let word =
                ("A"..."Z").contains(scalar) || ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "_"
                || scalar == "-"
            if word {
                out.unicodeScalars.append(scalar)
                inRun = false
            } else if !inRun {
                out += "_"
                inRun = true
            }
        }
        return (out.isEmpty ? fallback : out) + "." + ext
    }

    /// JavaScript's `encodeURIComponent`: everything but ASCII letters, digits and `- _ . ! ~ * ' ( )` as percent-escaped UTF-8.
    private static func encodeUriComponent(_ text: String) -> String {
        let hex = Array("0123456789ABCDEF")
        var out = ""
        for byte in text.utf8 {
            let scalar = Unicode.Scalar(byte)
            let kept =
                byte < 0x80
                && (("A"..."Z").contains(scalar) || ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
                    || "-_.!~*'()".unicodeScalars.contains(scalar))
            if kept {
                out.unicodeScalars.append(scalar)
            } else {
                out.append("%")
                out.append(hex[Int(byte >> 4)])
                out.append(hex[Int(byte & 0xF)])
            }
        }
        return out
    }

    /// `Date.toISOString()`: `YYYY-MM-DDTHH:MM:SS.mmmZ`, the date counted on the proleptic Gregorian calendar as JavaScript's is (no
    /// calendar or locale of the device's), to the millisecond a JavaScript date holds.
    static func isoString(_ date: Date) -> String {
        let millis = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let days = floorDiv(millis, 86_400_000)
        let inDay = millis - days * 86_400_000
        let (year, month, day) = civil(fromDays: days)
        let hours = inDay / 3_600_000
        let minutes = inDay / 60_000 % 60
        let seconds = inDay / 1000 % 60
        let ms = inDay % 1000
        let yearText = (0...9999).contains(year) ? pad(year, 4) : (year < 0 ? "-" : "+") + pad(abs(year), 6)
        return "\(yearText)-\(pad(month, 2))-\(pad(day, 2))T\(pad(hours, 2)):\(pad(minutes, 2)):\(pad(seconds, 2)).\(pad(ms, 3))Z"
    }

    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 { a >= 0 ? a / b : -((-a + b - 1) / b) }

    private static func pad(_ n: Int64, _ width: Int) -> String {
        let text = String(n)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }

    /// The year, month and day of a count of days since 1970-01-01 (Howard Hinnant's `civil_from_days`).
    private static func civil(fromDays days: Int64) -> (Int64, Int64, Int64) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}
