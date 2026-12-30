import CoreJS
import CoreModel

/// What a kind of pack item is to an editor here: how an item becomes the document the editor works on (`fromItem`), and how that
/// document is the item's data again (`docOf`), keeping out what is each person's own (`ownOf`: kept on the device, never in the pack).
/// The web has one hook per kind; these are their pure halves.
///
/// A document's shape is the item's data as the editor gives it back. An item's `currentShape` is the shape of the document made from
/// it, so an editor's document and the item's shape can never disagree: an item opened and not changed sends nothing.
public protocol PackKind<Document>: Sendable {
    associatedtype Document: Sendable

    /// The item kind: `lz`, `route` or `threatset`.
    var kind: String { get }

    /// The shared part of an item's raw data (the web's `shared`), which `PackEdit`'s reshape starts from.
    func shared(_ data: JSONTree?) -> JSONTree

    /// The document an editor works on for `item`, under the editor's id, with this person's own fields `own` (or the defaults).
    func fromItem(_ localId: String, _ item: PackItemView, own: JSONObject?) -> Document

    /// `document` as its item's data. `carryFrom` is the item's data as the pack had it when the editor was last in step with it, which
    /// keeps what this version cannot hold.
    func docOf(_ document: Document, carryFrom: JSONTree?) -> JSONTree

    func nameOf(_ document: Document) -> String

    /// This person's own fields of `document`: kept on the device beside the pack, never sent.
    func ownOf(_ document: Document) -> JSONObject

    /// `document` with the content `shared` (a shape) and `name`, keeping its own fields and its identity.
    func withShared(_ document: Document, _ shared: JSONTree, name: String) -> Document

    func describe(_ before: JSONTree?, _ after: JSONTree?, _ name: String?, _ actor: String?) -> String

    /// The operations of a change made ready to be sent beside other people's: what is one value to a person goes whole wherever an
    /// operation has some of its fields, so two people's changes never leave it half one's and half the other's; and what is several
    /// settings sent as one object goes a setting at a time, so neither person's is lost under the other's.
    func keepWhole(_ ops: [JSONObject], after: JSONTree?) -> [JSONObject]
}

extension PackKind {
    /// Today's shape of `item`: what `PackEdit`'s reshape brings the pack's data to before an editor's first change to it.
    public func currentShape(_ localId: String, _ item: PackItemView) -> JSONTree {
        docOf(fromItem(localId, item, own: nil), carryFrom: item.data)
    }

    public func keepWhole(_ ops: [JSONObject], after: JSONTree?) -> [JSONObject] { ops }
}

/// A value that is one to a person, whose fields an editor changes together: the `fields` of the object an operation's path names,
/// wherever `at` says the path is one. Each field of a patch stands on its own in the pack (the later on each), so a patch that changed
/// some of them would let a change made elsewhere meanwhile leave the value where nobody put it.
struct WholeValue: Sendable {
    let fields: [String]
    let at: @Sendable (JSONArray) -> Bool

    /// `ops` with each patch that changes some of the fields of one of `wholes` carrying the rest of them as `after` has them, after
    /// its own; a field `after` does not hold is left out.
    static func kept(_ ops: [JSONObject], _ after: JSONTree?, _ wholes: [WholeValue]) -> [JSONObject] {
        ops.map { op in
            guard op.text("type") == "patch", let value = op["value"]?.objectValue, let path = op["path"]?.arrayValue,
                let whole = wholes.first(where: { $0.at(path) })
            else { return op }
            let missing = whole.fields.filter { !value.has($0) }
            if missing.isEmpty || missing.count == whole.fields.count { return op }
            guard let target = path.reduce(after, PackPath.step)?.objectValue else { return op }
            let rest = missing.compactMap { field in target[field].flatMap { $0.isNull ? nil : (field, $0) } }
            return rest.isEmpty ? op : op.setting("value", .object(value.merging(JSONObject(rest))))
        }
    }
}

/// Reading an operation's path.
enum PackPath {
    /// One step along it, as `PackOps` takes it: an object's field (none when it is null), or a list's element by id.
    @Sendable static func step(_ node: JSONTree?, _ segment: JSONTree) -> JSONTree? {
        if let id = segment.objectValue?["id"] {
            return node?.arrayValue?.first { $0.objectValue?["id"].map { Js.strictEquals($0, id) } ?? false }
        }
        guard let key = segment.stringValue, let value = node?.objectValue?[key], !value.isNull else { return nil }
        return value
    }

    /// Whether `path` is these fields, nil standing for any element's id, at least as long as they are (exactly, unless `prefix`).
    static func matches(_ path: JSONArray, _ parts: [String?], prefix: Bool = false) -> Bool {
        guard prefix ? path.count >= parts.count : path.count == parts.count else { return false }
        return zip(path, parts).allSatisfy { segment, part in
            if let part { segment.stringValue == part } else { segment.objectValue != nil }
        }
    }
}

/// An LZ/PZ item as a `Diagram` (usePackLz). Each person's own fields are the view (base map, LZ outline, slope map). A diagram holds
/// every field the web's shape has, so its shape is `PackLz.lzItemData`, with the fields a newer version wrote put back.
public struct LzPackKind: PackKind {
    private let env: DiagramNormalizer.Environment

    public init(env: DiagramNormalizer.Environment = DiagramNormalizer.Environment()) { self.env = env }

    public var kind: String { "lz" }

    public func shared(_ data: JSONTree?) -> JSONTree { PackLz.sharedLzData(data) }

    public func fromItem(_ localId: String, _ item: PackItemView, own: JSONObject?) -> Diagram {
        var diagram = PackLz.lzDiagramFromItem(localId, item, env)
        // The view kept on the device, read as the web reads one (a value it does not understand is the default), without the clock.
        if let view = own?["view"] {
            let options = DiagramNormalizer.Options(id: diagram.id, createdAt: diagram.createdAt, updatedAt: diagram.updatedAt)
            diagram.view = DiagramNormalizer.normalize(.object(["view": view]), options: options, env: env).view
        }
        return diagram
    }

    public func docOf(_ document: Diagram, carryFrom: JSONTree?) -> JSONTree {
        .object(PackLz.carryUnknown(carryFrom, PackLz.lzItemData(document)))
    }

    public func nameOf(_ document: Diagram) -> String { document.name }

    public func ownOf(_ document: Diagram) -> JSONObject { JSONObject([("view", .object(ModelJSON().encodeObject(document.view)))]) }

    public func withShared(_ document: Diagram, _ shared: JSONTree, name: String) -> Diagram {
        let input = Js.spread(shared).setting("id", .string(document.id)).setting("name", .string(name))
        let options = DiagramNormalizer.Options(
            savedId: document.savedId, dirty: document.dirty, createdAt: document.createdAt, updatedAt: document.updatedAt)
        // A shape has no view of its own, so the document's is kept: what someone else changed is never how this person sees it.
        var diagram = DiagramNormalizer.normalize(.object(input), options: options, env: env)
        diagram.view = document.view
        return diagram
    }

    public func describe(_ before: JSONTree?, _ after: JSONTree?, _ name: String?, _ actor: String?) -> String {
        PackLz.describeLzChange(before, after, name, actor)
    }

    /// A planning graphic's place is one value, and so is the target, a backstop's arrow and what an analysis found. A PZ marker's anchor
    /// and tip are one value, not two: its tip is a place, put where its reach and bearing from the anchor say, so a turn kept apart
    /// from a move could leave an arrow of a length and direction nobody gave it.
    public func keepWhole(_ ops: [JSONObject], after: JSONTree?) -> [JSONObject] {
        Self.analysisWhole(Self.arrowWhole(WholeValue.kept(ops, after, Self.wholes), after), after)
    }

    private static let placed = ["helicopters", "goArounds", "doghouses", "units"]

    private static let wholes = [
        WholeValue(fields: ["lat", "lon", "mgrs"]) { PackPath.matches($0, ["target"]) },
        WholeValue(fields: ["lat", "lon", "tipLat", "tipLon"]) { PackPath.matches($0, ["graphics", "pzMarkers", nil]) },
        WholeValue(fields: ["lat", "lon"]) { path in placed.contains { PackPath.matches(path, ["graphics", $0, nil]) } },
    ]

    // The id of the backstop an operation changes the arrow of; nil for any other operation.
    private static func arrowOf(_ op: JSONObject) -> JSONTree? {
        guard let path = op["path"]?.arrayValue else { return nil }
        let inside = PackPath.matches(path, ["graphics", "backstops", nil, "arrow"], prefix: true)
        let patched = PackPath.matches(path, ["graphics", "backstops", nil]) && op.text("type") == "patch" && op["value"]?["arrow"] != nil
        return inside || patched ? path[2]["id"] : nil
    }

    /// `ops` with a backstop's arrow sent whole: wherever an operation changes some of it, one patch of the backstop carries the arrow as
    /// `after` has it (null when it has none), in the place of the first such operation, and the rest go. Its tail and tip moved by one
    /// person while another aims its tip would otherwise leave a tail of one and a tip of the other.
    static func arrowWhole(_ ops: [JSONObject], _ after: JSONTree?) -> [JSONObject] {
        if !ops.contains(where: { arrowOf($0) != nil }) { return ops }
        var done: [JSONTree] = []
        return ops.compactMap { op in
            guard let id = arrowOf(op), let path = op["path"]?.arrayValue else { return op }
            let own = path.count == 3 ? op["value"]?.objectValue : nil
            if done.contains(where: { Js.strictEquals($0, id) }) {
                // What else a patch of the backstop changed stays; only its arrow has gone with the first.
                let rest = own?.removing("arrow")
                return rest.flatMap { $0.isEmpty ? nil : op.setting("value", .object($0)) }
            }
            done.append(id)
            let backstop = path.prefix(3).reduce(after, PackPath.step)
            return op.removing("after").setting("type", .string("patch")).setting("path", .array(Array(path.prefix(3))))
                .setting("value", .object((own ?? JSONObject()).setting("arrow", backstop?["arrow"] ?? .null)))
        }
    }

    // What one analysis finds: its boundary, its results, the grid's elevation and the position in words.
    private static let result = ["detectedLZ", "results", "gridElevation", "latLong"]

    private static func atAnalysis(_ op: JSONObject) -> Bool {
        op.text("type") == "patch" && op["path"]?.arrayValue.map { PackPath.matches($0, ["analysis"]) } ?? false
    }

    private static func insideResult(_ op: JSONObject) -> Bool {
        guard let path = op["path"]?.arrayValue else { return false }
        return result.contains { PackPath.matches(path, ["analysis", $0], prefix: true) }
    }

    /// `ops` with what an analysis found sent whole: one patch of the analysis carries all four as `after` has them (null included), in the
    /// place of the analysis's own patch or of the first operation inside the results, which go. Two analyses at once, of two
    /// boundaries, would otherwise leave the later one's boundary with some of the earlier one's results.
    static func analysisWhole(_ ops: [JSONObject], _ after: JSONTree?) -> [JSONObject] {
        guard let analysis = after?["analysis"]?.objectValue else { return ops }
        func touches(_ op: JSONObject) -> Bool {
            insideResult(op) || (atAnalysis(op) && result.contains { op["value"]?.objectValue?.has($0) ?? false })
        }
        guard ops.contains(where: touches), let anchor = ops.firstIndex(where: atAnalysis) ?? ops.firstIndex(where: touches) else {
            return ops
        }
        var value = (atAnalysis(ops[anchor]) ? ops[anchor]["value"]?.objectValue : nil) ?? JSONObject()
        for field in result { value = value.setting(field, analysis[field] ?? .null) }
        // The operation's own fields (its item, its sentence) stay; it becomes the patch of the analysis.
        let merged = ops[anchor].removing("after").setting("type", .string("patch")).setting("path", .array([.string("analysis")]))
            .setting("value", .object(value))
        return ops.enumerated().compactMap { i, op in i == anchor ? merged : insideResult(op) ? nil : op }
    }
}

/// A route set item as a `RouteSet` (usePackRoutes). Each person's own field is which routes they have hidden, by id.
///
/// A `RouteSet`'s routes are typed, and the types cannot hold everything a pack's set can (a plan whose altitude is null, a colour that
/// is a number, a route with no id): read and written again they would change, and that change would be sent for everyone. So the shape is
/// worked out on the JSON (`PackRoutes.routeShape`), and a document's shape is the shape of the data it was made from with the editor's
/// own changes laid over it: the difference between that data read as types and the document, as the operations `PackDiff` makes,
/// applied to the JSON. What the editor did not change goes back exactly as it came. A route the types cannot read stays where it
/// stands; unless the editor's document still has a version of it from before the pack's took that form, which is then measured as the
/// pack has it, so a change to it goes as operations at it. A route is never written beside another with its id.
///
/// Two things are written from the types, because nothing else can carry the change: where the types filled in what the data lacks, a
/// change inside it is sent as the editor's whole value of the field the data lacks; and where the routes are not a list the operations
/// can address (two with one id), they go whole.
public struct RoutePackKind: PackKind {
    public init() {}

    public var kind: String { "route" }

    // The set's own lines, FLOTs first.
    private static let lineKeys = ["flots", "phaseLines"]

    public func shared(_ data: JSONTree?) -> JSONTree { PackRoutes.sharedRouteData(data) }

    public func fromItem(_ localId: String, _ item: PackItemView, own: JSONObject?) -> RouteSet {
        let hidden = Set((own?["hidden"]?.arrayValue ?? JSONArray()).compactMap(\.stringValue).map(UTF16Key.init))
        return Self.hiding(RouteSets.parse(id: localId, savedId: nil, name: item.name, data: PackRoutes.routeShape(item.data)), hidden)
    }

    public func docOf(_ document: RouteSet, carryFrom: JSONTree?) -> JSONTree {
        let shape = PackRoutes.routeShape(carryFrom)
        let read = RouteSets.parse(id: document.id, savedId: nil, name: document.name, data: shape)
        let after = Self.typed(document)
        let measured = Self.measured(shape, read, after)
        let before = JSONTree.object(["routes": .array(measured.map(\.version))])
        let edited = JSONTree.object(["routes": .array(after)])
        if PackDiff.sameData(before, edited) { return Self.withLines(shape, document) }
        // Two routes with one id: an operation addressed by it reaches the first, whichever of them the editor changed, so they go whole.
        let whole = { Self.withLines(Self.wholeRoutes(shape, measured, after), document) }
        guard Self.addressable(shape), let ops = try? PackDiff.diffData(before, edited) else { return whole() }
        var data = JSONTree.object(shape)
        for op in ops {
            // An operation on the set itself is on its routes, which are then not a list it can address: they go whole. Any other is
            // never dropped: one that does not apply to the JSON is made coarser until it does.
            guard op["path"]?.arrayValue?.isEmpty == false,
                let next = Self.applied(data, op) ?? Self.coarsened(data, op, edited).flatMap({ Self.applied(data, $0) })
            else { return whole() }
            data = next
        }
        return data.objectValue.map { Self.withLines($0, document) } ?? data
    }

    /// `data` with the set's FLOTs and phase lines as `document` has them (the set's own fields, kept in `RouteSet.extras`): each put
    /// where it was, a new one before `routes` (a FLOT's before a phase line's, as the web's `routeSetData` writes them), one that went
    /// left out. Unchanged, `data` comes back as it was, so a set whose lines did not change sends nothing for them.
    private static func withLines(_ data: JSONObject, _ document: RouteSet) -> JSONTree {
        if lineKeys.allSatisfy({ data[$0] == document.extras[$0] }) { return .object(data) }
        var out: [(String, JSONTree)] = []
        var written: Set<String> = []
        func putMissing() {
            for key in lineKeys where !data.has(key) && !written.contains(key) {
                guard let lines = document.extras[key] else { continue }
                out.append((key, lines))
                written.insert(key)
            }
        }
        for (key, value) in data.entries {
            if key == "routes" || (key == "phaseLines" && !data.has("flots")) { putMissing() }
            if lineKeys.contains(key) {
                if let lines = document.extras[key] { out.append((key, lines)) }
            } else {
                out.append((key, value))
            }
        }
        putMissing()
        return .object(JSONObject(out))
    }

    public func nameOf(_ document: RouteSet) -> String { document.name }

    public func ownOf(_ document: RouteSet) -> JSONObject {
        JSONObject([("hidden", .array(document.routes.filter { !$0.visible }.map { .string($0.id) }))])
    }

    public func withShared(_ document: RouteSet, _ shared: JSONTree, name: String) -> RouteSet {
        let hidden = Set(document.routes.filter { !$0.visible }.map { UTF16Key($0.id) })
        let set = RouteSets.parse(id: document.id, savedId: document.savedId, name: name, data: PackRoutes.routeShape(shared))
        return Self.hiding(set, hidden)
    }

    public func describe(_ before: JSONTree?, _ after: JSONTree?, _ name: String?, _ actor: String?) -> String {
        PackRoutes.describeRouteChange(before, after, name, actor)
    }

    /// A point's place is one value, and so is each of a plan's altitude, speed and wind, the route's and each point's: 500 typed here
    /// with MSL chosen there would otherwise leave 500 MSL, which nobody gave. A point's own values are each their own setting, though.
    public func keepWhole(_ ops: [JSONObject], after: JSONTree?) -> [JSONObject] {
        Self.pointValuesApart(WholeValue.kept(ops, after, Self.wholes))
    }

    // `["routes", {id}, "plan", name]` or `["routes", {id}, "plan", "perPoint", point, name]`: a route's plan value, or a point's own.
    private static func isPlanValue(_ path: JSONArray, _ name: String) -> Bool {
        if PackPath.matches(path, ["routes", nil, "plan", name]) { return true }
        return path.count == 6 && PackPath.matches(path, ["routes", nil, "plan", "perPoint"], prefix: true) && path[4].stringValue != nil
            && path[5].stringValue == name
    }

    private static let wholes = [
        WholeValue(fields: ["lat", "lon"]) { PackPath.matches($0, ["routes", nil, "points", nil]) },
        WholeValue(fields: ["value", "ref"]) { isPlanValue($0, "altitude") },
        WholeValue(fields: ["value", "type"]) { isPlanValue($0, "airspeed") },
        WholeValue(fields: ["dirTrue", "speedKts"]) { isPlanValue($0, "wind") },
    ]

    /// `ops` with the values given to a point that had none of its own sent as the settings they are: a patch of `perPoint` gives such a
    /// point its entry whole, and the later of two people giving one point its first values at once would replace the other's. Each value
    /// goes instead as a `set` of its own, which makes the entry where the pack has none and leaves the rest of one it has.
    private static func pointValuesApart(_ ops: [JSONObject]) -> [JSONObject] {
        ops.flatMap { op -> [JSONObject] in
            guard op.text("type") == "patch", let path = op["path"]?.arrayValue, let value = op["value"]?.objectValue,
                PackPath.matches(path, ["routes", nil, "plan", "perPoint"])
            else { return [op] }
            // An entry with nothing in it would make nothing: it goes as it is.
            let entries = value.entries.compactMap { entry in
                entry.value.objectValue.flatMap { $0.isEmpty ? nil : (point: entry.key, values: $0) }
            }
            if entries.isEmpty { return [op] }
            let rest = value.entries.filter { $0.value.objectValue?.isEmpty ?? true }.map { ($0.key, $0.value) }
            let kept = rest.isEmpty ? [] : [op.setting("value", .object(JSONObject(rest)))]
            return kept
                + entries.flatMap { point, values in
                    values.entries.map { field, value in
                        op.setting("type", .string("set")).setting("path", .array(path.elements + [.string(point), .string(field)]))
                            .setting("value", value)
                    }
                }
        }
    }

    // `data` with `op` applied, or nil when it does not apply.
    private static func applied(_ data: JSONTree, _ op: JSONObject) -> JSONTree? {
        let items = PackItems([("set", PackItemState(kind: "route", name: "", data: data))])
        let result = PackOps.apply(items, .object(op.setting("item", .string("set"))))
        return result.status == .applied ? result.items["set"]?.data : nil
    }

    /// `op`, which does not apply to `data`, as a patch that does: at the deepest object on its way that `data` has, setting the next field
    /// to the editor's whole value of it. Nil when that object is the set itself.
    private static func coarsened(_ data: JSONTree, _ op: JSONObject, _ after: JSONTree) -> JSONObject? {
        var path = op["path"]?.arrayValue?.elements ?? []
        if op.text("type") == "remove" { path.removeLast() }
        var node: JSONTree? = data
        var deepest = -1
        for (depth, segment) in path.enumerated() {
            if node?.objectValue != nil, segment.stringValue != nil { deepest = depth }
            node = PackPath.step(node, segment)
            if node == nil { break }
        }
        guard deepest >= 1, let field = path[deepest].stringValue, let value = path[...deepest].reduce(after, PackPath.step) else {
            return nil
        }
        return JSONObject([("type", .string("patch")), ("path", .array(Array(path[..<deepest]))), ("value", .object([field: value]))])
    }

    /// A route of the pack's set that the editor's routes are measured against: `json` as the pack has it, and `version`, what it is
    /// compared as.
    private struct Measured {
        let json: JSONTree
        let version: JSONTree
    }

    /// The routes of the pack's set that the editor's are measured against, in their order: each the types read, as they write it; and one
    /// they cannot read only when the editor has a route with its id and the pack has no route with it that they can, as the pack has it.
    private static func measured(_ shape: JSONObject, _ read: RouteSet, _ after: [JSONTree]) -> [Measured] {
        let readableIds = Set(read.routes.map { UTF16Key($0.id) })
        let editorIds = Set(after.compactMap { $0["id"]?.stringValue.map(UTF16Key.init) })
        // Each route the types read, as they wrote it, in the order the pack has them.
        var typed = typed(read).makeIterator()
        var measured: [Measured] = []
        var taken: Set<UTF16Key> = []
        for route in shape["routes"]?.arrayValue ?? JSONArray() {
            if !read.unreadable.contains(where: { $0.isIdentical(to: route) }) {
                if let version = typed.next() { measured.append(Measured(json: route, version: version)) }
            } else if let id = route["id"]?.stringValue.map(UTF16Key.init), editorIds.contains(id), !readableIds.contains(id),
                taken.insert(id).inserted
            {
                measured.append(Measured(json: route, version: route))
            }
        }
        return measured
    }

    // Whether no two routes of the pack's set share an id: an operation finds a route by its id, and takes the first that has it.
    private static func addressable(_ shape: JSONObject) -> Bool {
        let ids = (shape["routes"]?.arrayValue ?? JSONArray()).compactMap { $0.objectValue?["id"].flatMap(Js.idKey) }
        return Set(ids).count == ids.count
    }

    // The set with the editor's routes written whole, in the places of the routes they were measured against (any more follow): one the
    // editor did not change goes back as it came, wherever it now stands, and one left alone keeps its place.
    private static func wholeRoutes(_ shape: JSONObject, _ measured: [Measured], _ after: [JSONTree]) -> JSONObject {
        var came = measured
        var mine = after.map { edited -> JSONTree in
            guard let same = came.firstIndex(where: { PackDiff.sameData($0.version, edited) }) else { return edited }
            return came.remove(at: same).json
        }[...]
        var routes: [JSONTree] = []
        for route in shape["routes"]?.arrayValue ?? JSONArray() {
            if !measured.contains(where: { $0.json.isIdentical(to: route) }) {
                routes.append(route)
            } else if let next = mine.popFirst() {
                routes.append(next)
            }
        }
        return shape.setting("routes", .array(routes + mine))
    }

    private static func hiding(_ set: RouteSet, _ hidden: Set<UTF16Key>) -> RouteSet {
        if hidden.isEmpty { return set }
        var out = set
        for i in out.routes.indices where hidden.contains(UTF16Key(out.routes[i].id)) { out.routes[i].visible = false }
        return out
    }

    // The routes the types could read, as they write them, without each person's own fields: what an editor's change is measured on.
    private static func typed(_ set: RouteSet) -> [JSONTree] {
        var bare = set
        bare.extras = JSONObject()
        bare.unreadable = []
        return (RouteSets.serialize(bare)["routes"]?.arrayValue ?? JSONArray()).map { .object(PackRoutes.withoutOwn($0)) }
    }
}

/// A mission pack's set of threats as the threat store holds it: under the editor's id for the item (`PackRef`).
public struct PackThreatSet: Sendable, Equatable {
    public var id: String
    public var name: String
    public var document: ThreatSetDocument

    public init(id: String, name: String, document: ThreatSetDocument) {
        self.id = id
        self.name = name
        self.document = document
    }
}

/// A threat set item as a `PackThreatSet` (`usePackThreats`). Each person's own fields are which threats they have hidden, by id, and their
/// terrain masks, which stay in memory. A threat the types here cannot hold is written back as it came, after the others.
public struct ThreatPackKind: PackKind {
    public init() {}

    public var kind: String { "threatset" }

    // Where a threat is, is one value: a move north here and a typed grid there would otherwise leave it at half of each.
    private static let wholes = [WholeValue(fields: ["lat", "lon"]) { PackPath.matches($0, ["threats", nil]) }]

    public func shared(_ data: JSONTree?) -> JSONTree { PackThreats.sharedThreatData(data) ?? .null }

    public func fromItem(_ localId: String, _ item: PackItemView, own: JSONObject?) -> PackThreatSet {
        let hidden = Set((own?["hidden"]?.arrayValue ?? JSONArray()).compactMap(\.stringValue).map(UTF16Key.init))
        var document = Self.typed(PackThreats.threatSetFromItem(item.data, previous: nil))
        for i in document.threats.indices where hidden.contains(UTF16Key(document.threats[i].entry.id)) {
            document.threats[i].entry.visible = false
        }
        return PackThreatSet(id: localId, name: item.name, document: document)
    }

    public func docOf(_ document: PackThreatSet, carryFrom: JSONTree?) -> JSONTree {
        PackThreats.sharedThreatData(.object(ThreatSets.write(document.document, maskBudget: 0))) ?? .null
    }

    public func nameOf(_ document: PackThreatSet) -> String { document.name }

    public func ownOf(_ document: PackThreatSet) -> JSONObject {
        JSONObject([("hidden", .array(document.document.threats.filter { !$0.entry.visible }.map { .string($0.entry.id) }))])
    }

    public func withShared(_ document: PackThreatSet, _ shared: JSONTree, name: String) -> PackThreatSet {
        let previous = JSONTree.object(ThreatSets.write(document.document, maskBudget: .max))
        return PackThreatSet(id: document.id, name: name, document: Self.typed(PackThreats.threatSetFromItem(shared, previous: previous)))
    }

    public func describe(_ before: JSONTree?, _ after: JSONTree?, _ name: String?, _ actor: String?) -> String {
        PackThreats.describeThreatChange(before, after, name, actor)
    }

    public func keepWhole(_ ops: [JSONObject], after: JSONTree?) -> [JSONObject] { WholeValue.kept(ops, after, Self.wholes) }

    // A read set as the types hold it. A threat with an id that is not text, or is empty, could not be found again by id here, and stays
    // as it came.
    private static func typed(_ read: PackThreats.Read) -> ThreatSetDocument {
        let named = read.threats.filter { Js.filled($0.text("id")) != nil }
        let odd = read.threats.filter { Js.filled($0.text("id")) == nil }.map(JSONTree.object)
        let document = ThreatSets.read(JSONObject([("threats", .array(named.map(JSONTree.object)))]))
        return ThreatSetDocument(
            threats: document.threats, unreadable: (document.unreadable + odd + read.unreadable).map(PackThreats.sharedThreat),
            version: read.version, extras: read.extras)
    }
}
