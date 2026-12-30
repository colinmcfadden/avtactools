import CoreJS

/// The pack and the item a local id names.
public struct PackItemRef: Sendable, Hashable {
    public let pack: String
    public let item: String

    public init(pack: String, item: String) {
        self.pack = pack
        self.item = item
    }
}

/// The id a pack item has in an editor here (a diagram, a set of routes, a set of points): it names the pack and the item, so what is a
/// pack's can be told from what is this person's own, and from another pack's. The web's `packRef.js`.
public enum PackRef {
    public static func localId(_ pack: String, _ item: String) -> String { "pack:\(pack):\(item)" }

    /// The pack and item of an id `localId` made, else nil (a library record's id, or none): the web's `/^pack:([^:]+):(.+)$/`, whose
    /// `.` stops at a line break.
    public static func parse(_ id: String?) -> PackItemRef? {
        guard let id, id.hasPrefix("pack:") else { return nil }
        let rest = id.dropFirst(5)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let pack = rest[..<colon]
        let item = rest[rest.index(after: colon)...]
        let breaks: Set<Unicode.Scalar> = ["\n", "\r", "\u{2028}", "\u{2029}"]
        guard !pack.isEmpty, !item.isEmpty, !item.unicodeScalars.contains(where: breaks.contains) else { return nil }
        return PackItemRef(pack: String(pack), item: String(item))
    }
}

/// One item of an open pack as the editors see it: the web's `{uuid, kind, name, data}` that useMissionPack lists. `data` is the same
/// instance as the session's view of it, so a caller can tell cheaply whether it changed. `info` is what the server says about the item
/// besides its content (who made it, where it was copied from), and `pendingCreate` says it was made here and the server has not taken
/// it yet.
public struct PackItemView: Sendable {
    public var uuid: String
    public var kind: String
    public var name: String
    public var data: JSONTree
    public var info: JSONObject?
    public var pendingCreate: Bool

    public init(uuid: String, kind: String, name: String, data: JSONTree, info: JSONObject? = nil, pendingCreate: Bool = false) {
        self.uuid = uuid
        self.kind = kind
        self.name = name
        self.data = data
        self.info = info
        self.pendingCreate = pendingCreate
    }

    /// Whether nothing about the item changed, told by instance.
    public func isIdentical(to other: PackItemView) -> Bool {
        uuid == other.uuid && kind == other.kind && Js.same(name, other.name) && pendingCreate == other.pendingCreate && info === other.info
            && data.isIdentical(to: other.data)
    }
}

/// A version of a pack item as an editor has it: its name and its document in the item's shape.
public struct EditVersion: Sendable {
    public var name: String?
    public var doc: JSONTree?

    public init(name: String?, doc: JSONTree?) {
        self.name = name
        self.doc = doc
    }
}

/// What one change is sent as: the operations, in order, and what the item is called once they are taken.
public struct ComposedEdit: Sendable {
    public let ops: [JSONObject]
    public let name: String
}

/// The sentence for a change to an item's content, for the history: before, after, the item's name, who did it.
public typealias ChangeSentence = (JSONTree?, JSONTree?, String?, String?) -> String

/// What one change an editor made to a pack item is sent as: the web's `packEdit.js` (`composeEdit`), held to every case of
/// `contracts/fixtures/packs/edit.json`.
public enum PackEdit {
    /// The operations for item `uuid` that carry the editor's change (`mine`) since the version it was last in step with (`base`), or
    /// nil when there is none.
    ///
    ///  - An `item.rename` first, when the editor's name, trimmed as JavaScript trims, is not blank and is not `base.name`.
    ///  - Then, only when the content changed: the operations that bring the pack's data into today's shape (from `shared` to
    ///    `current`), so every path of the change exists; then the change itself, from `base.doc` to `mine.doc`.
    ///  - Every operation carries one summary: the sentence for the change when the content changed, else the rename's.
    public static func composeEdit(
        uuid: String, base: EditVersion, mine: EditVersion, item: PackItemView, shared: () -> JSONTree?, current: () -> JSONTree?,
        describe: ChangeSentence, actor: String?
    ) throws(PackDiffError) -> ComposedEdit? {
        let name = Js.trim(mine.name ?? "")
        let renamed = !name.isEmpty && !Js.same(name, base.name)
        let changes = try PackDiff.diffItem(uuid, base.doc, mine.doc)
        if !renamed && changes.isEmpty { return nil }
        let reshape = changes.isEmpty ? [] : try PackDiff.diffItem(uuid, shared(), current())
        let rename =
            renamed ? [JSONObject([("type", .string("item.rename")), ("item", .string(uuid)), ("name", .string(name))])] : []
        let summary =
            changes.isEmpty
            ? PackSentences.renameSummary(actor, base.name ?? "", name)
            : describe(base.doc, mine.doc, name.isEmpty ? item.name : name, actor)
        let ops = (rename + reshape + changes).map { $0.setting("summary", .string(summary)) }
        return ComposedEdit(ops: ops, name: renamed ? name : base.name ?? "")
    }
}

/// What a person does to a pack's items besides editing them: the pure part of the web's `packActions.js`.
public enum PackActions {
    /// A version of an item in the form the library keeps each kind (`libraryData`, held to `shared.json`): an LZ/PZ's document, a
    /// set's points and a set of threats as they are; a route set's sketched routes as `{version: 1, routes}` with its `flots` and
    /// `phaseLines` beside them when it has any. A document has no such form (nil): the Library is given a pack's document only by the
    /// server's own route, which copies the files it checked.
    public static func libraryData(_ kind: String, _ data: JSONTree?) -> JSONTree? {
        if kind == "document" || kind == "maplayer" { return nil }
        if kind == "lz" || kind == "pointset" || kind == "threatset" { return data }
        let set = data?.objectValue
        var saved: [(String, JSONTree)] = [("version", .number(1))]
        // The lines kept beside the routes, FLOTs first: what is not an object with an id is none, and a key with none is left out.
        for key in ["flots", "phaseLines"] {
            let lines = (set?[key]?.arrayValue ?? JSONArray()).filter { $0.objectValue?.has("id") ?? false }
            if !lines.isEmpty { saved.append((key, .array(lines))) }
        }
        saved.append(("routes", .array(set?["routes"]?.arrayValue ?? JSONArray())))
        return .object(JSONObject(saved))
    }
}
