import CoreJS
import CoreModel

/// A set of sketched routes as a mission pack item: the web's `packRoutes.js`, held to `contracts/fixtures/packs/shared.json` and
/// `describe.json`. Its data is what the library saves for sketched routes (`{version: 1, routes}`), less what is each person's own:
/// which routes they have hidden, and the set the web's sketch files them under (`visible`, `setId`).
public enum PackRoutes {
    public static let ownRouteFields = ["visible", "setId"]

    /// What *Close here* is called on a pack's route set with nothing in it, which takes it out of the pack for everyone (the owner's
    /// call of 2026-12-06: an empty set is nobody's work).
    public static let closingEmpty = "Close and remove from pack"

    /// The name a pack's control measures are made under.
    public static let measuresName = "CONTROL MEASURES"

    // The palette a route with no colour is given one from, by its id: the web's ROUTE_COLORS.
    private static let colors = ["#FF453A", "#0A84FF", "#32D74B", "#FFD60A", "#BF5AF2", "#FF9F0A", "#64D2FF", "#FF375F"]

    // defaultRoutePlan() with no profile: the UH-60L's, as RoutePlan's defaults are.
    private static let defaultPlan = ModelJSON().encodeObject(RoutePlan())

    /// `{...route}` without each person's own fields.
    static func withoutOwn(_ route: JSONTree?) -> JSONObject { Js.spread(route).filter { !ownRouteFields.contains($0) } }

    private static func list(_ data: JSONTree?, _ key: String) -> JSONArray { data?.objectValue?[key]?.arrayValue ?? JSONArray() }

    /// The elements of a list that are objects with an id (null included, as `id !== undefined`).
    private static func objectsWithIds(_ data: JSONTree?, _ key: String) -> [JSONObject] {
        list(data, key).compactMap(\.objectValue).filter { $0.has("id") }
    }

    /// Whether a route set's data holds nothing: no route, FLOT or phase line, each counted as JavaScript counts a list.
    public static func holdsNothing(_ data: JSONTree?) -> Bool {
        list(data, "routes").isEmpty && list(data, "flots").isEmpty && list(data, "phaseLines").isEmpty
    }

    /// Whether a pack's item is its control measures: a route item with no routes, holding lines or named for them.
    public static func isMeasures(_ item: PackItemView) -> Bool {
        guard item.kind == "route", list(item.data, "routes").isEmpty else { return false }
        return Js.same(item.name, measuresName) || !holdsNothing(item.data)
    }

    // MARK: - A Library route set added into a set the pack has

    /// A route set of a pack a Library set can join: its uuid, its name and how many routes it holds.
    public struct RouteSetChoice: Sendable, Equatable, Identifiable {
        public let uuid: String
        public let name: String
        public let routeCount: Int
        public var id: String { uuid }

        public init(uuid: String, name: String, routeCount: Int) {
            self.uuid = uuid
            self.name = name
            self.routeCount = routeCount
        }
    }

    /// The route sets of a pack a Library set can be added into: every route set but its control measures, in order.
    public static func routeSets(of items: [PackItemView]) -> [RouteSetChoice] {
        items.filter { $0.kind == "route" && !isMeasures($0) }.map {
            RouteSetChoice(uuid: $0.uuid, name: $0.name, routeCount: objectsWithIds($0.data, "routes").count)
        }
    }

    /// The operations that add a Library route set (`data`, its saved document) into the pack's route set `into` in place of a set of
    /// its own (the owner's request of 2026-12-06). Its routes go after the set's own, in order, each under `newId("sketch")` and
    /// without each person's own fields; its FLOTs and phase lines go to the pack's control measures, which are made for them where it
    /// has none, each keeping its id unless that list holds it.
    public static func routesIntoSetOps(
        _ data: JSONTree?, record: String?, into: RouteSetChoice, items: [PackItemView], actor: String?, newId: (String) -> String
    ) -> [JSONObject] {
        let flots = objectsWithIds(data, "flots")
        let phaseLines = objectsWithIds(data, "phaseLines")
        var ops: [JSONObject] = []
        let said = PackSentences.routesIntoSummary(actor, record: record, set: into.name)
        var after = objectsWithIds(items.first { $0.uuid == into.uuid }?.data, "routes").last?["id"] ?? .null
        for route in objectsWithIds(data, "routes") {
            let id = JSONTree.string(newId("sketch"))
            ops.append(insertOp(into.uuid, "routes", after, withoutOwn(.object(route)).setting("id", id), said))
            after = id
        }
        if flots.isEmpty && phaseLines.isEmpty { return ops }
        guard let measures = items.first(where: isMeasures) else {
            var made: [(String, JSONTree)] = [("version", .number(1))]
            if !flots.isEmpty { made.append(("flots", .array(flots.map(JSONTree.object)))) }
            if !phaseLines.isEmpty { made.append(("phaseLines", .array(phaseLines.map(JSONTree.object)))) }
            made.append(("routes", .array(JSONArray())))
            return ops + [
                JSONObject([
                    ("type", .string("item.create")), ("item", .string(newId("rt"))), ("kind", .string("route")),
                    ("name", .string(measuresName)), ("data", .object(JSONObject(made))),
                    ("summary", .string(PackSentences.measuresCreateSummary(actor, name: measuresName))),
                ])
            ]
        }
        let lineSaid = PackSentences.linesIntoSummary(actor, record: record, set: measures.name)
        for (key, lines, prefix) in [("flots", flots, "flot"), ("phaseLines", phaseLines, "pl")] {
            let held = objectsWithIds(measures.data, key)
            var taken = Set(held.compactMap { $0["id"].map(lineKey) })
            var last = held.last?["id"] ?? .null
            for line in lines {
                guard let own = line["id"] else { continue }
                let id = taken.contains(lineKey(own)) ? .string(newId(prefix)) : own
                taken.insert(lineKey(id))
                ops.append(insertOp(measures.uuid, key, last, line.setting("id", id), lineSaid))
                last = id
            }
        }
        return ops
    }

    // An id as `Set.has` tells ids apart: text and numbers by Js.idKey, anything else (null) by its JSON.
    private static func lineKey(_ id: JSONTree) -> UTF16Key { Js.idKey(id) ?? UTF16Key("other:" + id.serialized) }

    private static func insertOp(_ item: String, _ key: String, _ after: JSONTree, _ value: JSONObject, _ summary: String) -> JSONObject {
        JSONObject([
            ("type", .string("insert")), ("item", .string(item)), ("path", .array([.string(key)])), ("after", after),
            ("value", .object(value)),
            ("summary", .string(summary)),
        ])
    }

    // MARK: - The shape

    /// A set of routes, as an editor keeps them, as its pack item has them: `{version: 1, routes}` without their own fields.
    public static func routeSetData(_ routes: JSONTree?) -> JSONObject {
        JSONObject([
            ("version", .number(1)), ("routes", .array((routes?.arrayValue ?? JSONArray()).map { .object(withoutOwn($0)) })),
        ])
    }

    /// The shared part of a route item's raw data: when `routes` is a list, each element that is an object (or a list, which becomes an
    /// object keyed by position, as JavaScript's spread makes it) loses its own fields, and anything else is kept as it is.
    public static func sharedRouteData(_ data: JSONTree?) -> JSONTree {
        guard let data, !data.isNull else { return .object(JSONObject()) }
        guard let object = data.objectValue, let routes = object["routes"]?.arrayValue else { return data }
        return .object(object.setting("routes", .array(routes.map(sharedRoute))))
    }

    private static func sharedRoute(_ route: JSONTree) -> JSONTree {
        route.objectValue != nil || route.arrayValue != nil ? .object(withoutOwn(route)) : route
    }

    /// Today's shape of a route item's data: the document an editor here works on, in the item's form, held to shared.json's
    /// `routeShape`. Each route that is an object with an `id` (null too) is restored as the web's sketch restores a set's route, less
    /// its own fields.
    ///
    /// **Not like the web**, in the cases shared.json marks `webBug`, so a set that holds such a thing sends nothing for it, ever: a
    /// route that is not an object with an `id` is kept where it stands, and the set's own fields and its version are kept as they were.
    public static func routeShape(_ data: JSONTree?) -> JSONObject {
        let set = data?.objectValue
        let routes = (set?["routes"]?.arrayValue ?? JSONArray()).map { route -> JSONTree in
            guard let object = route.objectValue, object.has("id") else { return sharedRoute(route) }
            return .object(withoutOwn(.object(restoreSketchRoute(object))))
        }
        var fields: [(String, JSONTree)] = [("version", set?["version"] ?? .number(1))]
        fields += (set?.entries ?? []).filter { $0.key != "routes" && $0.key != "version" }.map { ($0.key, $0.value) }
        fields.append(("routes", .array(routes)))
        return JSONObject(fields)
    }

    /// A set's route as the web's sketch restores it from saved data: its id and every field it has kept; a missing or falsy `color` the
    /// colour of its id; missing or falsy `elevations` `{}`; the default plan with the route's own spread over it; and a TOT from
    /// before clocks were set on points moved onto its point.
    static func restoreSketchRoute(_ route: JSONObject) -> JSONObject {
        func given(_ key: String) -> JSONTree? { route[key].flatMap { Js.truthy($0) ? $0 : nil } }
        return
            route
            .setting("color", given("color") ?? .string(color(for: route["id"])))
            .setting("visible", .bool(true))
            .setting("elevations", given("elevations") ?? .object(JSONObject()))
            .setting("plan", .object(ensuredPlan(route)))
    }

    // routeCalc's ensureRoutePlan, on JSON.
    private static func ensuredPlan(_ route: JSONObject) -> JSONObject {
        let saved = route["plan"]
        var plan = Js.truthy(saved) ? defaultPlan.merging(Js.spread(saved)) : defaultPlan
        let tot = Js.prop(saved, "tot")
        if let time = Js.prop(tot, "time"), Js.truthy(time), !hasAnyClock(plan["perPoint"]) {
            if let date = Js.prop(tot, "date"), Js.truthy(date) { plan = plan.setting("date", date) }
            let named = Js.prop(tot, "pointId")
            let anchor = Js.truthy(named) ? named : firstPlanPoint(route)
            if Js.truthy(anchor) {
                let key = Js.text(anchor)
                let entry = Js.spread(Js.prop(plan["perPoint"], key)).setting("clock", time)
                plan = plan.setting("perPoint", .object(Js.spread(plan["perPoint"]).setting(key, .object(entry))))
            }
        }
        return plan.removing("tot")
    }

    private static func hasAnyClock(_ perPoint: JSONTree?) -> Bool {
        Js.truthy(perPoint) && Js.values(perPoint).contains { Js.truthy(Js.prop($0, "clock")) }
    }

    // The id of the first of routeCalc's planPoints: a point that is not shaping and has an id.
    private static func firstPlanPoint(_ route: JSONObject) -> JSONTree? {
        list(.object(route), "points").compactMap(\.objectValue).first { $0.text("kind") != "shaping" && Js.truthy($0["id"]) }?["id"]
    }

    // The same colour for the same route on every screen: each character of String(id) (its first UTF-16 unit, for one outside the
    // basic plane) folded as h = (h * 31 + unit) mod 2^32.
    private static func color(for id: JSONTree?) -> String {
        var hash: UInt32 = 0
        for scalar in Js.text(id).unicodeScalars { hash = hash &* 31 &+ UInt32(scalar.utf16.first ?? 0) }
        return colors[Int(hash % UInt32(colors.count))]
    }

    // MARK: - What a change was, in words, for the pack's history

    private typealias ById = PackLz.ById

    private static func named(_ value: JSONTree?, _ otherwise: String) -> String { Js.truthy(value) ? Js.text(value) : otherwise }

    /// A phase line as the history tells it: as the web draws it (`PL RED`), and "a phase line" where its name is not words.
    private static func phaseLine(_ line: JSONTree?) -> String {
        let words = Js.trim(Js.prop(line, "name")?.stringValue ?? "")
        return words.isEmpty ? "a phase line" : "PL \(words)"
    }

    /// One sentence for the pack's history about a change to a route set ("Sam B. moved .RP on RED 1."), held to describe.json's
    /// `routes` cases. Cut to 300 UTF-16 units, never through a character.
    public static func describeRouteChange(_ before: JSONTree?, _ after: JSONTree?, _ name: String?, _ actor: String?) -> String {
        let set = Js.filled(name) ?? "the routes"
        let references = PackLz.References()
        func byId(_ value: JSONTree?, _ key: String) -> ById { ById(Js.prop(value, key), references) }
        var phrases: [String] = []
        let was = byId(before, "routes")
        let now = byId(after, "routes")
        // A route that is gone, with its points now another route's, was not removed: it was joined onto that route, all of its points or
        // all but the first, where the two met.
        var taken: [UTF16Key: (gone: JSONTree, ids: Set<UTF16Key>)] = [:]
        var joined: Set<UTF16Key> = []
        for goneId in was.keys where now.found[goneId] == nil {
            guard let gone = was.found[goneId]?.element else { continue }
            let goneIds = byId(gone, "points").keys
            if goneIds.isEmpty { continue }
            for id in now.keys where taken[id] == nil {
                guard let old = was.found[id]?.element, let route = now.found[id]?.element else { continue }
                let oldPoints = byId(old, "points")
                let newPoints = byId(route, "points")
                let carried = goneIds.filter { newPoints.found[$0] != nil && oldPoints.found[$0] == nil }
                if !carried.isEmpty, carried.count >= goneIds.count - 1 {
                    taken[id] = (gone, Set(carried))
                    joined.insert(goneId)
                    break
                }
            }
        }
        for id in now.keys {
            guard let route = now.found[id]?.element else { continue }
            let label = named(Js.prop(route, "name"), "a route")
            guard let old = was.found[id]?.element else {
                phrases.append("added the route \(label) to \(set)")
                continue
            }
            let onto = taken[id]
            if let onto {
                let goneName = Js.prop(onto.gone, "name")
                phrases.append("combined \(Js.truthy(goneName) ? "the route \(Js.text(goneName))" : "a route") into \(label)")
            }
            let oldName = Js.prop(old, "name")
            if !Js.sameValue(oldName, Js.prop(route, "name")) {
                phrases.append(Js.truthy(oldName) ? "renamed the route \(Js.text(oldName)) to \(label)" : "named a route \(label)")
            }
            if !Js.sameValue(Js.prop(old, "color"), Js.prop(route, "color")) { phrases.append("changed the colour of \(label)") }
            let oldPoints = byId(old, "points")
            let newPoints = byId(route, "points")
            for pointId in newPoints.keys {
                guard let point = newPoints.found[pointId]?.element else { continue }
                let pointName = named(Js.prop(point, "name"), "a point")
                guard let previous = oldPoints.found[pointId]?.element else {
                    if onto?.ids.contains(pointId) != true { phrases.append("added \(pointName) to \(label)") }
                    continue
                }
                if !Js.sameValue(Js.prop(previous, "lat"), Js.prop(point, "lat"))
                    || !Js.sameValue(Js.prop(previous, "lon"), Js.prop(point, "lon"))
                {
                    phrases.append("moved \(pointName) on \(label)")
                } else if !PackDiff.sameData(previous, point) {
                    phrases.append("changed \(pointName) on \(label)")
                }
            }
            for pointId in oldPoints.keys where newPoints.found[pointId] == nil {
                phrases.append("removed \(named(Js.prop(oldPoints.found[pointId]?.element, "name"), "a point")) from \(label)")
            }
            if !PackDiff.sameData(Js.prop(old, "plan"), Js.prop(route, "plan")) { phrases.append("changed the plan of \(label)") }
            if !PackDiff.sameData(Js.prop(old, "elevations"), Js.prop(route, "elevations")) {
                phrases.append("updated the ground elevations of \(label)")
            }
        }
        for id in was.keys where now.found[id] == nil && !joined.contains(id) {
            let routeName = Js.prop(was.found[id]?.element, "name")
            phrases.append(Js.truthy(routeName) ? "removed the route \(Js.text(routeName)) from \(set)" : "removed a route from \(set)")
        }
        phrases += linePhrases(byId(before, "flots"), byId(after, "flots"), set, called: { _ in "a FLOT" }) { old, flot in
            Js.truthy(Js.prop(old, "flipped")) != Js.truthy(Js.prop(flot, "flipped")) ? "flipped a FLOT on \(set)" : nil
        }
        phrases += linePhrases(byId(before, "phaseLines"), byId(after, "phaseLines"), set, called: phaseLine) { old, line in
            Js.sameValue(Js.prop(old, "name"), Js.prop(line, "name")) ? nil : "renamed \(phaseLine(old)) to \(phaseLine(line)) on \(set)"
        }
        return Js.cut("\(PackSentences.who(actor)) \(phrases.first ?? "edited \(set)").", PackLz.maxSentence)
    }

    private static func linePhrases(
        _ was: ById, _ now: ById, _ set: String, called: (JSONTree?) -> String, own: (JSONTree, JSONTree) -> String?
    ) -> [String] {
        var phrases: [String] = []
        for id in now.keys {
            guard let line = now.found[id]?.element else { continue }
            guard let old = was.found[id]?.element else {
                phrases.append("added \(called(line)) to \(set)")
                continue
            }
            if let phrase = own(old, line) {
                phrases.append(phrase)
            } else if !PackDiff.sameData(Js.prop(old, "points"), Js.prop(line, "points")) {
                phrases.append("moved \(called(line)) on \(set)")
            }
        }
        for id in was.keys where now.found[id] == nil { phrases.append("removed \(called(was.found[id]?.element)) from \(set)") }
        return phrases
    }
}
