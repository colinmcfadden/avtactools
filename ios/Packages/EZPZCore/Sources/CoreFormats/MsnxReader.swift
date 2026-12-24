import CoreJS
import CoreModel
import Foundation

/// Reads an AMPS mission (`.msnx`) into the routes and plans the app works with.
///
/// A `.msnx` is a zip of XML documents. This is a port of `parseMsnxFile` in `frontend/src/feature/msnxImport/parseMsnx.js`, held to
/// `contracts/fixtures/msnx`, which includes missions the web app itself exported.
///
/// - `points.xml` says what each point *is*; the GPX gives the route order and positions; `segments.xml` ties a route to its legs;
///   `legs.xml` carries each leg's airspeed and wind.
/// - `legs.xml` is most of the file (tens of MB in a real mission) and the app wants three short values per leg, so it is read as
///   bytes and never built into a DOM.
///
/// These files arrive by email and AirDrop, so the reader does not trust them: DTDs and entities are refused (an external entity
/// could read a file off the device), and the zip is read with a size limit (a hostile archive could expand to gigabytes).
public enum MsnxReader {
    private static let gpx = "mission.gpx"
    private static let points = "mission/points.xml"
    private static let legs = "mission/legs.xml"
    private static let segments = "mission/segments.xml"
    // Optional: present in real AMPS missions, absent from hand-built ones.
    private static let vehicles = "mission/vehicles.xml"

    private static let required = [gpx, points, legs, segments]
    private static let wanted = required + [vehicles]

    /// Most one part may expand to. A real `legs.xml` is a few tens of MB.
    public static let defaultMaxPartBytes = 256 * 1024 * 1024

    /// `^RP\d*$`, case-insensitive.
    private static let releasePoint = AsciiPattern(.words(["RP"], group: nil), .run(.digits, min: 0, max: .max, group: nil))
    /// `^(LZ|PZ)`, case-insensitive.
    private static let target = AsciiPattern(.words(["LZ", "PZ"], group: nil))

    public static func read(_ bytes: Data, maxPartBytes: Int = defaultMaxPartBytes) throws(FormatError) -> Mission {
        try read(bytes, maxPartBytes: maxPartBytes, hardened: true)
    }

    /// `hardened` false stands in for an XML runtime with no protections of its own (Android's knows none of the feature flags), so the
    /// check that must hold everywhere, the text check, can be tested alone.
    static func read(_ bytes: Data, maxPartBytes: Int, hardened: Bool) throws(FormatError) -> Mission {
        let parts = try MsnxZip.read(
            bytes, maxPartBytes: maxPartBytes, wanted: { name in wanted.contains { same($0, name) } }, skipDirectories: true)
        var part: [String: [UInt8]] = [:]
        for name in required {
            guard let data = parts[name] else {
                throw FormatError("This doesn't look like a valid .msnx mission file (missing expected mission data).")
            }
            part[name] = Array(data)
        }
        let aircraft = readAircraft(bytes: parts[vehicles].map { Array($0) })

        let legPlan = legPlanData(bytes: part[legs]!)
        let gpxDoc = try parseXml(part[gpx]!, "mission.gpx", hardened: hardened)
        let pointsDoc = try parseXml(part[points]!, "points.xml", hardened: hardened)
        let segmentsDoc = try parseXml(part[segments]!, "segments.xml", hardened: hardened)

        let rteElements = MsnxXml.elements(gpxDoc, "rte")
        if rteElements.isEmpty { throw FormatError("No routes found in this mission file.") }

        let pointInfo = buildPointInfo(pointsDoc)
        // Index points.xml once for every route, rather than re-walking it per route.
        var pointById: [UTF16Key: XmlNode] = [:]
        for el in MsnxXml.elements(pointsDoc, "point") {
            guard let id = directChild(el, "id")?.textContent else { continue }
            pointById[UTF16Key(id)] = el
        }

        let routes = rteElements.enumerated().map { routeIndex, rte in
            let name = nonEmpty(childText(rte, "name")) ?? "Unnamed Route"
            let segmentId = nonEmpty(MsnxXml.descendants(rte, "msnx:segment").first?.getAttribute("msnx:id"))

            let routePoints = MsnxXml.descendants(rte, "rtept").enumerated().map { index, rtept in
                let eleText = childText(rtept, "ele")
                let pointName = childText(rtept, "name")
                let id = nonEmpty(MsnxXml.descendants(rtept, "msnx:point").first?.getAttribute("msnx:id"))
                let info = id.flatMap { pointInfo[UTF16Key($0)] }
                return RoutePoint(
                    id: id,
                    // `id` is AMPS's identifier and is legitimately absent on some legacy or geometry-only GPX points; keep a
                    // stable identity of our own so several anonymous points are not all "null".
                    uiId: id ?? "msnx-point-\(segmentId ?? String(routeIndex))-\(index)",
                    lat: AmpsParse.jsParseFloat(rtept.getAttribute("lat")),
                    lon: AmpsParse.jsParseFloat(rtept.getAttribute("lon")),
                    // points.xml is the authority on what a point IS; the name-based role is a fallback for rendering older data.
                    // AMPS writes calculated serpentine geometry two ways: as points flagged CalcPtSerpentine, or as bare rtepts
                    // with no extensions at all. Neither is a plannable point.
                    kind: info?.kind ?? (id != nil ? nil : RoutePoint.kindShaping),
                    ptType: info?.ptType,
                    name: pointName,
                    ele: eleText.isEmpty ? nil : AmpsParse.jsParseFloat(eleText),
                    role: classifyPoint(pointName, index)
                )
            }

            let (plan, elevations) = buildRoutePlan(segmentsDoc, routePoints, segmentId, pointById, legPlan)
            return MissionRoute(name: name, segmentId: segmentId, points: routePoints, plan: plan, elevations: elevations)
        }
        return Mission(routes: routes, aircraft: aircraft)
    }

    /// The airframe a mission was planned for, or nil when the file carries no vehicle data.
    static func readAircraft(_ vehiclesText: String?) -> MissionAircraft? {
        readAircraft(bytes: vehiclesText.map { Array($0.utf8) })
    }

    /// `<vehicledescription>([\s\S]*?)</vehicledescription>`, case-insensitive, over the part's bytes.
    private static func readAircraft(bytes: [UInt8]?) -> MissionAircraft? {
        guard let bytes, !bytes.isEmpty else { return nil }
        let lower = bytes.map(asciiLower)
        let open = Array("<vehicledescription>".utf8)
        guard let start = indexOf(open, in: lower),
            let end = indexOf(Array("</vehicledescription>".utf8), in: lower, from: start + open.count)
        else { return nil }
        let description = Js.trim(utf8Text(bytes[(start + open.count)..<end]))
        if description.isEmpty { return nil }
        let last = description.split(separator: ":", omittingEmptySubsequences: false).last.map(String.init) ?? description
        return MissionAircraft(description: description, designation: nonEmpty(Js.trim(last)))
    }

    private static func classifyPoint(_ name: String, _ index: Int) -> String {
        if index == 0 { return "start" }
        let stripped = removingPrefix(name, ".")
        if releasePoint.matchesWhole(stripped) { return "release" }
        if target.matchesStart(stripped) { return "target" }
        return "waypoint"
    }

    private struct PointInfo {
        let kind: String?
        let ptType: String?
    }

    /// What each point in points.xml is: `PtType` separates real AMPS route points (turn, IP, target, STTO) from calculation-only
    /// shaping points (CalcPt..., IsCalcPt).
    private static func buildPointInfo(_ points: XmlDocument) -> [UTF16Key: PointInfo] {
        var map: [UTF16Key: PointInfo] = [:]
        for point in MsnxXml.elements(points, "point") {
            guard let id = nonEmpty(directChild(point, "id")?.textContent) else { continue }
            let ptTypeValue = itemValue(point, "PtType") ?? ""
            let isCalc = same(itemValue(point, "IsCalcPt"), "True") || starts(ptTypeValue, "CalcPt")
            var kind: String?
            var ptType: String?
            if isCalc {
                kind = RoutePoint.kindShaping
            } else if !ptTypeValue.isEmpty {
                kind = RoutePoint.kindAmps
                // RtePtTurn, RtePtSTTO, anything unrecognised: a turn point.
                ptType = starts(ptTypeValue, "RtePtIP") ? "ip" : starts(ptTypeValue, "RtePtTarget") ? "target" : "turn"
            }
            map[UTF16Key(id)] = PointInfo(kind: kind, ptType: ptType)
        }
        return map
    }

    /// The first `<item>` under `el` whose `<key>` is exactly `key`: its `attribute/value` text, or nil. The first match decides,
    /// even when it has no value: as in the web.
    private static func itemValue(_ el: XmlNode, _ key: String) -> String? { MsnxXml.getItemValue(el, key) }

    struct LegPlan: Equatable, Sendable {
        let endpt: String?
        let airspeed: String?
        let wind: String?
    }

    /// Each leg's end point, airspeed and wind, taken from the `legs.xml` text. The same answer a DOM walk would give, without building
    /// a DOM of the largest part of the file.
    static func legPlanData(_ legsText: String) -> [UTF16Key: LegPlan] { legPlanData(bytes: Array(legsText.utf8)) }

    static func legPlanData(bytes: [UInt8]) -> [UTF16Key: LegPlan] {
        var byId: [UTF16Key: LegPlan] = [:]
        let open = Array("<leg>".utf8)
        let close = Array("</leg>".utf8)
        var cursor = 0
        // `<leg>([\s\S]*?)</leg>`, each match after the last.
        while let start = indexOf(open, in: bytes, from: cursor) {
            guard let end = indexOf(close, in: bytes, from: start + open.count) else { break }
            let chunk = Array(bytes[(start + open.count)..<end])
            cursor = end + close.count
            guard let id = element(chunk, "id"), !id.isEmpty else { continue }
            byId[UTF16Key(id)] = LegPlan(
                endpt: element(chunk, "endpt"), airspeed: value(chunk, "AirspeedValue"), wind: value(chunk, "CruiseWind"))
        }
        return byId
    }

    /// `<tag>([^<]*)</tag>`, found anywhere in `chunk`: the first `<tag>` whose text runs to its own close with no `<` in between.
    private static func element(_ chunk: [UInt8], _ tag: String) -> String? {
        let open = Array("<\(tag)>".utf8)
        let close = Array("</\(tag)>".utf8)
        var from = 0
        while let at = indexOf(open, in: chunk, from: from) {
            if let text = textUpTo(close, chunk, at + open.count) { return text }
            from = at + 1
        }
        return nil
    }

    /// `<key>KEY</key>[\s\S]*?<value>([^<]*)</value>`: the first `<value>` after the key's first appearance whose text runs to its close.
    private static func value(_ chunk: [UInt8], _ key: String) -> String? {
        guard let keyAt = indexOf(Array("<key>\(key)</key>".utf8), in: chunk) else { return nil }
        let open = Array("<value>".utf8)
        var from = keyAt + key.utf8.count + 11
        while let at = indexOf(open, in: chunk, from: from) {
            if let text = textUpTo(Array("</value>".utf8), chunk, at + open.count) { return text }
            from = at + 1
        }
        return nil
    }

    /// The text from `from` to `close` when no `<` comes before it (`[^<]*` then the close), else nil.
    private static func textUpTo(_ close: [UInt8], _ chunk: [UInt8], _ from: Int) -> String? {
        var i = from
        while i < chunk.count, chunk[i] != 0x3C { i += 1 }
        guard i + close.count <= chunk.count, Array(chunk[i..<(i + close.count)]) == close else { return nil }
        return utf8Text(chunk[from..<i])
    }

    /// Rebuilds the inline plan (per-point altitudes and clock, per-leg airspeed and wind as "to" values on the arriving point) and the
    /// ground elevations from a mission's points.xml, legs.xml and segments.xml, so an imported route drives the same plan editor a
    /// sketched route does.
    private static func buildRoutePlan(
        _ segments: XmlDocument, _ routePoints: [RoutePoint], _ segmentId: String?, _ pointById: [UTF16Key: XmlNode],
        _ legPlan: [UTF16Key: LegPlan]
    ) -> (RoutePlan, OrderedMap<Double>) {
        var plan = RoutePlan.forAircraft()
        var perPoint = OrderedMap<PointOverride>()
        var elevations = OrderedMap<Double>()
        let ampsPoints = routePoints.filter { !same($0.kind, RoutePoint.kindShaping) && !($0.id ?? "").isEmpty }

        var firstAltitude: AltitudeSetting?
        var clockByPoint = OrderedMap<AmpsParse.Clock>()
        for p in ampsPoints {
            let id = p.id!
            guard let el = pointById[UTF16Key(id)] else { continue }

            if let groundM = AmpsParse.meters(itemValue(el, "Elevation")) { elevations[id] = AmpsParse.feetFromMeters(groundM) }

            // CmdAlt is the planned altitude, in metres MSL.
            if let mslM = AmpsParse.meters(itemValue(el, "CmdAlt")) {
                let altitude = AltitudeSetting(AmpsParse.feetFromMeters(mslM), AltitudeSetting.refMsl)
                var override = perPoint[id] ?? PointOverride()
                override.altitude = altitude
                perPoint[id] = override
                if firstAltitude == nil { firstAltitude = altitude }
            }

            if let clock = AmpsParse.clock(itemValue(el, "CmdClockTime")) { clockByPoint[id] = clock }
        }
        if let firstAltitude { plan.altitude = firstAltitude }

        // TOT / clock detection: with no time on target, AMPS leaves every point sharing one midnight placeholder. A real timing plan,
        // including one this app exported, gives the points distinct clock times, so treat that as an anchored plan and pin it to the
        // first point (the rolling times recompute the rest identically whichever point holds it).
        if Set(clockByPoint.values.map { UTF16Key("\($0.date)T\($0.time)") }).count >= 2 {
            if let anchorId = ampsPoints.first(where: { clockByPoint.has($0.id!) })?.id, let anchor = clockByPoint[anchorId] {
                var override = perPoint[anchorId] ?? PointOverride()
                override.clock = anchor.time
                perPoint[anchorId] = override
                plan.date = anchor.date
            }
        }

        // Per-leg airspeed and wind, assigned to the leg's arrival point.
        let segmentEl = MsnxXml.elements(segments, "segment").first { same(directChild($0, "id")?.textContent, segmentId) }
        let legIds = segmentEl.flatMap { directChild($0, "legs") }.map { MsnxXml.directChildren($0, "id").map(\.textContent) } ?? []

        var firstAirspeed: Airspeed?
        var firstWind: Wind?
        for legId in legIds {
            guard let leg = legPlan[UTF16Key(legId)], let endId = nonEmpty(leg.endpt) else { continue }
            if let airspeed = AmpsParse.airspeed(leg.airspeed) {
                var override = perPoint[endId] ?? PointOverride()
                override.airspeed = airspeed
                perPoint[endId] = override
                if firstAirspeed == nil { firstAirspeed = airspeed }
            }
            if let wind = AmpsParse.wind(leg.wind) {
                var override = perPoint[endId] ?? PointOverride()
                override.wind = wind
                perPoint[endId] = override
                if firstWind == nil { firstWind = wind }
            }
        }
        if let firstAirspeed { plan.airspeed = firstAirspeed }
        if let firstWind { plan.wind = firstWind }

        plan.perPoint = perPoint
        return (plan, elevations)
    }

    // MARK: The XML, which is untrusted

    /// Strips a BOM and any leading XML declaration (the declaration is optional, and files exported by earlier builds of the web app
    /// carried a doubled one, which is invalid XML), then parses. A document with a DTD or an entity is refused outright.
    private static func parseXml(_ bytes: [UInt8], _ label: String, hardened: Bool) throws(FormatError) -> XmlDocument {
        let sanitized = Array(bytes[withoutProlog(bytes)...])
        if containsIgnoringASCIICase(sanitized, "<!DOCTYPE") || containsIgnoringASCIICase(sanitized, "<!ENTITY") {
            throw FormatError("Failed to parse \(label) in this mission file.")
        }
        guard let doc = MsnxXml.build(sanitized, resolveExternalEntities: !hardened) else {
            throw FormatError("Failed to parse \(label) in this mission file.")
        }
        return doc
    }

    /// Where the text starts once `^\u{FEFF}?(?:\s*<\?xml[^>]*\?>)+\s*` is taken off (JavaScript's `\s`, so no-break and Unicode
    /// spaces count). With no declaration nothing is taken, not even the mark.
    static func withoutProlog(_ bytes: [UInt8]) -> Int {
        var at = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        var matched = false
        let declaration = Array("<?xml".utf8)
        while true {
            let next = skipSpaces(bytes, at)
            guard next + declaration.count <= bytes.count, Array(bytes[next..<(next + declaration.count)]) == declaration,
                let close = indexOf([0x3E], in: bytes, from: next + declaration.count), bytes[close - 1] == 0x3F,
                close - 1 >= next + declaration.count
            else { break }
            at = close + 1
            matched = true
        }
        return matched ? skipSpaces(bytes, at) : 0
    }

    /// Past JavaScript's white space from `i`, read as UTF-8.
    private static func skipSpaces(_ bytes: [UInt8], _ start: Int) -> Int {
        var i = start
        while i < bytes.count {
            let b = bytes[i]
            var length = 1
            var scalar: Unicode.Scalar?
            if b < 0x80 {
                scalar = Unicode.Scalar(b)
            } else {
                length = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : 2
                guard i + length <= bytes.count else { return i }
                var decoder = UTF8()
                var iterator = bytes[i..<(i + length)].makeIterator()
                if case .scalarValue(let s) = decoder.decode(&iterator) { scalar = s }
            }
            guard let scalar, Js.isSpace(scalar) else { return i }
            i += length
        }
        return i
    }

    // MARK: DOM helpers, with the semantics of the DOM the web uses

    private static func directChild(_ el: XmlNode, _ tag: String) -> XmlNode? { MsnxXml.findDirectChild(el, tag) }

    /// The child's text, trimmed as the web trims it (`textContent.trim()`), or empty text when there is no such child.
    private static func childText(_ el: XmlNode, _ tag: String) -> String { directChild(el, tag).map { Js.trim($0.textContent) } ?? "" }

    private static func nonEmpty(_ text: String?) -> String? { (text ?? "").isEmpty ? nil : text }
}
