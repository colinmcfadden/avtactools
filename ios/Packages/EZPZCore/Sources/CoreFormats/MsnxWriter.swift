import CoreJS
import CoreModel
import CorePlanning
import Foundation

/// Builds an AMPS mission (`.msnx`) from sketched routes: a port of `buildSketchMsnxZip` in
/// `frontend/src/feature/msnxImport/createMsnx.js`, held to the files the web itself exports (`contracts/fixtures/msnx/sketch-*.msnx`).
///
/// It takes the bundled template (an AMPS-authored mission) apart for its *prototypes* — one route, segment, leg, AMPS point,
/// serpentine point, GPX route and so on — empties every list, and rebuilds them from the sketches. Designated points become full AMPS
/// route points, and shaping points become serpentine geometry (a leg's trackpoints plus display points), the way Mission X encodes a
/// hand-shaped leg. What AMPS is given to plan with (airspeeds, altitudes, winds, ground elevations, clock times) is the app's own
/// plan; the rest of the performance data stays as the template had it, to be recalculated in AMPS.
///
/// **Identifiers.** Every route, segment, leg and point gets a fresh id from `newId`, and they are asked for in the web's order, so a
/// counter that hands out the same ids the web's test stub does gives the same file. That order is the contract: do not reorder a call
/// to `newId`.
///
/// The document is built with the small DOM (`MsnxXml`) and written by `MsnxXml.serialize`. The whole template is held in memory: a
/// template of tens of megabytes (the vehicle model is a zip entry and is copied through as bytes; `legs.xml` is the part that grows)
/// will want its first `<leg>` cut out before it is parsed. The bundled one is 1.1 MB.
public enum MsnxWriter {
    private static let gpxPart = "mission.gpx"
    private static let pointsPart = "mission/points.xml"
    private static let legsPart = "mission/legs.xml"
    private static let segmentsPart = "mission/segments.xml"
    private static let routesPart = "mission/routes.xml"
    private static let missionPart = "mission/mission.xml"
    private static let summaryPart = "mission/missionsummary.xml"
    private static let missionParts = [pointsPart, legsPart, segmentsPart, routesPart, missionPart, summaryPart]

    /// PtType vocabulary from Mission X (see the sample mission's points.xml).
    private static func ptTypeValue(_ ptType: String?) -> String {
        if same(ptType, "ip") { return "RtePtIP,Square.png:" }
        if same(ptType, "target") { return "RtePtTarget,Triangle.png:" }
        return "RtePtTurn,Circle.png:"
    }

    static let decl = "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
    static let gpxDecl = "<?xml version=\"1.0\"?>"

    /// The `.msnx` for `routes`, on `template`'s package, as zip bytes. `today` is the day a clock time falls on when a plan names none.
    /// Throws if the template is not one this can use, or a route has fewer than two designated points.
    public static func build(
        template: Data,
        routes: [SketchRoute],
        missionName: String,
        newId: () -> String = { UUID().uuidString.lowercased() },
        today: LocalDate = .today()
    ) throws(FormatError) -> Data {
        if routes.isEmpty { throw FormatError("There is no route to export.") }
        var entries: ZipParts
        do {
            entries = try MsnxZip.read(template, maxPartBytes: MsnxReader.defaultMaxPartBytes, skipDirectories: false)
        } catch {
            throw FormatError("The mission template is not a mission package.")
        }
        var docs: [String: XmlDocument] = [:]
        for path in [gpxPart] + missionParts {
            guard let bytes = entries[path] else { throw FormatError("The mission template is missing \(path).") }
            docs[path] = try MsnxXml.parse(utf8Text(bytes), path)
        }
        try build(docs, routes, missionName, newId, today)

        entries[gpxPart] = MsnxXml.serialize(docs[gpxPart]!, gpxDecl, bom: false)
        for path in missionParts { entries[path] = MsnxXml.serialize(docs[path]!, decl, bom: true) }
        return try MsnxZip.write(entries)
    }

    private typealias X = MsnxXml

    private static func build(
        _ docs: [String: XmlDocument], _ sketches: [SketchRoute], _ missionName: String, _ newId: () -> String, _ today: LocalDate
    ) throws(FormatError) {
        let gpxDoc = docs[gpxPart]!
        let pointsDoc = docs[pointsPart]!
        let legsDoc = docs[legsPart]!
        let segmentsDoc = docs[segmentsPart]!
        let routesDoc = docs[routesPart]!
        let summaryDoc = docs[summaryPart]!
        let missionDoc = docs[missionPart]!

        // --- prototypes (cloned before their containers are cleared) ---
        let routesRoot = try first(routesDoc, "routes")
        let routeProto = X.clone(try need(X.directChildren(routesRoot, "route").first, "a route", routesPart))

        let segmentsRoot = try first(segmentsDoc, "segments")
        let segmentProto = X.clone(try need(X.directChildren(segmentsRoot, "segment").first, "a segment", segmentsPart))

        let legsRoot = try first(legsDoc, "legs")
        let legProto = X.clone(try need(X.directChildren(legsRoot, "leg").first, "a leg", legsPart))

        let protoTrackpointSet = try X.requireChild(try X.requireChild(legProto, "commandbase"), "trackpointset")
        guard let trackpointItem = X.directChildren(protoTrackpointSet, "item").first else {
            throw FormatError("The mission template's leg has no trackpoint to clone.")
        }
        let trackpointItemProto = X.clone(trackpointItem)

        let pointsRoot = try first(pointsDoc, "points")
        let templatePoints = X.directChildren(pointsRoot, "point")
        let ampsPointProto = templatePoints.first { same(X.getItemValue($0, "IsCalcPt"), "False") }.map(X.clone)
        let calcPointProto = templatePoints.first { starts(X.getItemValue($0, "PtType") ?? "", "CalcPtSerpentine") }.map(X.clone)
        guard let ampsPointProto, let calcPointProto else { throw FormatError("The mission template is missing the point prototypes.") }
        let ampsPointProtoId = try X.requireChild(ampsPointProto, "id").textContent
        let calcPointProtoId = try X.requireChild(calcPointProto, "id").textContent

        let gpxRoot = try first(gpxDoc, "gpx")
        guard let rte = X.descendants(gpxRoot, "rte").first else { throw FormatError("The mission template's GPX has no route.") }
        let rteProto = X.clone(rte)
        func findProtoRtept(_ pointId: String) -> XmlNode? {
            X.descendants(rteProto, "rtept").first { same(X.descendants($0, "msnx:point").first?.getAttribute("msnx:id"), pointId) }
                .map(X.clone)
        }
        guard let rteptAmpsProto = findProtoRtept(ampsPointProtoId), let rteptCalcProto = findProtoRtept(calcPointProtoId) else {
            throw FormatError("The mission template's GPX is missing the prototype route points.")
        }

        let rootExtensions = try need(X.directChildren(gpxRoot, "extensions").first, "extensions", gpxPart)
        let msnxMission = try need(X.descendants(rootExtensions, "msnx:mission").first, "an msnx:mission", gpxPart)
        let manifestSegmentsEl = try need(X.directChildren(msnxMission, "msnx:segments").first, "msnx:segments", gpxPart)
        let manifestSegmentProto = X.clone(try need(X.children(manifestSegmentsEl).first, "a manifest segment", gpxPart))
        let manifestLegsEl = try need(X.directChildren(msnxMission, "msnx:legs").first, "msnx:legs", gpxPart)
        let manifestLegProto = X.clone(try need(X.children(manifestLegsEl).first, "a manifest leg", gpxPart))
        let manifestPointPlaceholderProto = X.descendants(manifestLegProto, "msnx:point").first.map(X.clone)

        let summaryRoutesRoot = try first(summaryDoc, "routes")
        let summaryRouteProto = X.clone(try need(X.directChildren(summaryRoutesRoot, "route").first, "a route", summaryPart))

        // --- clear all mission content; rebuild from the sketches ---
        for root in [routesRoot, segmentsRoot, legsRoot, pointsRoot, summaryRoutesRoot, manifestSegmentsEl, manifestLegsEl] {
            X.clearChildren(root)
        }
        for rte in X.descendants(gpxRoot, "rte") { rte.parent?.remove(rte) }

        var firstRouteId: String?
        var firstSegmentId: String?
        var firstPointId: String?

        for sketch in sketches {
            let (ampsPoints, legShaping) = try partition(sketch)

            // Planned performance data (airspeeds, altitudes, winds, TOT-anchored clock times), computed as the panel shows it. The
            // plan's points and legs are index-aligned with ampsPoints (the same shaping filter).
            let planResult = RouteCalc.computeRoutePlan(sketch.points, sketch.plan, elevationsFt: sketch.elevations, today: today)

            // The order of these calls is the web's: route, segment, each AMPS point, each leg, each leg's calc points.
            let routeId = newId()
            let segmentId = newId()
            let ampsIds = ampsPoints.map { _ in newId() }
            let legIds = legShaping.map { _ in newId() }
            // The command id of each AMPS point and leg, mirrored into the GPX manifest below; and each leg's calc point ids, for the
            // GPX route points.
            var ampsCmdIds: [String?] = []
            var legCmdInfo: [LegCommands] = []
            let calcIdsPerLeg = legShaping.map { shaping in shaping.map { _ in newId() } }

            if firstRouteId == nil {
                firstRouteId = routeId
                firstSegmentId = segmentId
                firstPointId = ampsIds[0]
            }

            func ampsName(_ p: RoutePoint, _ i: Int) -> String {
                if let name = p.name, !name.isEmpty { return name }
                return ".ACP\(i)"
            }

            // --- points.xml: AMPS points ---
            for (i, point) in ampsPoints.enumerated() {
                let el = X.clone(ampsPointProto)
                X.setText(try X.requireChild(el, "id"), ampsIds[i])
                let commandMap = regenerateCommandIds(el, newId)
                ampsCmdIds.append(commandMap.first?.new)
                setIdList(try X.requireChild(el, "incominglegs"), i > 0 ? [legIds[i - 1]] : [])
                setIdList(try X.requireChild(el, "outgoinglegs"), i < ampsPoints.count - 1 ? [legIds[i]] : [])
                if let coordinate = X.findCoordinateValueEl(el) { X.setText(coordinate, X.formatCoordinate(point.lat, point.lon)) }
                X.setItemValue(el, "PtNum", String(i + 1))
                X.setItemValue(el, "DtdID", ampsName(point, i))
                X.setItemValue(el, "PtNameFix", ampsName(point, i))
                X.setItemValue(el, "PtDesc", ampsName(point, i))
                X.setItemValue(el, "PtType", ptTypeValue(point.ptType))
                X.setItemValue(el, "PtDbLookup", "")
                X.setItemValue(el, "PtDesc", "")

                // Planned altitude, elevation and clock time. AMPS recomputes the derived values on Calc, but honours these as the plan
                // inputs.
                if i < planResult.points.count {
                    let planPoint = planResult.points[i]
                    X.setItemValue(el, "PlanAltitudeValue", AmpsFormats.planAltitude(planPoint.value, planPoint.ref))
                    if let msl = planPoint.mslFt {
                        X.setItemValue(el, "CmdAlt", AmpsFormats.cmdAlt(msl))
                        X.setItemValue(el, "CmdAltValid", "True")
                    }
                    if let ground = planPoint.groundFt { X.setItemValue(el, "Elevation", AmpsFormats.elevation(ground)) }
                    if let clock = planPoint.clockTime { X.setItemValue(el, "CmdClockTime", AmpsFormats.clockTime(clock)) }
                }
                pointsRoot.append(el)
            }

            // --- points.xml: serpentine calc points (display copies) ---
            for (legIndex, shaping) in legShaping.enumerated() {
                for (i, point) in shaping.enumerated() {
                    let el = X.clone(calcPointProto)
                    X.setText(try X.requireChild(el, "id"), calcIdsPerLeg[legIndex][i])
                    _ = regenerateCommandIds(el, newId)
                    if let coordinate = X.findCoordinateValueEl(el) { X.setText(coordinate, X.formatCoordinate(point.lat, point.lon)) }
                    X.setItemValue(el, "PtNameFix", ".Serpentine \(i + 1)")
                    X.setItemValue(el, "Elevation", "0 m User")
                    X.setItemValue(el, "MSLAltitude", "0 MM")
                    pointsRoot.append(el)
                }
            }

            // --- legs.xml ---
            for (i, legId) in legIds.enumerated() {
                let el = X.clone(legProto)
                X.setText(try X.requireChild(el, "id"), legId)
                setIdList(try X.requireChild(el, "segments"), [segmentId])
                X.setDirectChildText(el, "startpt", ampsIds[i])
                X.setDirectChildText(el, "endpt", ampsIds[i + 1])
                _ = regenerateCommandIds(el, newId)

                // Planned leg airspeed and winds (the CmdStdLeg inputs AMPS plans with): both are the "to" values of the leg's arrival
                // point.
                if i < planResult.legs.count {
                    let planLeg = planResult.legs[i]
                    X.setItemValue(el, "AirspeedValue", AmpsFormats.airspeed(planLeg.airspeed))
                    let wind = AmpsFormats.wind(planLeg.wind.dirTrue, planLeg.wind.speedKts)
                    X.setItemValue(el, "CruiseWind", wind)
                    X.setItemValue(el, "ClimbDescentWind", wind)
                }

                let shaping = legShaping[i]
                let trackpointSet = try X.requireChild(try X.requireChild(el, "commandbase"), "trackpointset")
                X.clearChildren(trackpointSet)
                if !shaping.isEmpty {
                    for point in shaping {
                        let item = X.clone(trackpointItemProto)
                        let trackpointId = newId()
                        X.setText(try X.requireChild(item, "key"), trackpointId)
                        let trackpoint = try X.requireChild(item, "trackpoint")
                        X.setText(try X.requireChild(trackpoint, "id"), trackpointId)
                        X.setItemValue(trackpoint, "TrackPtCoordinate", X.formatCoordinate(point.lat, point.lon))
                        X.setItemValue(trackpoint, "TrackPtElv", "0 m User")
                        trackpointSet.append(item)
                    }
                } else {
                    removeCommand(el, "CmdSerpentine")
                }

                legCmdInfo.append(
                    LegCommands(
                        stdId: findCommandByType(el, "CmdStdLeg").id,
                        serpId: shaping.isEmpty ? nil : findCommandByType(el, "CmdSerpentine").id,
                        shapingCount: shaping.count))
                legsRoot.append(el)
            }

            // --- segments.xml ---
            do {
                let el = X.clone(segmentProto)
                X.setText(try X.requireChild(el, "id"), segmentId)
                setIdList(try X.requireChild(el, "routes"), [routeId])
                setIdList(try X.requireChild(el, "legs"), legIds)
                if let refpoint = X.findDirectChild(el, "refpoint") { X.setDirectChildText(refpoint, "id", newId()) }
                segmentsRoot.append(el)
            }

            // --- routes.xml ---
            do {
                let el = X.clone(routeProto)
                X.setText(try X.requireChild(el, "id"), routeId)
                setIdList(try X.requireChild(el, "segments"), [segmentId])
                X.setItemValue(el, "RouteName", sketch.name)
                routesRoot.append(el)
            }

            // --- missionsummary.xml ---
            do {
                let el = X.clone(summaryRouteProto)
                X.setText(try X.requireChild(el, "id"), routeId)
                X.setDirectChildText(el, "name", sketch.name)
                if let segment = X.descendants(el, "segment").first { X.setDirectChildText(segment, "id", segmentId) }
                summaryRoutesRoot.append(el)
            }

            // --- mission.gpx: a route with the AMPS route points and the serpentine ones, in order ---
            do {
                let rte = X.clone(rteProto)
                X.setDirectChildText(rte, "name", sketch.name)
                X.descendants(rte, "msnx:route").first?.setAttribute("msnx:name", sketch.name)
                X.descendants(rte, "msnx:segment").first?.setAttribute("msnx:id", segmentId)
                for rtept in X.descendants(rte, "rtept") { rtept.parent?.remove(rtept) }

                func appendRtept(
                    _ proto: XmlNode, _ lat: Double, _ lon: Double, _ ele: Double?, _ pointId: String, _ name: String, _ commandId: String?
                ) {
                    let el = X.clone(proto)
                    el.setAttribute("lat", JsNumber.toText(lat))
                    el.setAttribute("lon", JsNumber.toText(lon))
                    X.setDirectChildText(el, "ele", JsNumber.toText(ele ?? 0))
                    X.setDirectChildText(el, "name", name)
                    X.setDirectChildText(el, "desc", "")
                    X.descendants(el, "msnx:point").first?.setAttribute("msnx:id", pointId)
                    if let commandId { X.descendants(el, "msnx:command").first?.setAttribute("msnx:id", commandId) }
                    rte.append(el)
                }

                for (i, point) in ampsPoints.enumerated() {
                    // The ground elevation (m) in the GPX when the plan fetched one.
                    let groundFt = i < planResult.points.count ? planResult.points[i].groundFt : nil
                    let ele = groundFt.map { $0 * AmpsFormats.ftToM } ?? point.ele
                    appendRtept(rteptAmpsProto, point.lat, point.lon, ele, ampsIds[i], ampsName(point, i), ampsCmdIds[i])
                    if i < legShaping.count {
                        for (j, sp) in legShaping[i].enumerated() {
                            appendRtept(rteptCalcProto, sp.lat, sp.lon, sp.ele, calcIdsPerLeg[i][j], ".Serpentine \(j + 1)", nil)
                        }
                    }
                }
                gpxRoot.append(rte)
            }

            // --- the GPX root's manifest: a segment entry and a leg entry for each ---
            do {
                let segmentEntry = X.clone(manifestSegmentProto)
                segmentEntry.setAttribute("msnx:id", segmentId)
                let legList = try need(X.descendants(segmentEntry, "msnx:legs").first, "msnx:legs in a manifest segment", gpxPart)
                X.clearChildren(legList)
                for legId in legIds {
                    let ref = XmlNode.element("msnx:leg", namespace: X.msnxNS)
                    ref.setAttribute("msnx:id", legId)
                    legList.append(ref)
                }
                manifestSegmentsEl.append(segmentEntry)

                for (i, legId) in legIds.enumerated() {
                    let legEntry = X.clone(manifestLegProto)
                    legEntry.setAttribute("msnx:id", legId)
                    X.descendants(legEntry, "msnx:startpoint").first?.setAttribute("msnx:id", ampsIds[i])
                    X.descendants(legEntry, "msnx:endpoint").first?.setAttribute("msnx:id", ampsIds[i + 1])

                    let info = legCmdInfo[i]
                    let commandsEl = try need(X.descendants(legEntry, "msnx:commands").first, "msnx:commands in a manifest leg", gpxPart)
                    for cmd in X.descendants(commandsEl, "msnx:command") {
                        let type = cmd.getAttribute("msnx:type")
                        if same(type, "CmdStdLeg"), let stdId = info.stdId {
                            cmd.setAttribute("msnx:id", stdId)
                        } else if same(type, "CmdSerpentine") {
                            if let serpId = info.serpId { cmd.setAttribute("msnx:id", serpId) } else { commandsEl.remove(cmd) }
                        }
                    }
                    let tracksEl = X.descendants(commandsEl, "msnx:tracks").first
                    for placeholder in X.descendants(commandsEl, "msnx:point") { commandsEl.remove(placeholder) }
                    if info.shapingCount > 0, let manifestPointPlaceholderProto {
                        for _ in 0..<info.shapingCount { commandsEl.append(X.clone(manifestPointPlaceholderProto)) }
                    } else if let tracksEl, info.shapingCount == 0 {
                        commandsEl.remove(tracksEl)
                    }
                    manifestLegsEl.append(legEntry)
                }
            }
        }

        // --- mission.xml: the mission's focus and primary ids point at the first route ---
        let missionEl = try first(missionDoc, "mission")
        X.setItemValue(missionEl, "MissionName", missionName)
        X.setItemValue(missionEl, "FocusRoute", firstRouteId!)
        X.setItemValue(missionEl, "PrimaryRoute", firstRouteId!)
        X.setItemValue(missionEl, "FocusSegment", firstSegmentId!)
        X.setItemValue(missionEl, "FocusRtePt", firstPointId!)

        // The GPX root's extensions block also carries the mission name.
        X.descendants(gpxRoot, "msnx:mission").first?.setAttribute("msnx:name", missionName)
    }

    private struct LegCommands {
        let stdId: String?
        let serpId: String?
        let shapingCount: Int
    }

    /// Splits a sketch's points into the AMPS leg vertices and the shaping points that fall on each leg between consecutive vertices. A
    /// point with no `kind` (from a sketch made before designations existed) counts as an AMPS point; shaping points before the first
    /// AMPS point are dropped.
    private static func partition(_ sketch: SketchRoute) throws(FormatError) -> ([RoutePoint], [[RoutePoint]]) {
        var ampsPoints: [RoutePoint] = []
        var legShaping: [[RoutePoint]] = []
        var current: [RoutePoint]?
        for p in sketch.points {
            if !same(p.kind, RoutePoint.kindShaping) {
                ampsPoints.append(p)
                if ampsPoints.count > 1 { legShaping.append(current ?? []) }
                current = []
            } else {
                current?.append(p)
            }
        }
        if ampsPoints.count < 2 { throw FormatError("Route \"\(sketch.name)\" needs at least two designated AMPS points to export.") }
        return (ampsPoints, legShaping)
    }

    /// Replaces the ordered `<id>` children of a list element (`<legs>`, `<routes>`).
    static func setIdList(_ list: XmlNode, _ ids: [String]) {
        X.clearChildren(list)
        for id in ids {
            let el = XmlNode.element("id")
            X.setText(el, id)
            list.append(el)
        }
    }

    /// Gives a cloned point or leg's command base fresh ids, keeping them consistent with each other (the command base's id, the command
    /// sequence's ids, and each command item's key and id). Returns old command id -> new command id, in sequence order, so a caller can
    /// mirror them into the GPX. The order of the calls to `newId` is the web's: the command base first, then each id of the sequence.
    private static func regenerateCommandIds(_ container: XmlNode, _ newId: () -> String) -> [(old: String, new: String)] {
        var map: [(old: String, new: String)] = []
        guard let commandBase = X.findDirectChild(container, "commandbase") else { return map }

        if let id = X.findDirectChild(commandBase, "id") { X.setText(id, newId()) }

        if let sequence = X.findDirectChild(commandBase, "commandsequence") {
            for idEl in X.directChildren(sequence, "id") {
                let fresh = newId()
                let old = idEl.textContent
                // A LinkedHashMap: an id the sequence names twice keeps its first place and its last new id.
                if let at = map.firstIndex(where: { same($0.old, old) }) { map[at].new = fresh } else { map.append((old, fresh)) }
                X.setText(idEl, fresh)
            }
        }

        if let commands = X.findDirectChild(commandBase, "commands") {
            for item in X.directChildren(commands, "item") {
                guard let keyEl = X.findDirectChild(item, "key"), let fresh = map.first(where: { same($0.old, keyEl.textContent) })?.new
                else { continue }
                X.setText(keyEl, fresh)
                if let command = X.findDirectChild(item, "command"), let id = X.findDirectChild(command, "id") { X.setText(id, fresh) }
            }
        }
        return map
    }

    private struct FoundCommand {
        let item: XmlNode?
        let commandsEl: XmlNode?
        let id: String?
    }

    /// A leg command base's command item and id, by its `CmdTypeID`.
    private static func findCommandByType(_ leg: XmlNode, _ type: String) -> FoundCommand {
        let commands = X.findDirectChild(leg, "commandbase").flatMap { X.findDirectChild($0, "commands") }
        for item in commands.map({ X.directChildren($0, "item") }) ?? [] {
            if let command = X.findDirectChild(item, "command"), same(X.getItemValue(command, "CmdTypeID"), type) {
                return FoundCommand(item: item, commandsEl: commands, id: X.findDirectChild(command, "id")?.textContent)
            }
        }
        return FoundCommand(item: nil, commandsEl: commands, id: nil)
    }

    private static func removeCommand(_ leg: XmlNode, _ type: String) {
        let found = findCommandByType(leg, type)
        guard let item = found.item, let command = X.findDirectChild(item, "command") else { return }
        let commandId = X.findDirectChild(command, "id")?.textContent
        found.commandsEl?.remove(item)
        guard let commandBase = X.findDirectChild(leg, "commandbase"), let sequence = X.findDirectChild(commandBase, "commandsequence")
        else {
            return
        }
        for idEl in X.directChildren(sequence, "id") where same(idEl.textContent, commandId) { sequence.remove(idEl) }
    }

    private static func first(_ doc: XmlDocument, _ tagName: String) throws(FormatError) -> XmlNode {
        guard let el = X.elements(doc, tagName).first else { throw FormatError("The mission template has no <\(tagName)>.") }
        return el
    }

    /// What the template must have, or a refusal naming what it lacks.
    private static func need<T>(_ value: T?, _ what: String, _ part: String) throws(FormatError) -> T {
        guard let value else { throw FormatError("The mission template has no \(what) in \(part).") }
        return value
    }
}
