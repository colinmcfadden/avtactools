import CoreJS
import CoreModel

/// One item of a mission pack as the operations see it: `data` is the JSON the library saves for its kind (an LZ's `lz_data`, a route
/// set's `route_data`, a point set's list of points), and JSON null once the item is deleted.
public struct PackItemState: Sendable, Equatable {
    public var kind: String
    public var name: String
    public var data: JSONTree
    public var deleted: Bool

    public init(kind: String, name: String, data: JSONTree, deleted: Bool = false) {
        self.kind = kind
        self.name = name
        self.data = data
        self.deleted = deleted
    }

    /// Whether nothing of the item changed, told by its data's instance.
    public func isIdentical(to other: PackItemState?) -> Bool {
        guard let other else { return false }
        return kind == other.kind && Js.same(name, other.name) && deleted == other.deleted && data.isIdentical(to: other.data)
    }
}

public typealias PackItems = OrderedMap<PackItemState>

/// How an operation went: applied, skipped (well formed, but what it edits is gone or in the way) or invalid (malformed).
public enum OpStatus: String, Sendable { case applied, skipped, invalid }

/// The items after an operation, and how it went. `reason` says why it was skipped or invalid, in the web's words.
public struct OpResult: Sendable {
    public let items: PackItems
    public let status: OpStatus
    public let reason: String?
}

/// What one edit does to a mission pack's items: the web's `packOps.js`, which the server (`backend/pack_ops.py`) follows too, held to
/// every case of `contracts/fixtures/packs/ops.json`. Edits are addressed by stable ids ("move helicopter h-3 on diagram d-1"), never
/// by a position in a list, so two people editing different things never collide and two editing the same field leave the later one in
/// the server's order. See docs/MISSION_PACKS.md.
///
/// Only the objects and lists on the edited path are new; everything else keeps its instance, which is what lets a caller tell cheaply
/// what an edit touched.
public enum PackOps {
    // Only a point set holds a list. A `document` (docs/DOCUMENTS.md §7) is made and given a new version only by the server, and a
    // `maplayer` likewise; the rules here are the same for every kind: what a client may send is the server's to refuse.
    public static let itemKinds = ["lz", "route", "pointset", "brief", "threatset", "document", "maplayer"]

    /// What a client may send. `item.replace` is the server's own (update from original).
    public static let clientOpTypes = ["item.create", "item.delete", "item.rename", "set", "patch", "upsert", "insert", "remove"]
    public static let serverOpTypes = ["item.replace"]
    public static let maxNameLength = 100

    // A key that would reach an object's prototype in JavaScript. Refused everywhere, so every client agrees on what is malformed.
    static let forbiddenKeys: Set<String> = ["__proto__", "constructor", "prototype"]

    private static let targetMissing = "target_missing"
    private static let notAnObject = "not_an_object"
    private static let notAnArray = "not_an_array"

    /// An item's uuid as the server allows one: `[A-Za-z0-9][A-Za-z0-9_.:-]{0,63}`, the whole text.
    public static func isItemId(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard (1...64).contains(bytes.count) else { return false }
        func alphanumeric(_ b: UInt8) -> Bool {
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(b) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(b)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b)
        }
        return alphanumeric(bytes[0]) && bytes.dropFirst().allSatisfy { alphanumeric($0) || "_.:-".utf8.contains($0) }
    }

    /// Why `op` is malformed, or nil. A malformed operation is a client's bug: the server refuses its whole batch.
    public static func validate(_ op: JSONTree?) -> String? {
        guard let op = op?.objectValue else { return "bad_op" }
        guard let type = op.text("type"), clientOpTypes.contains(type) || serverOpTypes.contains(type) else { return "unknown_type" }
        guard let item = op.text("item"), isItemId(item) else { return "bad_item" }
        let value = op["value"]
        switch type {
        case "item.create":
            guard let kind = op.text("kind"), itemKinds.contains(kind) else { return "bad_kind" }
            guard isName(op["name"]) else { return "bad_name" }
            return (kind == "pointset" ? op["data"]?.arrayValue != nil : op["data"]?.objectValue != nil) ? nil : "bad_data"
        case "item.rename": return isName(op["name"]) ? nil : "bad_name"
        case "item.delete": return nil
        case "item.replace": return op["data"]?.objectValue != nil || op["data"]?.arrayValue != nil ? nil : "bad_data"
        default: break
        }
        guard let path = op["path"]?.arrayValue, path.allSatisfy({ isKeySegment($0) || isIdSegment($0) }) else { return "bad_path" }
        let last = path.last
        switch type {
        case "set":
            if path.isEmpty { return "bad_path" }
            guard let value else { return "bad_value" }
            // Setting an element whole keeps its identity.
            if isIdSegment(last), !(value["id"] != nil && Js.strictEquals(value["id"], last?["id"])) { return "bad_value" }
            return nil
        case "patch":
            guard let value = value?.objectValue else { return "bad_value" }
            return isIdSegment(last) && value.has("id") && !Js.strictEquals(value["id"], last?["id"]) ? "bad_value" : nil
        case "upsert": return isElement(value) ? nil : "bad_value"
        case "insert":
            guard let after = op["after"], after.isNull || Js.isId(after) else { return "bad_after" }
            return isElement(value) ? nil : "bad_value"
        default: return isIdSegment(last) ? nil : "bad_path"  // remove
        }
    }

    /// Applies one operation. A skipped or invalid one gives back `items` itself; an applied one gives items in which only the one it
    /// edited is new (in its old place, or last if it is new).
    public static func apply(_ items: PackItems, _ op: JSONTree) -> OpResult {
        if let invalid = validate(op) { return OpResult(items: items, status: .invalid, reason: invalid) }
        // validate has made sure of the shape from here on.
        guard let op = op.objectValue, let type = op.text("type"), let uuid = op.text("item") else {
            return OpResult(items: items, status: .invalid, reason: "bad_op")
        }
        func skipped(_ reason: String) -> OpResult { OpResult(items: items, status: .skipped, reason: reason) }
        func applied(_ item: PackItemState) -> OpResult {
            var next = items
            next[uuid] = item
            return OpResult(items: next, status: .applied, reason: nil)
        }
        let current = items[uuid]
        if type == "item.create" {
            // A deleted item's uuid is never reused.
            if current != nil { return skipped("item_exists") }
            return applied(PackItemState(kind: op.text("kind") ?? "", name: op.text("name") ?? "", data: op["data"] ?? .null))
        }
        guard var item = current, !item.deleted else { return skipped("item_missing") }
        switch type {
        case "item.rename":
            item.name = op.text("name") ?? ""
            return applied(item)
        case "item.delete":
            // Deleted means gone: the content is not kept.
            return applied(PackItemState(kind: item.kind, name: "", data: .null, deleted: true))
        case "item.replace":
            let data = op["data"] ?? .null
            if item.kind == "pointset", data.arrayValue == nil { return skipped(notAnArray) }
            if item.kind != "pointset", data.objectValue == nil { return skipped(notAnObject) }
            item.data = data
            return applied(item)
        default:
            switch edit(item.data, type, op) {
            case .success(let data):
                item.data = data
                return applied(item)
            case .failure(let failure): return skipped(failure.reason)
            }
        }
    }

    // MARK: - Validation

    private static func isKeySegment(_ segment: JSONTree) -> Bool { segment.stringValue.map { !forbiddenKeys.contains($0) } ?? false }

    private static func isIdSegment(_ segment: JSONTree?) -> Bool {
        guard let object = segment?.objectValue, object.count == 1 else { return false }
        return Js.isId(object["id"])
    }

    private static func isElement(_ value: JSONTree?) -> Bool { Js.isId(value?.objectValue?["id"]) }

    // Not blank, and at most 100 characters counted as code points (as Python and the web's Array.from count them).
    private static func isName(_ value: JSONTree?) -> Bool {
        guard let name = value?.stringValue else { return false }
        let blank: Set<Unicode.Scalar> = [" ", "\t", "\n", "\r"]
        return name.unicodeScalars.contains { !blank.contains($0) } && name.unicodeScalars.count <= maxNameLength
    }

    // MARK: - Edits

    private enum Segment {
        case key(String)
        case id(JSONTree)
    }

    private struct Skipped: Error { let reason: String }

    private typealias Edit = Result<JSONTree, Skipped>

    private static func failed(_ reason: String) -> Edit { .failure(Skipped(reason: reason)) }

    private static func edit(_ data: JSONTree, _ type: String, _ op: JSONObject) -> Edit {
        let path = (op["path"]?.arrayValue ?? JSONArray()).compactMap { segment -> Segment? in
            if let id = segment.objectValue?["id"] { return .id(id) }
            return segment.stringValue.map(Segment.key)
        }[...]
        let value = op["value"] ?? .null
        switch type {
        case "set": return set(data, path, value)
        case "patch":
            guard let patch = value.objectValue else { return failed(notAnObject) }
            return at(data, path) { node in node.objectValue.map { .success(.object($0.merging(patch))) } ?? failed(notAnObject) }
        case "upsert":
            return inList(data, path) { list in
                guard let id = value["id"], let index = indexOf(id, in: list) else {
                    return .success(.array(JSONArray(list.elements + [value])))
                }
                guard let old = list[index].objectValue, let new = value.objectValue else { return failed(notAnObject) }
                return .success(.array(list.replacing(index, with: .object(old.merging(new)))))
            }
        case "insert":
            // After the element with id `after`; first when `after` is null; last when that element is gone.
            let after = op["after"] ?? .null
            return inList(data, path) { list in
                if let id = value["id"], indexOf(id, in: list) != nil { return failed("element_exists") }
                var elements = list.elements
                elements.insert(value, at: after.isNull ? 0 : indexOf(after, in: list).map { $0 + 1 } ?? elements.count)
                return .success(.array(JSONArray(elements)))
            }
        default:  // remove
            guard case .id(let id)? = path.last else { return failed("bad_path") }
            return at(data, path.dropLast()) { node in
                guard let list = node.arrayValue else { return failed(notAnArray) }
                guard let index = indexOf(id, in: list) else { return failed(targetMissing) }
                var elements = list.elements
                elements.remove(at: index)
                return .success(.array(JSONArray(elements)))
            }
        }
    }

    private static func indexOf(_ id: JSONTree, in list: JSONArray) -> Int? {
        list.firstIndex { element in element.objectValue?["id"].map { Js.strictEquals($0, id) } ?? false }
    }

    // Follows `path` without making anything, edits what it ends at, and rebuilds the way back. A key that is missing or null is
    // "target_missing", as is an id no element has.
    private static func at(_ node: JSONTree, _ path: ArraySlice<Segment>, _ edit: (JSONTree) -> Edit) -> Edit {
        guard let segment = path.first else { return edit(node) }
        switch segment {
        case .key(let name):
            guard let object = node.objectValue else { return failed(notAnObject) }
            guard let child = object[name], !child.isNull else { return failed(targetMissing) }
            return at(child, path.dropFirst(), edit).map { .object(object.setting(name, $0)) }
        case .id(let id):
            guard let list = node.arrayValue else { return failed(notAnArray) }
            guard let index = indexOf(id, in: list) else { return failed(targetMissing) }
            return at(list[index], path.dropFirst(), edit).map { .array(list.replacing(index, with: $0)) }
        }
    }

    // Sets a field. Objects missing (or null) on the way are made, unless an id has to be found inside one, which can never succeed.
    private static func set(_ node: JSONTree, _ path: ArraySlice<Segment>, _ value: JSONTree) -> Edit {
        guard let segment = path.first else { return failed("bad_path") }
        let rest = path.dropFirst()
        switch segment {
        case .key(let name):
            guard let object = node.objectValue else { return failed(notAnObject) }
            if rest.isEmpty { return .success(.object(object.setting(name, value))) }
            if let child = object[name], !child.isNull { return set(child, rest, value).map { .object(object.setting(name, $0)) } }
            // A path is as long as whoever sent it made it: a tree deeper than any this app reads would end it as it is freed.
            guard rest.count < JSONTree.defaultMaxDepth else { return failed(targetMissing) }
            var made = value
            for step in rest.reversed() {
                guard case .key(let key) = step else { return failed(targetMissing) }
                made = .object([key: made])
            }
            return .success(.object(object.setting(name, made)))
        case .id(let id):
            guard let list = node.arrayValue else { return failed(notAnArray) }
            guard let index = indexOf(id, in: list) else { return failed(targetMissing) }
            if rest.isEmpty { return .success(.array(list.replacing(index, with: value))) }
            return set(list[index], rest, value).map { .array(list.replacing(index, with: $0)) }
        }
    }

    // Edits the list `path` names, which is made, empty, if its last key is missing or null.
    private static func inList(_ root: JSONTree, _ path: ArraySlice<Segment>, _ change: (JSONArray) -> Edit) -> Edit {
        guard let last = path.last else { return root.arrayValue.map(change) ?? failed(notAnArray) }
        return at(root, path.dropLast()) { parent in
            switch last {
            case .key(let name):
                guard let object = parent.objectValue else { return failed(notAnObject) }
                let list: JSONArray
                switch object[name] {
                case nil, .null?: list = JSONArray()
                case .array(let found)?: list = found
                default: return failed(notAnArray)
                }
                return change(list).map { .object(object.setting(name, $0)) }
            // Only objects are found by id, so an element is never a list: this only says why not.
            case .id(let id):
                guard let list = parent.arrayValue else { return failed(notAnArray) }
                return failed(indexOf(id, in: list) == nil ? targetMissing : notAnArray)
            }
        }
    }
}
