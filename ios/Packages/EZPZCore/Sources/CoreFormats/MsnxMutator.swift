import CoreJS
import CoreModel
import CorePlanning
import Foundation

/// Writes a person's edits to an imported AMPS mission back into **the file it came from**, the way the web does (`mutateMsnx.js`):
/// the `.msnx` stays the saved document, so everything AMPS keeps in it that this app never reads (the vehicle model, the calculation
/// blobs of every leg) survives untouched.
///
/// It is given the original file and the routes as they are now (`rewrite`), and works out what changed by reading the original again:
/// a point that moved or was renamed is patched in `points.xml` and the GPX (a serpentine point also in its leg's trackpoints), a
/// point that is new is spliced onto the leg it was put on (which is split in two), and a route whose plan changed has its altitudes,
/// elevations and clock times written into its points and its airspeeds and winds into its legs. Comparing with the original, rather
/// than recording edits, means a file that is saved again and again always ends as "the original plus the difference", and nothing
/// needs undoing.
///
/// What it does not do, as on the web: remove a point or a route from the file, change a point's kind, or recalculate (the cloned point
/// and leg keep the calculated data they were copied with, "to be recalculated in AMPS").
///
/// **Not like the web:** the web writes every route's plan on every export. Here a plan is written only for a route whose plan, ground
/// elevations or points changed. The plan is kept in feet and rounded, so writing it back unchanged would quietly round every altitude
/// in a file that was only opened.
///
/// The small parts (`points.xml`, `segments.xml`, the GPX) go through the small DOM; `legs.xml`, which is most of the file, is edited as
/// text (`LegsText`).
public enum MsnxMutator {
    private static let gpxPart = "mission.gpx"
    private static let pointsPart = "mission/points.xml"
    private static let legsPart = "mission/legs.xml"
    private static let segmentsPart = "mission/segments.xml"
    private static let gpxNS = "http://www.topografix.com/GPX/1/1"

    /// The name a point made by inserting one on a leg is given, as the web does.
    public static let newPointName = ".NEWPT"

    private typealias X = MsnxXml

    /// The mission `original` with `current` written into it, as zip bytes.
    ///
    /// - Parameters:
    ///   - current: the routes as they stand, in the file's order. A point of one whose id is not in the file is a point to insert; it
    ///     goes after the point before it.
    ///   - newId: names the legs made by splitting (the inserted points are named by the caller, so that the same id is on screen and
    ///     in the file).
    /// Throws if the file cannot be read, or its routes are no longer the ones `current` holds.
    public static func rewrite(
        _ original: Data,
        _ current: [MissionRoute],
        newId: () -> String = { UUID().uuidString.lowercased() },
        today: LocalDate = .today(),
        maxPartBytes: Int = MsnxReader.defaultMaxPartBytes
    ) throws(FormatError) -> Data {
        let base = try MsnxReader.read(original, maxPartBytes: maxPartBytes).routes
        if base.count != current.count || base.indices.contains(where: { !same(base[$0].segmentId, current[$0].segmentId) }) {
            throw FormatError("The routes of this mission no longer match its file, so the changes cannot be written into it.")
        }
        // Every entry, in order, each read up to the bound: the file comes from anyone.
        var entries = try MsnxZip.read(original, maxPartBytes: maxPartBytes, skipDirectories: false)
        func part(_ name: String) throws(FormatError) -> Data {
            guard let data = entries[name] else {
                throw FormatError("This doesn't look like a valid .msnx mission file (missing \(name)).")
            }
            return data
        }

        let docs = Docs(
            gpx: try X.parse(utf8Text(try part(gpxPart)), gpxPart),
            points: try X.parse(utf8Text(try part(pointsPart)), pointsPart),
            segments: try X.parse(utf8Text(try part(segmentsPart)), segmentsPart),
            legs: LegsText(Array(try part(legsPart)))
        )
        for i in base.indices { try edit(docs, base[i], current[i], newId, today) }

        entries[gpxPart] = X.serialize(docs.gpx, MsnxWriter.gpxDecl, bom: false)
        entries[pointsPart] = X.serialize(docs.points, MsnxWriter.decl, bom: true)
        entries[segmentsPart] = X.serialize(docs.segments, MsnxWriter.decl, bom: true)
        entries[legsPart] = docs.legs.build()
        return try MsnxZip.write(entries)
    }

    private final class Docs {
        let gpx: XmlDocument
        let points: XmlDocument
        let segments: XmlDocument
        let legs: LegsText
        /// `points.xml`'s points by id, and the GPX route points by the point they hold: found once, kept up to date as points are added.
        var pointById: [UTF16Key: XmlNode] = [:]
        var rteptById: [UTF16Key: XmlNode] = [:]

        init(gpx: XmlDocument, points: XmlDocument, segments: XmlDocument, legs: LegsText) {
            self.gpx = gpx
            self.points = points
            self.segments = segments
            self.legs = legs
            for p in X.descendants(points.root, "point") {
                if let id = X.findDirectChild(p, "id")?.textContent, pointById[UTF16Key(id)] == nil { pointById[UTF16Key(id)] = p }
            }
            for r in X.descendants(gpx.root, "rtept") {
                if let id = X.descendants(r, "msnx:point").first?.getAttribute("msnx:id"), !id.isEmpty, rteptById[UTF16Key(id)] == nil {
                    rteptById[UTF16Key(id)] = r
                }
            }
        }

        func point(_ id: String?) -> XmlNode? { id.flatMap { pointById[UTF16Key($0)] } }
        func rtept(_ id: String?) -> XmlNode? { id.flatMap { rteptById[UTF16Key($0)] } }
    }

    private static func edit(
        _ docs: Docs, _ base: MissionRoute, _ current: MissionRoute, _ newId: () -> String, _ today: LocalDate
    )
        throws(FormatError)
    {
        var baseById: [UTF16Key: RoutePoint] = [:]
        for p in base.points { if let id = p.id { baseById[UTF16Key(id)] = p } }

        // 1. Points that moved or were renamed.
        for point in current.points {
            guard let id = point.id, let before = baseById[UTF16Key(id)] else { continue }
            if point.lat != before.lat || point.lon != before.lon { updateCoordinate(docs, id, point.lat, point.lon) }
            if let name = point.name, !same(name, before.name) { updateName(docs, id, name) }
        }

        // 2. Points that are new: each goes after the point before it, which is in the file by then (a point inserted a moment ago
        // counts).
        var working = base.points
        var inserted = false
        for (index, point) in current.points.enumerated() {
            guard let id = point.id, baseById[UTF16Key(id)] == nil else { continue }
            guard index > 0 else { throw FormatError("A point cannot be put before the start of a route.") }
            let after = current.points[index - 1]
            guard let at = working.firstIndex(where: { same($0.id, after.id) }) else {
                throw FormatError("A new point was put after a point that is not in the file.")
            }
            try insertAfter(docs, current.segmentId, working, at, point, newId)
            working.insert(point, at: at + 1)
            inserted = true
        }

        // 3. The plan, only when it changed (see the type's comment).
        if inserted || current.plan != base.plan || current.elevations != base.elevations { applyPlan(docs, current, today) }
    }

    // MARK: Moving and naming

    private static func updateCoordinate(_ docs: Docs, _ pointId: String, _ lat: Double, _ lon: Double) {
        if let rtept = docs.rtept(pointId) {
            rtept.setAttribute("lat", JsNumber.toText(lat))
            rtept.setAttribute("lon", JsNumber.toText(lon))
        }
        let newCoord = X.formatCoordinate(lat, lon)
        guard let pointEl = docs.point(pointId), let valueEl = X.findCoordinateValueEl(pointEl) else { return }
        let oldCoord = valueEl.textContent
        X.setText(valueEl, newCoord)
        // A serpentine display point mirrors a trackpoint in its leg: the geometry AMPS calculates from.
        if !same(oldCoord, newCoord) { docs.legs.swapTrackpoint(oldCoord, newCoord) }
    }

    private static func updateName(_ docs: Docs, _ pointId: String, _ name: String) {
        if let pointEl = docs.point(pointId) {
            X.setItemValue(pointEl, "PtNameFix", name)
            X.setItemValue(pointEl, "PtDesc", name)
        }
        if let rtept = docs.rtept(pointId), let nameEl = X.descendants(rtept, "name").first { X.setText(nameEl, name) }
    }

    // MARK: Inserting a point on a leg

    private struct SegmentLeg {
        let id: String
        let start: String?
        let end: String?
        let idEl: XmlNode
    }

    private static func segmentLegs(_ docs: Docs, _ segmentId: String?) throws(FormatError) -> (XmlNode, [SegmentLeg]) {
        guard
            let segment = X.descendants(docs.segments.root, "segment").first(where: {
                same(X.findDirectChild($0, "id")?.textContent, segmentId)
            }),
            let list = X.findDirectChild(segment, "legs")
        else { throw FormatError("Couldn't find this route's segment data.") }
        let legs = X.directChildren(list, "id").map {
            SegmentLeg(id: $0.textContent, start: docs.legs.startOf($0.textContent), end: docs.legs.endOf($0.textContent), idEl: $0)
        }
        return (list, legs)
    }

    /// Puts `point` after the one at `index` of `route`, on the leg between the real points either side of it. Many of a route's points
    /// are not leg vertices (serpentine shaping, command-only duplicates): the whole wiggle can be one leg between two named points, so
    /// this walks outward to the nearest real vertices and splits the leg that joins them. The leg graph does not care where among the
    /// cosmetic points the new one sits in the GPX, so it goes right after `index`'s.
    private static func insertAfter(
        _ docs: Docs, _ segmentId: String?, _ route: [RoutePoint], _ index: Int, _ point: RoutePoint, _ newId: () -> String
    ) throws(FormatError) {
        guard let newPointId = point.id else { throw FormatError("A new point needs an id.") }
        let (legsList, legs) = try segmentLegs(docs, segmentId)
        var vertices = Set<UTF16Key>()
        for leg in legs {
            if let start = leg.start { vertices.insert(UTF16Key(start)) }
            if let end = leg.end { vertices.insert(UTF16Key(end)) }
        }
        func isVertex(_ p: RoutePoint) -> Bool { p.id.map { vertices.contains(UTF16Key($0)) } ?? false }

        var a = index
        var c = index + 1
        if c > route.count - 1 { throw FormatError("Couldn't find a route segment near this location to split.") }
        while a > 0 && !isVertex(route[a]) { a -= 1 }
        while c < route.count - 1 && !isVertex(route[c]) { c += 1 }
        let pointA = route[a]
        let pointC = route[c]
        guard let leg = legs.first(where: { same($0.start, pointA.id) && same($0.end, pointC.id) }) else {
            throw FormatError(
                "Couldn't find the connecting leg between these two points — this spot on the line may not be directly editable.")
        }

        let newLegId = newId()
        // 1. The leg is split: a copy runs from the new point to C, and the original now stops at the new point.
        docs.legs.splitLeg(leg.id, newLegId, newPointId)

        // 2. The new leg joins the segment's ordered legs, right after the one it was split from.
        let newLegIdEl = XmlNode.element("id")
        X.setText(newLegIdEl, newLegId)
        legsList.insert(newLegIdEl, before: leg.idEl.nextSibling)

        // 3. The new point is a copy of a plain one: the first with exactly one command, else any with an id.
        let templateId =
            route.lazy.compactMap { p -> String? in
                guard let id = p.id, let el = docs.point(id), countCommands(el) == 1 else { return nil }
                return id
            }.first ?? route.lazy.compactMap(\.id).first
        guard let templateEl = docs.point(templateId) else {
            throw FormatError("Couldn't find a point template to clone for the new point.")
        }
        let pointEl = X.clone(templateEl)
        if let id = X.findDirectChild(pointEl, "id") { X.setText(id, newPointId) }
        if let incoming = X.findDirectChild(pointEl, "incominglegs") { MsnxWriter.setIdList(incoming, [leg.id]) }
        if let outgoing = X.findDirectChild(pointEl, "outgoinglegs") { MsnxWriter.setIdList(outgoing, [newLegId]) }
        if let coordinate = X.findCoordinateValueEl(pointEl) { X.setText(coordinate, X.formatCoordinate(point.lat, point.lon)) }
        X.setItemValue(pointEl, "PtDbLookup", "")
        X.setItemValue(pointEl, "PtNameFix", newPointName)
        X.setItemValue(pointEl, "PtDesc", "")
        templateEl.parent?.append(pointEl)
        docs.pointById[UTF16Key(newPointId)] = pointEl

        // 4. C's incoming leg is now the new one.
        if let cEl = docs.point(pointC.id), let incoming = X.findDirectChild(cEl, "incominglegs") {
            for idEl in X.directChildren(incoming, "id") where same(idEl.textContent, leg.id) { X.setText(idEl, newLegId) }
        }

        // 5. A matching route point in the GPX, right after the one the person put it after.
        let anchor = route[index]
        let anchorRtept = docs.rtept(anchor.id)
        let templateRtept = docs.rtept(templateId)
        let rtept = XmlNode.element("rtept", namespace: gpxNS)
        rtept.setAttribute("lat", JsNumber.toText(point.lat))
        rtept.setAttribute("lon", JsNumber.toText(point.lon))
        rtept.append(withText(XmlNode.element("ele", namespace: gpxNS), JsNumber.toText(point.ele ?? anchor.ele ?? 0)))
        rtept.append(withText(XmlNode.element("name", namespace: gpxNS), newPointName))
        let extensions = XmlNode.element("extensions", namespace: gpxNS)
        let msnxPoint = XmlNode.element("msnx:point", namespace: X.msnxNS)
        msnxPoint.setAttribute("msnx:id", newPointId)
        let commands = XmlNode.element("msnx:commands", namespace: X.msnxNS)
        if let source = templateRtept, let c0 = X.descendants(source, "msnx:commands").first {
            for cmd in X.children(c0) { commands.append(cmd.clone()) }
        }
        msnxPoint.append(commands)
        extensions.append(msnxPoint)
        rtept.append(extensions)
        if let anchorRtept { anchorRtept.parent?.insert(rtept, before: anchorRtept.nextSibling) }
        docs.rteptById[UTF16Key(newPointId)] = rtept
    }

    private static func withText(_ el: XmlNode, _ text: String) -> XmlNode {
        X.setText(el, text)
        return el
    }

    private static func countCommands(_ pointEl: XmlNode) -> Int {
        X.descendants(pointEl, "key").count { same($0.textContent, "CmdTypeID") }
    }

    // MARK: The plan

    /// Writes a route's plan into its points (altitude, elevation, clock) and its legs (airspeed and wind, to the leg arriving at each
    /// point), as the sketch exporter does, so a re-exported mission carries the planning edits. AMPS recomputes what is derived when it
    /// calculates.
    private static func applyPlan(_ docs: Docs, _ route: MissionRoute, _ today: LocalDate) {
        let result = RouteCalc.computeRoutePlan(route.points, route.plan, elevationsFt: route.elevations, today: today)
        for rp in result.points {
            guard let pointEl = docs.point(rp.id) else { continue }
            X.setItemValue(pointEl, "PlanAltitudeValue", AmpsFormats.planAltitude(rp.value, rp.ref))
            if let msl = rp.mslFt {
                X.setItemValue(pointEl, "CmdAlt", AmpsFormats.cmdAlt(msl))
                X.setItemValue(pointEl, "CmdAltValid", "True")
            }
            if let ground = rp.groundFt { X.setItemValue(pointEl, "Elevation", AmpsFormats.elevation(ground)) }
            if let clock = rp.clockTime { X.setItemValue(pointEl, "CmdClockTime", AmpsFormats.clockTime(clock)) }
        }

        // No segment or no legs: the points were still updated above, as on the web.
        guard let legs = try? segmentLegs(docs, route.segmentId).1 else { return }
        var legByEnd: [UTF16Key: String] = [:]
        for leg in legs { if let end = leg.end, docs.legs.hasLeg(leg.id) { legByEnd[UTF16Key(end)] = leg.id } }
        for leg in result.legs {
            guard let legId = leg.toId.flatMap({ legByEnd[UTF16Key($0)] }) else { continue }
            docs.legs.setItemValue(legId, "AirspeedValue", AmpsFormats.airspeed(leg.airspeed))
            let wind = AmpsFormats.wind(leg.wind.dirTrue, leg.wind.speedKts)
            docs.legs.setItemValue(legId, "CruiseWind", wind)
            docs.legs.setItemValue(legId, "ClimbDescentWind", wind)
        }
    }
}
