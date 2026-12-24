import CoreJS
import CoreModel
import CorePlanning
import Foundation

/// Reads a Garmin flight plan (`.fpl`) or a GPX file into sketched routes, the reverse of `RouteHandoff`: the web's
/// `parseRouteFile.js`. A file here comes from whoever sent it, so it is bounded and read as hostile (`HostileXml`), and a position
/// that cannot be read is left out and counted, never put somewhere.
///
/// Neither format records what AMPS calls a point, so how a point is typed is a rule, not a reading:
/// - A point with a name is a named (AMPS) point; a point with none only shapes the line. A name of exactly `WP<its place in the
///   route>` counts as none, since that is what `RouteHandoff` writes for a shaping point.
/// - The first and last points are always named points, whatever the file says: a route needs two to be a route.
/// - A named point's type comes from its name: TGT, LZ or PZ is a target, SP, RP or IP an IP point, anything else a turn point. No
///   attack profile is laid over a file from elsewhere: it is not a sketch, and its first and last points may not be targets.
///
/// Elevations are not read for routes. A GPX's `<ele>` may be the aircraft's altitude (a track's always is) rather than the ground's,
/// and the route's ground is fetched as for any route.
public enum RouteFiles {
    public enum Limits {
        public static let fileBytes = 8 * 1024 * 1024
        public static let routes = 100
        /// A planned route; more than this is not one.
        public static let routePoints = 2000
        /// What a recorded track is thinned to.
        public static let trackPoints = 500
        public static let fileWaypoints = 50000
    }

    /// Before Douglas-Peucker, whose worst case is quadratic and which a hostile track can arrange.
    static let trackPrefilter = 5000
    static let maxName = 100

    public static let tooLarge = "This file is too large to be a route (over 8 MB)."
    public static let noRoute = "No route of at least two points was found in this file."
    public static let notARouteFile = "This is not a Garmin flight plan or a GPX file."
    public static let notXml = HostileXml.notXml
    public static let declaresDtd = HostileXml.declaresDtdWords

    public enum Format: String, Sendable { case fpl, gpx }

    /// What is in a flight plan or a GPX. `routes` is empty where a GPX holds only waypoints, which are local points (`points`).
    public struct RouteFile: Equatable, Sendable {
        public var format: Format
        /// One route names the set; several are named by the file they came in.
        public var name: String
        public var routes: [SketchRoute]
        public var points: [SetPoint]
        /// Positions that could not be read, and route points naming a waypoint the file does not have.
        public var skipped: Int
        /// How many recorded tracks were simplified to fit a route.
        public var thinned: Int
        /// Waypoints beside routes, which are not brought in with them.
        public var waypointsLeftOut: Int
        /// `1 route · 2 points · 4 unreadable left out`.
        public var summary: String
    }

    /// The file's bytes as the person chose them. `claimedSize` is what the file system says, checked before anything is read; the
    /// bytes `read` hands back are counted again, since a size is only what something claims.
    public static func read(
        fileName: String, claimedSize: Int, newPointId: @escaping () -> String = newUuid, newRouteId: @escaping () -> String = newSketchId,
        takenColors: [String] = [], bytes load: () throws -> Data
    ) throws -> RouteFile {
        if claimedSize > Limits.fileBytes { throw FormatError(tooLarge) }
        return try read(try load(), fileName: fileName, newPointId: newPointId, newRouteId: newRouteId, takenColors: takenColors)
    }

    /// The file whose bytes are `data`.
    public static func read(
        _ data: Data, fileName: String, newPointId: @escaping () -> String = newUuid, newRouteId: @escaping () -> String = newSketchId,
        takenColors: [String] = []
    ) throws(FormatError) -> RouteFile {
        if data.count > Limits.fileBytes { throw FormatError(tooLarge) }
        return try read(
            text: HostileXml.decode(data), fileName: fileName, newPointId: newPointId, newRouteId: newRouteId, takenColors: takenColors)
    }

    /// What is in a flight plan's or a GPX's text (`parseRouteText`). Each route takes the first palette colour not already taken, by
    /// `takenColors` or by one made before it here; `newPointId` names each point and `newRouteId` each route (the web's
    /// `sketch-…`). Throws a refusal in words for anything else.
    public static func read(
        text: String, fileName: String, newPointId: @escaping () -> String = newUuid, newRouteId: @escaping () -> String = newSketchId,
        takenColors: [String] = []
    ) throws(FormatError) -> RouteFile {
        let root = try HostileXml.parse(text)
        let name = baseName(fileName)
        var made = Made(newPointId: newPointId, newRouteId: newRouteId, taken: takenColors)
        let read: Read
        let format: Format
        if same(root.name, "flight-plan") {
            format = .fpl
            read = try flightPlan(root, fileName: name, &made)
        } else if same(root.name, "gpx") {
            format = .gpx
            read = try gpx(root, fileName: name, &made)
        } else {
            throw FormatError(notARouteFile)
        }
        let setName = read.routes.count == 1 ? read.routes[0].name : name.uppercased()
        return RouteFile(
            format: format, name: setName.isEmpty ? name : setName, routes: read.routes, points: read.points, skipped: read.skipped,
            thinned: read.thinned, waypointsLeftOut: read.waypointsLeftOut, summary: summary(read))
    }

    /// What AMPS would call a point, from its name (see the top of this file): `target`, `ip` or `turn`.
    public static func pointType(fromName name: String?) -> String {
        var bare = Substring(Js.trim(name ?? "")).unicodeScalars
        while bare.first == "." { bare = bare.dropFirst() }
        let upper = Array(String(String.UnicodeScalarView(bare)).uppercased().unicodeScalars)
        func startsWord(_ word: String) -> Bool {
            let w = Array(word.unicodeScalars)
            guard upper.count >= w.count, Array(upper[0..<w.count]) == w else { return false }
            // `(?![A-Z])`: `RPM` is not the RP.
            return upper.count == w.count || !("A"..."Z").contains(upper[w.count])
        }
        if ["TGT", "LZ", "PZ"].contains(where: startsWord) { return "target" }
        if ["SP", "RP", "IP"].contains(where: startsWord) { return "ip" }
        return "turn"
    }

    public static func newUuid() -> String { UUID().uuidString.lowercased() }

    /// `sketch-<time>-<random>`, as the web names a route it makes.
    public static func newSketchId() -> String {
        let millis = Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
        let random = String(UInt64.random(in: 0..<UInt64.max), radix: 36)
        return "sketch-\(millis)-\(random)"
    }

    // MARK: Making routes

    private struct Made {
        let newPointId: () -> String
        let newRouteId: () -> String
        var taken: [String]
    }

    private struct Read {
        var routes: [SketchRoute]
        var points: [SetPoint] = []
        var skipped: Int
        var thinned = 0
        var waypointsLeftOut = 0
    }

    /// A point as the file gives it: `name` is "" where it gives none.
    private struct RawPoint {
        var lat: Double
        var lon: Double
        var name: String
    }

    /// `String(text).trim().slice(0, 100)`.
    private static func cleanName(_ text: String) -> String { slice(Js.trim(text), maxName) }

    private static func routePoints(_ raw: [RawPoint], _ made: inout Made) -> [RoutePoint] {
        raw.enumerated().map { index, point in
            let edge = index == 0 || index == raw.count - 1
            let named = !point.name.isEmpty
            let isNamedPoint = named || edge
            let name = named ? point.name : edge ? "WP\(index + 1)" : ""
            return RoutePoint(
                id: made.newPointId(), lat: point.lat, lon: point.lon, kind: isNamedPoint ? RoutePoint.kindAmps : RoutePoint.kindShaping,
                ptType: isNamedPoint ? pointType(fromName: name) : nil, name: name, ele: nil, role: index == 0 ? "start" : "waypoint")
        }
    }

    private static func route(_ name: String, _ raw: [RawPoint], _ made: inout Made) -> SketchRoute {
        let color = RouteColors.next(made.taken)
        made.taken.append(color)
        return SketchRoute(
            id: made.newRouteId(), name: cleanName(name).uppercased(), color: color, points: routePoints(raw, &made), elevations: [:])
    }

    /// The export's own name for a point it had no name for.
    private static func isGeneratedName(_ name: String, _ position: Int) -> Bool { same(name, "WP\(position)") }

    // MARK: Garmin flight plan

    private struct Waypoint {
        var identifier: String
        var comment: String
        var lat: Double
        var lon: Double
    }

    /// Whether `identifier` is what the export would have made from this comment: its uppercase letters and digits, ten at most,
    /// perhaps with a number put on the end to keep it unique. Then the comment is the point's own name. In a flight plan from
    /// elsewhere a comment describes the waypoint ("ATLANTA HARTSFIELD" on KATL), and the identifier is its name.
    private static func commentIsTheName(_ identifier: String, _ comment: String) -> Bool {
        let base = Array(
            comment.uppercased().utf16.filter { ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x30 && $0 <= 0x39) }.prefix(
                RouteHandoff.maxIdentifier))
        let id = Array(identifier.utf16)
        // A name with nothing an identifier can hold ("---") is written as WP<n>.
        if base.isEmpty { return id.count > 2 && id[0] == 0x57 && id[1] == 0x50 && id[2...].allSatisfy(isDigit) }
        if id == base { return true }
        var digits = 1
        while digits < id.count {
            guard id[(id.count - digits)...].allSatisfy(isDigit) else { break }
            // `base.slice(0, 10 - digits)`: past ten digits the end is negative, which JavaScript counts back from the end.
            let end = RouteHandoff.maxIdentifier - digits
            let kept = end >= 0 ? Swift.min(end, base.count) : Swift.max(base.count + end, 0)
            if Array(id[0..<(id.count - digits)]) == Array(base[0..<kept]) { return true }
            digits += 1
        }
        return false
    }

    private static func isDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }

    private static func flightPlan(_ root: XmlElement, fileName: String, _ made: inout Made) throws(FormatError) -> Read {
        var byKey: [UTF16Key: Waypoint] = [:]
        var byIdentifier: [UTF16Key: Waypoint] = [:]
        var skipped = 0
        let table = root.child("waypoint-table")?.children("waypoint") ?? []
        if table.count > Limits.routePoints * Limits.routes { throw FormatError("This flight plan holds too many waypoints to be read.") }
        var listed: [Waypoint] = []
        for waypoint in table {
            let identifier = waypoint.childText("identifier")
            guard !identifier.isEmpty, let position = readPosition(waypoint.childText("lat"), waypoint.childText("lon")) else {
                skipped += 1
                continue
            }
            let entry = Waypoint(identifier: identifier, comment: waypoint.childText("comment"), lat: position.lat, lon: position.lon)
            byKey[key(identifier, waypoint.childText("type"), waypoint.childText("country-code"))] = entry
            if byIdentifier[UTF16Key(identifier)] == nil { byIdentifier[UTF16Key(identifier)] = entry }
            listed.append(entry)
        }

        let route = root.child("route")
        let routePoints = route?.children("route-point") ?? []
        if routePoints.count > Limits.routePoints {
            throw FormatError("This route has more than \(plural(Limits.routePoints, "point")).")
        }

        // A flight plan may be only its table: then the table's order is the route.
        var entries: [Waypoint] = []
        if routePoints.isEmpty {
            entries = Array(listed.prefix(Limits.routePoints))
        } else {
            for point in routePoints {
                let identifier = point.childText("waypoint-identifier")
                let found =
                    byKey[key(identifier, point.childText("waypoint-type"), point.childText("waypoint-country-code"))]
                    ?? byIdentifier[UTF16Key(identifier)]
                if let found { entries.append(found) } else { skipped += 1 }
            }
        }
        if entries.count < 2 { throw FormatError(noRoute) }

        let raw = entries.enumerated().map { index, entry in
            let comment = entry.comment
            let name =
                !comment.isEmpty && commentIsTheName(entry.identifier, comment)
                ? comment : comment.isEmpty && isGeneratedName(entry.identifier, index + 1) ? "" : entry.identifier
            return RawPoint(lat: entry.lat, lon: entry.lon, name: cleanName(name))
        }
        let routeName = childText(route, "route-name")
        return Read(routes: [self.route(routeName.isEmpty ? fileName : routeName, raw, &made)], skipped: skipped)
    }

    private static func key(_ identifier: String, _ type: String, _ country: String) -> UTF16Key {
        UTF16Key("\(identifier)\u{0}\(type)\u{0}\(country)")
    }

    // MARK: GPX

    private struct GpxPoint {
        var lat: Double
        var lon: Double
        var element: XmlElement
    }

    private static func gpxPoints(_ elements: [XmlElement]) -> (points: [GpxPoint], skipped: Int) {
        var skipped = 0
        let points: [GpxPoint] = elements.compactMap { element in
            guard let position = readPosition(element.attribute("lat"), element.attribute("lon")) else {
                skipped += 1
                return nil
            }
            return GpxPoint(lat: position.lat, lon: position.lon, element: element)
        }
        return (points, skipped)
    }

    /// The indexes Douglas-Peucker keeps, without recursing: a track is as long as its author made it.
    private static func simplify(_ xy: [(x: Double, y: Double)], _ tolerance: Double) -> [Int] {
        var keep = [Bool](repeating: false, count: xy.count)
        keep[0] = true
        keep[xy.count - 1] = true
        var stack = [(0, xy.count - 1)]
        while let (first, last) = stack.popLast() {
            let (ax, ay) = xy[first]
            let dx = xy[last].x - ax
            let dy = xy[last].y - ay
            let lengthSq = dx * dx + dy * dy
            var farthest = -1
            var farthestSq = tolerance * tolerance
            var i = first + 1
            while i < last {
                let px = xy[i].x - ax
                let py = xy[i].y - ay
                let t = lengthSq == 0 ? 0 : Swift.max(0, Swift.min(1, (px * dx + py * dy) / lengthSq))
                let ex = px - t * dx
                let ey = py - t * dy
                let distanceSq = ex * ex + ey * ey
                if distanceSq > farthestSq {
                    farthestSq = distanceSq
                    farthest = i
                }
                i += 1
            }
            if farthest > 0 {
                keep[farthest] = true
                stack.append((first, farthest))
                stack.append((farthest, last))
            }
        }
        return keep.indices.filter { keep[$0] }
    }

    /// A recorded track as a route's worth of points: the same line, within as few metres as it takes (`thinTrack`).
    static func thinTrack<Point>(
        _ points: [Point], limit: Int = Limits.trackPoints, at: (Point) -> (lat: Double, lon: Double)
    )
        -> [Point]
    {
        if points.count <= limit { return points }
        let step = Swift.max(1, (points.count + trackPrefilter - 1) / trackPrefilter)
        let coarse = step == 1 ? points : points.indices.filter { $0 % step == 0 || $0 == points.count - 1 }.map { points[$0] }
        let midLat = at(coarse[0]).lat * Double.pi / 180
        let metresPerDegree = 111_320.0
        let xy = coarse.map { p in
            let (lat, lon) = at(p)
            return (x: lon * metresPerDegree * cos(midLat), y: lat * metresPerDegree)
        }
        var tolerance = 5.0
        while true {
            let kept = simplify(xy, tolerance)
            // Two points always fit a limit of two or more; a smaller limit takes the two ends.
            if kept.count <= Swift.max(limit, 2) { return kept.map { coarse[$0] } }
            tolerance *= 1.5
        }
    }

    private static func waypoint(_ point: GpxPoint, _ made: inout Made) -> SetPoint {
        let elevationMetres = strictNumber(point.element.childText("ele"))
        let group = cleanName(point.element.childText("type"))
        return SetPoint(
            id: made.newPointId(), name: cleanName(point.element.childText("name")),
            description: slice(point.element.childText("desc", "cmt"), 1000), group: group.isEmpty ? "Default" : group, icon: "",
            // GPX elevations are metres; a local point's are feet.
            elevationFt: elevationMetres.map { Js.round($0 * 3.28084) }, lat: point.lat, lon: point.lon)
    }

    private static func gpx(_ root: XmlElement, fileName defaultName: String, _ made: inout Made) throws(FormatError) -> Read {
        var skipped = 0
        var routes: [SketchRoute] = []

        let rtes = root.children("rte")
        let tracks = root.children("trk")
        if rtes.count + tracks.count > Limits.routes { throw FormatError("This file holds more than \(plural(Limits.routes, "route")).") }

        for (index, rte) in rtes.enumerated() {
            let elements = rte.children("rtept")
            if elements.count > Limits.routePoints {
                throw FormatError("A route in this file has more than \(plural(Limits.routePoints, "point")).")
            }
            let read = gpxPoints(elements)
            skipped += read.skipped
            if read.points.count < 2 {
                if read.points.count == 1 { skipped += 1 }
                continue
            }
            let raw = read.points.enumerated().map { at, point in
                let name = point.element.childText("name")
                return RawPoint(lat: point.lat, lon: point.lon, name: isGeneratedName(name, at + 1) ? "" : cleanName(name))
            }
            let given = rte.childText("name")
            routes.append(route(given.isEmpty ? defaultName + (rtes.count > 1 ? " \(index + 1)" : "") : given, raw, &made))
        }

        var thinned = 0
        for (trackIndex, track) in tracks.enumerated() {
            let segments = track.children("trkseg")
            let given = track.childText("name")
            let trackName = given.isEmpty ? defaultName + (tracks.count > 1 ? " \(trackIndex + 1)" : "") : given
            for (segmentIndex, segment) in segments.enumerated() {
                let read = gpxPoints(segment.children("trkpt"))
                skipped += read.skipped
                if read.points.count < 2 { continue }
                let kept = thinTrack(read.points) { ($0.lat, $0.lon) }
                if kept.count < read.points.count { thinned += 1 }
                // A track's points are fixes, not places: any name on one (a timestamp, usually) is not a waypoint's.
                let raw = kept.map { RawPoint(lat: $0.lat, lon: $0.lon, name: "") }
                routes.append(route(segments.count > 1 ? "\(trackName) \(segmentIndex + 1)" : trackName, raw, &made))
            }
        }
        if routes.count > Limits.routes { throw FormatError("This file holds more than \(plural(Limits.routes, "route")).") }

        let wptElements = root.children("wpt")
        if wptElements.count > Limits.fileWaypoints {
            throw FormatError("This file holds more than \(plural(Limits.fileWaypoints, "waypoint")).")
        }

        if !routes.isEmpty { return Read(routes: routes, skipped: skipped, thinned: thinned, waypointsLeftOut: wptElements.count) }

        let read = gpxPoints(wptElements)
        let points = read.points.map { waypoint($0, &made) }
        if points.isEmpty { throw FormatError(noRoute) }
        return Read(routes: [], points: points, skipped: skipped + read.skipped)
    }

    // MARK: The file

    /// The file's name without `.fpl`, `.gpx` or `.xml`, trimmed, else `ROUTE`.
    static func baseName(_ name: String) -> String {
        var units = Array(name.utf16)
        for ext in [".fpl", ".gpx", ".xml"] {
            let e = Array(ext.utf16)
            guard units.count >= e.count else { continue }
            let tail = units[(units.count - e.count)...].map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 }
            if tail == e {
                units.removeLast(e.count)
                break
            }
        }
        let trimmed = Js.trim(String(decoding: units, as: UTF16.self))
        return trimmed.isEmpty ? "ROUTE" : trimmed
    }

    private static func summary(_ read: Read) -> String {
        var parts =
            read.routes.isEmpty
            ? [plural(read.points.count, "point")]
            : [plural(read.routes.count, "route"), plural(read.routes.reduce(0) { $0 + $1.points.count }, "point")]
        if read.thinned > 0 { parts.append("\(plural(read.thinned, "track")) simplified") }
        if read.skipped > 0 { parts.append("\(withCommas(read.skipped)) unreadable left out") }
        if read.waypointsLeftOut > 0 { parts.append("\(plural(read.waypointsLeftOut, "loose waypoint")) left out") }
        return parts.joined(separator: " · ")
    }
}
