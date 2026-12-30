import CoreJS
import CoreMissionPacksTesting
import CoreModel
import Testing

@testable import CoreMissionPacks

private let pack = "p-1"
private let actor = "Colin M."

/// fakePack.js's applyOps: the pack's items after `ops`, each of which must be well formed and apply, as it would on the server.
private func applying(_ ops: [JSONObject], to items: [PackItemView]) -> [PackItemView] {
    var state = PackItems()
    for item in items { state[item.uuid] = PackItemState(kind: item.kind, name: item.name, data: item.data) }
    for op in ops {
        let bare = JSONTree.object(op.removing("summary"))
        #expect(PackOps.validate(bare) == nil, "well formed: \(op.text)")
        let result = PackOps.apply(state, bare)
        #expect(result.status == .applied, "applies: \(op.text) (\(result.reason ?? "-"))")
        state = result.items
    }
    return state.entries.filter { !$0.value.deleted }.map {
        PackItemView(uuid: $0.key, kind: $0.value.kind, name: $0.value.name, data: $0.value.data)
    }
}

/// An editor and an open pack, as the web's hook tests have them, and usePackItemSync's loop between them made of `PackItemSync`'s
/// decisions: a pass after every change, a send once an item has been still for 400 ms.
private final class Editor<K: PackKind> {
    let kind: K
    let readOnly: Bool
    let refuse: String?
    private(set) var items: [PackItemView]
    private(set) var sent: [[JSONObject]] = []
    private(set) var gone: [String] = []
    private(set) var refusals: [String] = []
    /// The documents open in the editor, by item.
    private(set) var open: [String: K.Document] = [:]
    private var baselines: [String: PackBaseline] = [:]
    private var due: [String: Int] = [:]
    private var lastSeen: [String: K.Document] = [:]
    private var now = 0

    init(_ kind: K, _ items: [PackItemView], readOnly: Bool = false, refuse: String? = nil, open uuid: String? = nil) {
        self.kind = kind
        self.items = items
        self.readOnly = readOnly
        self.refuse = refuse
        if let uuid {
            openItem(uuid)
            advance(1_000)
        }
    }

    func localId(_ uuid: String) -> String { PackRef.localId(pack, uuid) }
    func item(_ uuid: String) -> PackItemView? { items.first { $0.uuid == uuid && $0.kind == kind.kind } }
    func doc(_ uuid: String) -> K.Document { open[uuid]! }

    /// This person's edits, as the open pack takes them: shown at once, or all refused.
    func edit(_ ops: [JSONObject]) -> String? {
        if let refuse { return refuse }
        sent.append(ops)
        items = applying(ops, to: items)
        return nil
    }

    /// Someone else's edits reach the pack.
    func remote(_ ops: String...) {
        items = applying(ops.map(op), to: items)
        pass()
    }

    func openItem(_ uuid: String, as document: K.Document? = nil) {
        open[uuid] = document ?? kind.fromItem(localId(uuid), item(uuid)!, own: nil)
        pass()
    }

    /// A change in the editor (and the editor hears, unless `settle` is false).
    func change(_ uuid: String, settle: Bool = true, _ edit: (K.Document) -> K.Document) {
        open[uuid] = edit(doc(uuid))
        if settle { pass() }
    }

    func close(_ uuid: String) {
        open[uuid] = nil
        pass()
    }

    /// Time passes: whatever has been still long enough is sent, in turn.
    func advance(_ ms: Int) {
        let until = now + ms
        while let next = due.filter({ $0.value <= until }).min(by: { $0.value < $1.value }) {
            now = next.value
            flush(next.key)
            pass()
        }
        now = until
    }

    func pass() {
        for _ in 0..<10 where !once() { return }
        Issue.record("the editor and the pack never settle")
    }

    private func once() -> Bool {
        var again = false
        for (uuid, document) in open {
            lastSeen[uuid] = document
            let item = item(uuid)
            let base = baselines[uuid]
            switch PackItemSync.reconcile(kind, localId(uuid), base, item, document, readOnly: readOnly) {
            case .nothing: continue
            case .settle:
                baselines[uuid] = PackItemSync.settled(kind, localId(uuid), item!)
                continue
            case .sendLater:
                due[uuid] = now + 400
                continue
            case .flushFirst: flush(uuid)
            case .takeTheirs: take(uuid, PackItemSync.takeTheirs(kind, localId(uuid), base, item!))
            case .putBack: take(uuid, PackItemSync.putBack(kind, localId(uuid), item!))
            case .removed:
                due[uuid] = nil
                baselines[uuid] = nil
                open[uuid] = nil
                gone.append(base!.name)
            }
            again = true
        }
        // Items no longer open here are forgotten, and a change of theirs still waiting is sent.
        for uuid in baselines.keys where open[uuid] == nil {
            if due[uuid] != nil { flush(uuid) }
            baselines[uuid] = nil
            lastSeen[uuid] = nil
        }
        return again
    }

    private func flush(_ uuid: String) {
        due[uuid] = nil
        guard let mine = open[uuid] ?? lastSeen[uuid], let item = item(uuid), let base = baselines[uuid] else { return }
        guard !readOnly else { return take(uuid, PackItemSync.putBack(kind, localId(uuid), item)) }
        guard let plan = try? PackItemSync.flushPlan(kind, localId(uuid), base, item, mine, actor: actor) else { return }
        if let refused = edit(plan.ops) {
            take(uuid, PackItemSync.putBack(kind, localId(uuid), item))
            refusals.append(refused)
        } else {
            baselines[uuid] = PackItemSync.sent(base, plan)
        }
    }

    // The baseline first, then the editor's document, so the save that follows finds nothing to send.
    private func take(_ uuid: String, _ taken: TakeTheirs<K.Document>) {
        baselines[uuid] = taken.baseline
        open[uuid] = open[uuid].map(taken.apply)
    }

    /// What was sent, against `expected` (a JSON list of lists of operations): key order aside, numbers by value.
    func expectSent(_ expected: String, _ location: SourceLocation = #_sourceLocation) throws {
        try expectSame(
            JSONTree.parse(expected), .array(sent.map { .array($0.map(JSONTree.object)) }), "what was sent", sourceLocation: location)
    }
}

private func number(_ value: JSONTree?) -> Double? { value?.numberValue?.value }

// MARK: - usePackLz.test.js

@Suite struct PackItemSyncLz {
    private let lz = LzPackKind()
    private static let data = """
        {"schemaVersion": 2, "status": "analyzed",
         "target": {"lat": 34.5, "lon": -84.1, "mgrs": "16S GC 28864 55349"}, "mapData": {"mgrs": "16S GC 28864 55349"},
         "flightData": {"landing_hdg": "090°"},
         "analysis": {"customLZ": null, "detectedLZ": [[34.5, -84.1], [34.51, -84.1], [34.51, -84.09]], "results": {"area": 1},
                      "gridElevation": "1200", "latLong": ""},
         "graphics": {
           "helicopters": [{"id": 101, "lat": 34.5, "lon": -84.1, "heading": 90}, {"id": 102, "lat": 34.501, "lon": -84.1, "heading": 90}],
           "doghouses": [], "pzMarkers": [], "sectorsOfFire": [], "goArounds": [], "units": [], "measurements": [], "exportBox": null},
         "view": {"mapStyle": "satellite", "showLZOutline": true, "showHeatmap": false}}
        """
    private let hawk = PackItemView(uuid: "lz-1", kind: "lz", name: "LZ HAWK", data: .object(op(data)))

    private func opened(_ item: PackItemView? = nil, readOnly: Bool = false, refuse: String? = nil) -> Editor<LzPackKind> {
        Editor(lz, [item ?? hawk], readOnly: readOnly, refuse: refuse, open: "lz-1")
    }

    private func move(_ id: Double, _ patch: String) -> (Diagram) -> Diagram {
        { DiagramOps.patchGraphic($0, "helicopters", .number(id), .object(op(patch))) }
    }

    private func patch(_ id: Int, _ value: String) -> String {
        "{\"type\": \"patch\", \"item\": \"lz-1\", \"path\": [\"graphics\", \"helicopters\", {\"id\": \(id)}], \"value\": \(value)}"
    }

    private func moved(_ id: Int, _ chalk: Int, _ value: String) -> String {
        "{\"type\": \"patch\", \"item\": \"lz-1\", \"path\": [\"graphics\", \"helicopters\", {\"id\": \(id)}], \"value\": \(value), "
            + "\"summary\": \"Colin M. moved Chalk \(chalk) on LZ HAWK.\"}"
    }

    private func at(_ e: Editor<LzPackKind>, _ id: String, _ key: String) -> Double? {
        number(DiagramOps.graphic(e.doc("lz-1"), "helicopters", id)?[key])
    }

    @Test func opensNamedForThePackAndSendsADragAsOneChange() throws {
        let e = opened()
        #expect(e.doc("lz-1").name == "LZ HAWK" && e.doc("lz-1").id == PackRef.localId(pack, "lz-1") && e.sent.isEmpty)
        e.change("lz-1", move(102, #"{"lat": 34.502}"#))
        e.change("lz-1", move(102, #"{"lat": 34.503, "lon": -84.101}"#))
        #expect(e.sent.isEmpty)
        e.advance(2_000)
        try e.expectSent("[[\(moved(102, 2, #"{"lat": 34.503, "lon": -84.101}"#))]]")  // the echo changes nothing
    }

    @Test func keepsThisPersonsViewToThemselves() {
        let e = opened()
        e.change("lz-1") { DiagramOps.setView($0, .object(op(#"{"mapStyle": "vfr-sectional", "showHeatmap": true}"#))) }
        e.remote(#"{"type": "patch", "item": "lz-1", "path": ["flightData"], "value": {"landing_hdg": "270°"}}"#)
        e.advance(1_000)
        #expect(e.doc("lz-1").flightData["landing_hdg"]?.stringValue == "270°")
        #expect(e.doc("lz-1").view.mapStyle == "vfr-sectional" && e.sent.isEmpty)
    }

    @Test(arguments: [true, false]) func sendsAChangeWaitingHereBeforeTakingSomeoneElses(heard: Bool) {
        let e = opened()
        e.change("lz-1", settle: heard, move(101, #"{"lat": 34.499}"#))
        e.remote(patch(102, #"{"heading": 270}"#))
        e.advance(1_000)
        #expect(e.sent.count == 1)
        #expect(at(e, "101", "lat") == 34.499 && at(e, "102", "heading") == 270)
    }

    @Test func stillSendsTheRestOfADragAsOneChange() {
        let e = opened()
        e.change("lz-1", move(101, #"{"lat": 34.4991}"#))
        e.remote(#"{"type": "patch", "item": "lz-1", "path": ["flightData"], "value": {"landing_hdg": "180°"}}"#)
        for lat in [34.4992, 34.4993, 34.4994] {
            e.advance(50)
            e.change("lz-1", move(101, "{\"lat\": \(lat)}"))
        }
        e.advance(1_000)
        #expect(e.sent.map { $0.map { number($0["value"]?["lat"]) } } == [[34.4991], [34.4994]])
        #expect(e.doc("lz-1").flightData["landing_hdg"]?.stringValue == "180°" && at(e, "101", "lat") == 34.4994)
    }

    @Test func onOneFieldTheChangeSentLaterStands() {
        let e = opened()
        e.change("lz-1", move(101, #"{"heading": 45}"#))
        e.remote(patch(101, #"{"heading": 300}"#))
        e.advance(1_000)
        // Theirs reached the pack first; ours, sent after it, is the one that stands, here and in the pack.
        #expect(at(e, "101", "heading") == 45)
        #expect(number(e.items[0].data["graphics"]?["helicopters"]?.arrayValue?.elements[0]["heading"]) == 45)
    }

    @Test func stillSendsAChangeMadeJustBeforeItWasClosed() throws {
        let e = opened()
        e.change("lz-1", move(101, #"{"lat": 34.4}"#))
        e.close("lz-1")
        e.advance(1_000)
        // Not like the web, which sends the latitude alone: an aircraft's place is one value (keepWhole).
        try e.expectSent("[[\(moved(101, 1, #"{"lat": 34.4, "lon": -84.1}"#))]]")
    }

    @Test func putsBackAChangeThePackWillNotTakeAndReportsARefusal() {
        for e in [opened(readOnly: true), opened(refuse: "pack_finished")] {
            e.change("lz-1", move(101, #"{"lat": 1}"#))
            e.advance(1_000)
            #expect(at(e, "101", "lat") == 34.5 && e.sent.isEmpty)
            #expect(e.refusals == (e.readOnly ? [] : ["pack_finished"]))
        }
    }

    @Test func closesAnItemSomeoneRemoved() {
        let e = opened()
        e.remote(#"{"type": "item.delete", "item": "lz-1"}"#)
        e.advance(1_000)
        #expect(e.open.isEmpty && e.gone == ["LZ HAWK"])
    }

    @Test func renamesTheItemAndTakesSomeoneElsesName() throws {
        let e = opened()
        e.change("lz-1") { DiagramOps.setName($0, "LZ EAGLE") }
        e.advance(1_000)
        try e.expectSent(
            #"""
            [[{"type": "item.rename", "item": "lz-1", "name": "LZ EAGLE", "summary": "Colin M. renamed \"LZ HAWK\" to \"LZ EAGLE\"."}]]
            """#)
        e.remote(#"{"type": "item.rename", "item": "lz-1", "name": "LZ OSPREY"}"#)
        e.advance(1_000)
        #expect(e.doc("lz-1").name == "LZ OSPREY" && e.sent.count == 1)
    }

    // Android's own, and this app's: the web drops what a newer version wrote. Here it rides through every change, and nothing is sent
    // for it but what someone changed of it.
    @Test func keepsTheFieldsANewerVersionWrote() throws {
        let graphics = hawk.data["graphics"]!.objectValue!.setting("futureGraphics", .array([.object(op(#"{"id": "f-1"}"#))]))
        let newer = hawk.data.objectValue!.setting("weather", .object(op(#"{"wind": "270/12"}"#))).setting("graphics", .object(graphics))
        let e = opened(PackItemView(uuid: "lz-1", kind: "lz", name: "LZ HAWK", data: .object(newer)))
        e.change("lz-1", move(101, #"{"lat": 34.499}"#))
        e.advance(1_000)
        e.remote(#"{"type": "patch", "item": "lz-1", "path": ["weather"], "value": {"wind": "300/20"}}"#)
        e.advance(1_000)
        e.change("lz-1", move(101, #"{"lat": 34.498}"#))
        e.advance(1_000)
        let (first, second) = (moved(101, 1, #"{"lat": 34.499, "lon": -84.1}"#), moved(101, 1, #"{"lat": 34.498, "lon": -84.1}"#))
        try e.expectSent("[[\(first)], [\(second)]]")
        #expect(e.items[0].data["weather"]?["wind"]?.stringValue == "300/20")
        #expect(e.items[0].data["graphics"]?["futureGraphics"]?.serialized == #"[{"id":"f-1"}]"#)
    }

    @Test func editsAnOlderShapeSendingNothingUntilItIsChanged() {
        let legacy = op(
            """
            {"targetLocation": [34.5, -84.1], "gridInput": "16S GC 28864 55349", "status": "analyzed",
             "analysis": {"detectedLZ": [[34.5, -84.1], [34.51, -84.1], [34.51, -84.09]]},
             "helicopters": [{"id": 7, "lat": 34.5, "lon": -84.1}], "savedId": 12, "dirty": false, "view": {"mapStyle": "topo"}}
            """)
        let e = opened(PackItemView(uuid: "lz-1", kind: "lz", name: "LZ OLD", data: .object(legacy)))
        #expect(e.sent.isEmpty && e.doc("lz-1").view.mapStyle == "topo")
        e.change("lz-1", move(7, #"{"lat": 34.6}"#))
        e.advance(1_000)
        // Every operation applied to the old shape (applying insists); the item is in today's shape now.
        #expect(number(e.items[0].data["graphics"]?["helicopters"]?.arrayValue?.elements[0]["lat"]) == 34.6 && e.sent.count == 1)
    }

    // MARK: - Taking and putting back, over the undo steps

    @Test func takingTheirsCarriesTheirChangeIntoAnOlderVersion() {
        let localId = PackRef.localId(pack, "lz-1")
        let showing = DiagramOps.setView(lz.fromItem(localId, hawk, own: nil), .object(op(#"{"mapStyle": "topo"}"#)))
        let base = PackItemSync.settled(lz, localId, hawk)
        // An undo step from before helicopter 102 was placed, and with 101 somewhere else.
        var older = showing
        older.graphics.helicopters = [.object(op(#"{"id": 101, "lat": 34.4, "lon": -84.1, "heading": 90}"#))]
        let theirs = applying(
            [
                op(patch(102, #"{"heading": 270}"#)),
                op(#"{"type": "patch", "item": "lz-1", "path": ["flightData"], "value": {"landing_hdg": "270°"}}"#),
                op(#"{"type": "item.rename", "item": "lz-1", "name": "LZ OSPREY"}"#),
            ], to: [hawk])[0]
        let taken = PackItemSync.takeTheirs(lz, localId, base, theirs)
        #expect(taken.baseline.data?.isIdentical(to: theirs.data) == true && taken.baseline.name == "LZ OSPREY" && !taken.baseline.justSent)

        let now = taken.apply(showing)
        #expect(PackDiff.sameData(lz.currentShape(localId, theirs), lz.docOf(now, carryFrom: theirs.data)))  // exactly the pack's
        #expect(now.name == "LZ OSPREY" && now.view.mapStyle == "topo")
        guard case .nothing = PackItemSync.reconcile(lz, localId, taken.baseline, theirs, now, readOnly: false) else {
            return #expect(Bool(false), "not in step")
        }
        let then = taken.apply(older)
        #expect(then.graphics.helicopters.map { number($0["lat"]) } == [34.4])  // what was done there
        #expect(then.flightData["landing_hdg"]?.stringValue == "270°" && then.name == "LZ OSPREY")  // and theirs

        // With nothing to measure their change from, each version takes the pack's whole shape and keeps its own fields.
        let whole = PackItemSync.takeTheirs(lz, localId, nil, theirs).apply(older)
        #expect(whole.graphics.helicopters.count == 2 && whole.view.mapStyle == "topo" && whole.id == older.id)
    }

    @Test func puttingBackUndoesAChangeThePackWillNotTake() {
        let localId = PackRef.localId(pack, "lz-1")
        let opened = DiagramOps.setView(lz.fromItem(localId, hawk, own: nil), .object(op(#"{"mapStyle": "topo"}"#)))
        let changed = move(101, #"{"lat": 1}"#)(DiagramOps.setName(opened, "LZ EAGLE"))
        let back = PackItemSync.putBack(lz, localId, hawk)
        let now = back.apply(changed)
        #expect(PackDiff.sameData(lz.currentShape(localId, hawk), lz.docOf(now, carryFrom: hawk.data)))
        #expect(now.name == "LZ HAWK" && now.view.mapStyle == "topo")
        // Taking theirs instead would keep the change, which can never be sent.
        let kept = PackItemSync.takeTheirs(lz, localId, PackItemSync.settled(lz, localId, hawk), hawk).apply(changed)
        #expect(number(DiagramOps.graphic(kept, "helicopters", "101")?["lat"]) == 1)
    }

    // MARK: - What goes whole (Android's PackLzWholeTest and PackBackstopWholeTest)

    /// LZ HAWK with `graphic` its only one in `collection`, changed by `edit`, as this app sends it.
    private func sent(_ collection: String, _ graphic: String, _ edit: (Diagram) -> Diagram) throws -> [JSONObject] {
        let graphics = JSONObject([(collection, .array([.object(op(graphic))]))])
        let data = JSONTree.object(hawk.data.objectValue!.setting("graphics", .object(graphics)))
        let before = lz.fromItem("d", PackItemView(uuid: "lz-1", kind: "lz", name: "LZ HAWK", data: data), own: nil)
        let (old, new) = (lz.docOf(before, carryFrom: nil), lz.docOf(edit(before), carryFrom: nil))
        return lz.keepWhole(try PackDiff.diffData(old, new), after: new)
    }

    @Test(arguments: ["goArounds", "doghouses", "units", "helicopters"]) func aGraphicsPlaceGoesWhole(collection: String) throws {
        let ops = try sent(collection, #"{"id": "g", "lat": 34.5, "lon": -84.1}"#) {
            DiagramOps.patchGraphic($0, collection, .string("g"), .object(op(#"{"lat": 34.6}"#)))
        }
        #expect(ops.map { $0["value"]?.serialized } == [#"{"lat":34.6,"lon":-84.1}"#])
    }

    @Test func aPzMarkersAnchorAndTipAreOneValueAndSoIsABackstopsArrow() throws {
        let marker = #"{"id": "pz", "lat": 34.5, "lon": -84.1, "tipLat": 34.501, "tipLon": -84.1}"#
        let turned = try sent("pzMarkers", marker) {
            DiagramOps.patchGraphic($0, "pzMarkers", .string("pz"), .object(op(#"{"tipLat": 34.5, "tipLon": -84.099}"#)))
        }
        #expect(turned.count == 1 && Set(turned[0]["value"]?.objectValue?.keys ?? []) == ["lat", "lon", "tipLat", "tipLon"])

        let backstop = """
            {"id": "b", "points": [{"lat": 34.5, "lon": -84.1}, {"lat": 34.5, "lon": -84.2}],
             "arrow": {"tail": {"lat": 34.5, "lon": -84.15}, "tip": {"lat": 34.51, "lon": -84.15}}}
            """
        let aimed = try sent("backstops", backstop) {
            let arrow = #"{"arrow": {"tail": {"lat": 34.5, "lon": -84.15}, "tip": {"lat": 34.52, "lon": -84.15}}}"#
            return DiagramOps.patchGraphic($0, "backstops", .string("b"), .object(op(arrow)))
        }
        #expect(aimed.count == 1 && aimed[0]["value"]?["arrow"]?["tail"] != nil && aimed[0]["value"]?["arrow"]?["tip"] != nil)
    }
}

// MARK: - usePackRoutes.test.js

@Suite struct PackItemSyncRoutes {
    private static let route = """
        {"id": "r-1", "name": "RED 1", "color": "#0A84FF",
         "points": [
           {"id": "p-1", "lat": 34.5, "lon": -84.1, "kind": "amps", "ptType": "start", "name": ".SP", "role": "start", "ele": null},
           {"id": "p-2", "lat": 34.6, "lon": -84.2, "kind": "amps", "ptType": "ip", "name": ".RP", "role": "waypoint", "ele": null}]}
        """
    // The set as the pack has it: in today's shape, as anything this app sends would be.
    private let set = PackItemView(
        uuid: "rt-1", kind: "route", name: "OP DK INGRESS",
        data: .object(PackRoutes.routeSetData(.array([.object(PackRoutes.restoreSketchRoute(op(route)))]))))

    private func opened(_ item: PackItemView? = nil) -> Editor<RoutePackKind> { Editor(RoutePackKind(), [item ?? set], open: "rt-1") }

    private func moved(_ point: String, _ lat: Double, _ lon: Double?) -> (RouteSet) -> RouteSet {
        {
            $0.mapRoute("r-1") { route in
                var route = route
                for at in route.points.indices where route.points[at].id == point {
                    route.points[at].lat = lat
                    if let lon { route.points[at].lon = lon }
                }
                return route
            }
        }
    }

    @Test(arguments: [-84.21, nil]) func sendsAMovedPointWholeAsOneChangeAtThatPoint(lon: Double?) throws {
        let e = opened()
        #expect(e.doc("rt-1").routes.map { "\($0.id) \($0.name) \($0.visible)" } == ["r-1 RED 1 true"] && e.sent.isEmpty)
        e.change("rt-1", moved("p-2", 34.61, lon))
        e.advance(1_000)
        try e.expectSent(
            """
            [[{"type": "patch", "item": "rt-1", "path": ["routes", {"id": "r-1"}, "points", {"id": "p-2"}],
               "value": {"lat": 34.61, "lon": \(lon ?? -84.2)}, "summary": "Colin M. moved .RP on RED 1."}]]
            """)
    }

    @Test func keepsAHiddenRouteHiddenAndToThisPerson() {
        let e = opened()
        e.change("rt-1") {
            $0.mapRoute("r-1") {
                var route = $0
                route.visible = false
                return route
            }
        }
        e.advance(1_000)
        e.remote(#"{"type": "patch", "item": "rt-1", "path": ["routes", {"id": "r-1"}], "value": {"name": "RED 9"}}"#)
        e.advance(1_000)
        #expect(e.doc("rt-1").routes.map { "\($0.name) \($0.visible)" } == ["RED 9 false"] && e.sent.isEmpty)
    }

    @Test func takesSomeoneElsesNewPoint() {
        let e = opened()
        e.remote(
            """
            {"type": "insert", "item": "rt-1", "path": ["routes", {"id": "r-1"}, "points"], "after": "p-1",
             "value": {"id": "p-9", "lat": 34.55, "lon": -84.15, "kind": "shaping"}}
            """)
        e.advance(1_000)
        #expect(e.doc("rt-1").routes[0].points.map(\.id) == ["p-1", "p-9", "p-2"] && e.sent.isEmpty)
    }

    @Test func putsARouteDrawnIntoTheSet() {
        let e = opened()
        let drawn = SketchRoute(
            id: "sketch-1-abc", name: "RED 2", color: "#32D74B",
            points: [
                RoutePoint(id: "a", lat: 34.7, lon: -84.3, kind: RoutePoint.kindAmps, ptType: "start", name: ".SP"),
                RoutePoint(id: "b", lat: 34.8, lon: -84.4, kind: RoutePoint.kindAmps, ptType: "ip", name: ".RP"),
            ])
        e.change("rt-1") { $0.plus(drawn) }
        e.advance(1_000)
        let sent = e.sent.first?.first
        #expect(
            ["type", "after", "summary"].map { sent?[$0]?.stringValue } == [
                "insert", "r-1", "Colin M. added the route RED 2 to OP DK INGRESS.",
            ])
        #expect(sent?["value"]?["visible"] == nil && sent?["value"]?["setId"] == nil)
    }

    @Test func bringsAnOlderShapeUpToDateWithItsFirstChange() {
        let old = op(Self.route).setting("visible", .bool(false)).setting(
            "plan", .object(op(#"{"tot": {"time": "12:00:00", "pointId": "p-2"}}"#)))
        let e = opened(
            PackItemView(
                uuid: "rt-1", kind: "route", name: "OLD",
                data: .object(JSONObject([("version", .number(1)), ("routes", .array([.object(old)]))]))))
        #expect(e.sent.isEmpty)
        e.change("rt-1", moved("p-1", 34.4, -84))
        e.advance(1_000)
        let route = e.items[0].data["routes"]?.arrayValue?.elements.first
        #expect(route?["plan"]?["perPoint"]?["p-2"]?["clock"]?.stringValue == "12:00:00")
        #expect(number(route?["points"]?.arrayValue?.elements.first?["lat"]) == 34.4)
    }

    // A key that went is sent as null, and read back so by the next editor (the owner's first two-device run, 2026-10-13).
    @Test func aNullLeftForAKeyThatWentIsNoneAndNothingIsSentForIt() {
        let nulled = op(Self.route).setting("elevations", .object(op(#"{"p-1": 1000, "p-2": null}"#)))
        let e = opened(
            PackItemView(
                uuid: "rt-1", kind: "route", name: "SET",
                data: .object(JSONObject([("version", .number(1)), ("routes", .array([.object(nulled)]))]))))
        #expect(e.doc("rt-1").routes.map(\.id) == ["r-1"] && e.doc("rt-1").routes.first?.elevations.keys == ["p-1"])
        #expect(e.sent.isEmpty)
        e.change("rt-1", moved("p-1", 34.4, nil))
        e.advance(1_000)
        #expect(e.items[0].data["routes"]?.arrayValue?.elements.count == 1)  // never written a second time
    }

    // A set's own lines are the pack's too (Android's PackRouteLinesTest).
    @Test func aPhaseLineDrawnIntoASetIsSentAndTakenBack() {
        let e = opened()
        e.change("rt-1") {
            var set = $0
            let line = op(#"{"id": "pl-1", "name": "RED", "points": [{"lat": 34.5, "lon": -84.1}, {"lat": 34.5, "lon": -84.2}]}"#)
            set.extras = set.extras.setting("phaseLines", .array([.object(line)]))
            return set
        }
        e.advance(1_000)
        #expect(e.sent.count == 1 && e.sent[0].last?["summary"]?.stringValue == "Colin M. added PL RED to OP DK INGRESS.")
        #expect(e.items[0].data["phaseLines"]?.arrayValue?.elements.count == 1)
        e.remote(#"{"type": "remove", "item": "rt-1", "path": ["phaseLines", {"id": "pl-1"}]}"#)
        e.advance(1_000)
        #expect(e.doc("rt-1").extras["phaseLines"]?.arrayValue?.elements.isEmpty ?? true)
        #expect(e.sent.count == 1)
    }
}

// MARK: - Each decision

@Suite struct PackItemSyncDecisions {
    private let data = JSONTree.object(op(#"{"flightData": {"landingHeading": 270}, "notes": ""}"#))
    private let changed = JSONTree.object(op(#"{"flightData": {"landingHeading": 90}, "notes": ""}"#))
    private var item: PackItemView { PackItemView(uuid: "lz-1", kind: "lz", name: "LZ HAWK", data: data) }
    private var settled: PackBaseline { PackItemSync.settled(item, shape: data) }
    private func mine(_ doc: JSONTree, _ name: String = "LZ HAWK") -> EditVersion { EditVersion(name: name, doc: doc) }

    private func decide(
        _ base: PackBaseline?, _ item: PackItemView?, _ mine: EditVersion, readOnly: Bool = false, shape: JSONTree? = nil
    ) -> String {
        "\(PackItemSync.reconcile(base, item, mine, readOnly: readOnly) { shape ?? item?.data })"
    }

    @Test func eachBranch() {
        #expect(decide(nil, nil, mine(data)) == "nothing")
        #expect(decide(settled, nil, mine(data)) == "removed")
        #expect(decide(nil, item, mine(changed)) == "settle")
        #expect(decide(settled, item, mine(data)) == "nothing")
        #expect(decide(settled, item, mine(data, "  LZ HAWK \t")) == "nothing")  // a name is compared trimmed
        #expect(decide(settled, item, mine(changed)) == "sendLater")
        #expect(decide(settled, item, mine(data, "LZ EAGLE")) == "sendLater")
        #expect(decide(settled, item, mine(changed), readOnly: true) == "putBack")
        var theirs = item
        theirs.data = changed
        #expect(decide(settled, theirs, mine(.object(op(#"{"notes": "x"}"#)))) == "flushFirst")
        #expect(decide(settled, theirs, mine(data)) == "takeTheirs")
        var renamed = item
        renamed.name = "LZ OSPREY"
        #expect(decide(settled, renamed, mine(data)) == "takeTheirs")
        // A new instance of the same data (the session made it over again) changes nothing: settled.
        var again = item
        again.data = .object(op(data.serialized))
        #expect(decide(settled, again, mine(data)) == "settle")
    }

    @Test func rightAfterASend() {
        let sent = PackItemSync.sent(settled, FlushPlan(ops: [], sentName: "LZ HAWK", sentDoc: changed))
        #expect(sent.justSent && sent.carryFrom?.isIdentical(to: data) == true)
        #expect(decide(sent, item, mine(data)) == "sendLater")
        #expect(decide(sent, item, mine(changed)) == "takeTheirs")  // the pack does not have it (yet)
        #expect(decide(sent, item, mine(changed), shape: changed) == "settle")
        var renamed = item
        renamed.name = "LZ OSPREY"
        #expect(decide(sent, renamed, mine(changed), shape: changed) == "takeTheirs")
    }

    @Test func aDeltaIsLaidOverAVersionOperationByOperation() throws {
        let delta = [
            op(#"{"type": "patch", "path": ["graphics", "helicopters", {"id": 102}], "value": {"heading": 270}}"#),
            op(#"{"type": "set", "path": ["flightData", "landing_hdg"], "value": "180°"}"#),
        ]
        let older = op(#"{"graphics": {"helicopters": [{"id": 101, "heading": 90}]}, "flightData": {"landing_hdg": "090°"}}"#)
        // One whose target that version lacks is passed over.
        #expect(
            PackItemSync.rebase(.object(older), delta, kind: "lz")?.serialized
                == #"{"graphics":{"helicopters":[{"id":101,"heading":90}]},"flightData":{"landing_hdg":"180°"}}"#)
        #expect(PackItemSync.rebase(nil, delta, kind: "lz") == nil)
    }
}
