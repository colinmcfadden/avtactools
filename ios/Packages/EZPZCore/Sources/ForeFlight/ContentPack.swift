import CoreJS
import CoreModel
import Foundation

/// The EZ/PZ content pack for ForeFlight (docs/IOS_PLAN.md §3.3): the web's `contentPack.js`, held to contracts/fixtures/foreflight/.
/// A mission is JSON in the web's shape, `{name, lzs, rotors, routeSets, pointSets, grid}`: the LZ/PZs' saved documents, the rotor
/// diameter of each airframe they name, the route sets as saved (their FLOTs and phase lines in them), the sets of local points, and
/// the box the grid is drawn over (null for none). Built on the device, from the documents as the person sees them.
public enum ContentPack {
    /// What a waypoint's name may be (ForeFlight's rule): capitals and digits, one word, three to ten characters with a letter.
    public static let waypointMax = 10

    /// What to send.
    public struct Choices: Equatable, Sendable, Codable {
        public var routes: Bool
        public var lzs: Bool
        public var measures: Bool
        public var grid: Bool
        public var points: Bool

        public init(routes: Bool = false, lzs: Bool = false, measures: Bool = false, grid: Bool = false, points: Bool = false) {
            self.routes = routes
            self.lzs = lzs
            self.measures = measures
            self.grid = grid
            self.points = points
        }
    }

    /// A document for an LZ/PZ's waypoint (its LZ card), by the LZ/PZ's place in the mission.
    public struct Attachment: Sendable {
        public let lz: Int
        public let title: String
        public let bytes: Data

        public init(lz: Int, title: String, bytes: Data) {
            self.lz = lz
            self.title = title
            self.bytes = bytes
        }
    }

    public struct Waypoint: Equatable, Sendable {
        public let name: String
        public let description: String
        public let lat: Double
        public let lon: Double
        /// The LZ/PZ this is the target of, for documents attached to it.
        public let lz: Int?
    }

    public struct File: Sendable {
        public let path: String
        public let text: String?
        public let bytes: Data?
    }

    public struct Pack: Sendable {
        public let root: String
        public let files: [File]
        public let skipped: [String]
        public let waypoints: [Waypoint]
    }

    public struct Contents: Equatable, Sendable {
        public let routes: Int
        public let routePoints: Int
        public let lzs: Int
        public let lines: Int
        public let points: Int

        public init(routes: Int, routePoints: Int, lzs: Int, lines: Int, points: Int) {
            self.routes = routes
            self.routePoints = routePoints
            self.lzs = lzs
            self.lines = lines
            self.points = points
        }
    }

    // MARK: Names

    /// Names for waypoints, in order: the prefix and the name in capitals and digits, cut to ten, `<prefix>WP<n>` for a name with too
    /// little left, numbered on a clash inside the ten (a waypoint of the same name overwrites one already in ForeFlight).
    public static func waypointNames(_ names: [String], prefix: String = "EZ") -> [String] {
        var used = Set<String>()
        return names.enumerated().map { i, name in
            let letters = (prefix + name).uppercased().unicodeScalars.filter { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
            var base = String(String.UnicodeScalarView(letters.prefix(waypointMax)))
            if base.count < 3 || !base.unicodeScalars.contains(where: { ("A"..."Z").contains($0) }) {
                base = String("\(prefix)WP\(i + 1)".prefix(waypointMax))
            }
            var id = base
            var n = 2
            while used.contains(id) {
                let suffix = String(n)
                n += 1
                id = String(base.prefix(waypointMax - suffix.count)) + suffix
            }
            used.insert(id)
            return id
        }
    }

    /// A file or folder name made of the mission's name: no characters a file system refuses, at most 60, EZPZ for nothing.
    public static func safeFileName(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in name.unicodeScalars {
            scalars.append(s.value < 0x20 || "\\/:*?\"<>|".unicodeScalars.contains(s) ? "_" : s)
        }
        let trimmed = Js.trim(String(scalars))
        let cut = Js.trim(String(String.UnicodeScalarView(trimmed.unicodeScalars.prefix(60))))
        return cut.isEmpty ? "EZPZ" : cut
    }

    // MARK: Waypoints

    private static func csvField(_ value: String) -> String {
        var flat = ""
        var inBreak = false
        for s in value.unicodeScalars {
            if s == "\r" || s == "\n" {
                if !inBreak { flat += " " }
                inBreak = true
            } else {
                flat.unicodeScalars.append(s)
                inBreak = false
            }
        }
        return flat.contains("\"") || flat.contains(",") ? "\"" + flat.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : flat
    }

    /// The mission's places as waypoints, in order: each LZ/PZ's target, the named points of each route of two places or more, and each
    /// local point.
    public static func waypoints(_ mission: JSONTree, lzs: Bool = true, routes: Bool = true, points: Bool = true) -> [Waypoint] {
        var found: [(label: String, description: String, at: LatLon, lz: Int?)] = []
        if lzs {
            for (i, diagram) in Loose.list(mission["lzs"]).enumerated() {
                guard let at = Loose.place(diagram["target"]) else { continue }
                let description = ["LZ/PZ", Loose.text(diagram["target"]?["mgrs"])].filter { !$0.isEmpty }.joined(separator: " · ")
                found.append((Loose.text(diagram["name"]).nonEmpty ?? "LZ", description, at, i))
            }
        }
        if routes {
            for set in Loose.list(mission["routeSets"]) {
                for (r, route) in Loose.list(set["routes"]).enumerated() {
                    let all = Loose.list(route["points"])
                    if all.filter({ Loose.place($0) != nil }).count < 2 { continue }
                    for (i, p) in all.enumerated() {
                        guard let at = Loose.place(p), p["kind"]?.stringValue == "amps" else { continue }
                        let description = [Loose.text(route["name"]).nonEmpty ?? "ROUTE \(r + 1)", Loose.text(p["ptType"])].filter {
                            !$0.isEmpty
                        }
                        .joined(separator: " · ")
                        found.append((Loose.text(p["name"]).nonEmpty ?? "WP\(i + 1)", description, at, nil))
                    }
                }
            }
        }
        if points {
            for set in Loose.list(mission["pointSets"]) {
                for p in Loose.list(set["points"]) {
                    guard let at = Loose.place(p) else { continue }
                    let description = Loose.text(p["description"]).nonEmpty ?? Loose.text(p["group"]).nonEmpty ?? Loose.text(set["name"])
                    found.append((Loose.text(p["name"]), description, at, nil))
                }
            }
        }
        let names = waypointNames(found.map(\.label))
        return found.enumerated().map { i, w in Waypoint(name: names[i], description: w.description, lat: w.at.lat, lon: w.at.lon, lz: w.lz)
        }
    }

    /// ForeFlight's `user_waypoints.csv`: name, description, decimal degrees (west negative).
    public static func waypointsCsv(_ waypoints: [Waypoint]) -> String {
        "WAYPOINT_NAME,Description,Lat,Lon\n"
            + waypoints.map { "\($0.name),\(csvField($0.description)),\(JsNumber.toFixed($0.lat, 6)),\(JsNumber.toFixed($0.lon, 6))\n" }
            .joined()
    }

    /// The manifest, as JSON two spaces deep (`JSON.stringify(manifest, null, 2)`); its date has no milliseconds.
    public static func manifest(_ missionName: String, version: Int, now: Date) -> String {
        let seconds = (now.timeIntervalSince1970).rounded(.down)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: seconds))
        func two(_ v: Int?) -> String { String(format: "%02d", v ?? 0) }
        let date = "\(String(format: "%04d", c.year ?? 0))-\(two(c.month))-\(two(c.day))T\(two(c.hour)):\(two(c.minute)):\(two(c.second))Z"
        return "{\n  \"name\": \(JSONTree.string("EZ/PZ \(missionName)").serialized),\n  \"abbreviation\": \"EZPZ\",\n"
            + "  \"version\": \(version),\n  \"organizationName\": \"EZ/PZ\",\n  \"effectiveDate\": \"\(date)\"\n}\n"
    }

    // MARK: The mission

    private static func allPlaces(_ mission: JSONTree) -> [LatLon] {
        var out: [LatLon] = []
        for d in Loose.list(mission["lzs"]) {
            if let at = Loose.place(d["target"]) { out.append(at) }
            out += MissionKml.boundary(d)
        }
        for set in Loose.list(mission["routeSets"]) {
            for route in Loose.list(set["routes"]) { out += Loose.places(route["points"]) }
            for line in Loose.list(set["flots"]) + Loose.list(set["phaseLines"]) { out += Loose.places(line["points"]) }
        }
        for set in Loose.list(mission["pointSets"]) { out += Loose.places(set["points"]) }
        return out
    }

    /// The box round everything the mission draws, `marginKm` wider every way; nil for nothing.
    public static func extent(_ mission: JSONTree, marginKm: Double = 2) -> MissionKml.Box? {
        let all = allPlaces(mission)
        guard !all.isEmpty else { return nil }
        let south = all.map(\.lat).min()!
        let north = all.map(\.lat).max()!
        let west = all.map(\.lon).min()!
        let east = all.map(\.lon).max()!
        let dLat = marginKm * 1000 / 111320
        let dLon = marginKm * 1000 / (111320 * cos((south + north) / 2 * Double.pi / 180))
        return MissionKml.Box(south: south - dLat, west: west - dLon, north: north + dLat, east: east + dLon)
    }

    /// What can be sent, and how much of each: the sheet's counts.
    public static func contents(_ mission: JSONTree) -> Contents {
        let sets = Loose.list(mission["routeSets"])
        let routes = sets.flatMap { Loose.list($0["routes"]) }.filter { Loose.places($0["points"]).count >= 2 }
        let routePoints = routes.flatMap { Loose.list($0["points"]) }.filter { $0["kind"]?.stringValue == "amps" && Loose.place($0) != nil }
            .count
        return Contents(
            routes: routes.count, routePoints: routePoints,
            lzs: Loose.list(mission["lzs"]).filter { Loose.place($0["target"]) != nil }.count,
            lines: sets.reduce(0) { $0 + Loose.list($1["flots"]).count + Loose.list($1["phaseLines"]).count },
            points: Loose.list(mission["pointSets"]).reduce(0) { $0 + Loose.places($1["points"]).count })
    }

    private static func box(_ v: JSONTree?) -> MissionKml.Box? {
        guard let o = v?.objectValue else { return nil }
        return MissionKml.Box(
            south: Loose.num(o["south"]), west: Loose.num(o["west"]), north: Loose.num(o["north"]), east: Loose.num(o["east"]))
    }

    /// The pack's files, all under a folder named for the mission. `threatsKml` is the server's KML of the threats, put in as it comes.
    public static func files(
        _ mission: JSONTree, choices: Choices, threatsKml: String? = nil, attachments: [Attachment] = [], version: Int = 1, now: Date
    ) -> Pack {
        let name = Loose.text(mission["name"]).nonEmpty ?? "MISSION"
        let root = safeFileName(name)
        func layer(_ kind: String) -> String { "\(root)/layers/\(safeFileName("\(name) \(kind)")).kml" }
        var files = [File(path: "\(root)/manifest.json", text: manifest(name, version: version, now: now), bytes: nil)]
        var skipped: [String] = []
        func add(_ path: String, _ built: KmlFile?) {
            guard let built else { return }
            files.append(File(path: path, text: built.text, bytes: nil))
            skipped += built.skipped
        }
        let sets = Loose.list(mission["routeSets"])
        if choices.routes && sets.contains(where: { !Loose.list($0["routes"]).isEmpty }) {
            add(layer("Routes"), MissionKml.routes("\(name) Routes", mission["routeSets"]))
        }
        if choices.lzs && !Loose.list(mission["lzs"]).isEmpty {
            add(layer("LZs"), MissionKml.lzs("\(name) LZs", mission["lzs"], rotors: mission["rotors"]))
        }
        if choices.measures && sets.contains(where: { !Loose.list($0["flots"]).isEmpty || !Loose.list($0["phaseLines"]).isEmpty }) {
            add(layer("Control measures"), MissionKml.measures("\(name) Control measures", mission["routeSets"]))
        }
        if let threatsKml, !threatsKml.isEmpty { files.append(File(path: layer("Threats"), text: threatsKml, bytes: nil)) }
        if choices.grid {
            if let grid = MissionKml.grid(nil, box(mission["grid"]) ?? extent(mission)) {
                add("\(root)/layers/\(safeFileName(grid.name ?? "MGRS")).kml", grid)
            } else {
                skipped.append("The MGRS grid: the mission's area is too large for one")
            }
        }
        let waypoints = waypoints(mission, lzs: choices.lzs, routes: choices.routes, points: choices.points)
        if !waypoints.isEmpty { files.append(File(path: "\(root)/navdata/user_waypoints.csv", text: waypointsCsv(waypoints), bytes: nil)) }
        for doc in attachments {
            if let waypoint = waypoints.first(where: { $0.lz == doc.lz }) {
                files.append(File(path: "\(root)/navdata/\(waypoint.name)\(safeFileName(doc.title)).PDF", text: nil, bytes: doc.bytes))
            }
        }
        return Pack(root: root, files: files, skipped: skipped, waypoints: waypoints)
    }
}
