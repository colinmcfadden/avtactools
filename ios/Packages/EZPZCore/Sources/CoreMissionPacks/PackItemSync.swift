import CoreJS

/// What an editor's copy of a pack item was last in step with: the web's baseline in `usePackItemSync.js`.
///
/// `data` is the pack's data for the item then, compared by instance; it is nil right after a send (`justSent`) until the next pass
/// compares the editor with the pack again. `doc` is the editor's shape of it then, which the next change is measured from. `carryFrom` is
/// the pack's data the editor last took, which keeps what this version cannot hold.
public struct PackBaseline: Sendable {
    public var data: JSONTree?
    public var name: String
    public var doc: JSONTree?
    public var carryFrom: JSONTree?

    /// Right after a send: what the pack has is not what it was in step with, until the next pass compares them.
    public var justSent: Bool { data == nil }
}

/// What one pass does for an item open in an editor.
public enum Reconcile: Sendable {
    /// In step, and nothing waits.
    case nothing
    /// The editor has what the pack has (or sees the item for the first time): remember the item as it is.
    case settle
    /// A change made here waits: send it once the item has been still.
    case sendLater
    /// Someone else's change arrived while one made here waits: send this one now, and the pass after the send takes theirs.
    case flushFirst
    /// The pack has someone else's change: put its version into the editor.
    case takeTheirs
    /// A change made here in a pack that takes nothing from this person: the pack's version is put back, and the person told.
    case putBack
    /// The pack has no such item any more: it leaves the editor, and its baseline is forgotten.
    case removed
}

/// What one change made here is sent as: `ops` in order, and the name and shape the editor had then.
public struct FlushPlan: Sendable {
    public var ops: [JSONObject]
    public var sentName: String
    public var sentDoc: JSONTree?
}

/// How to take the pack's version of an item: the baseline to remember first, then `apply` to each version of the document.
public struct TakeTheirs<Document> {
    public let baseline: PackBaseline
    public let apply: (Document) -> Document
}

/// The decisions of the web's `usePackItemSync.js`, without the timing or the editor (Android's `PackItemSync`): when an item open in an
/// editor sends what was changed here, when it takes someone else's change, when it is put back, and when it leaves. The caller holds each
/// open item's baseline (nil until the first pass sees it), runs `reconcile` whenever the pack's state, the open document or a send
/// changes, and does what it says.
///
/// What is sent is always the change from the version the editor was last in step with, never from the pack's latest, so it lands on top
/// of whatever others did meanwhile and both stand (on one field, the later). A change waiting here is sent before anyone else's is taken.
public enum PackItemSync {
    private static let item = "it"

    public static func settled(_ item: PackItemView, shape: JSONTree?) -> PackBaseline {
        PackBaseline(data: item.data, name: item.name, doc: shape, carryFrom: item.data)
    }

    /// Whether the editor's version differs from what it was last in step with: its content, or its name trimmed.
    public static func changedHere(_ base: PackBaseline, _ mine: EditVersion) -> Bool {
        !PackDiff.sameData(mine.doc, base.doc) || !Js.same(Js.trim(mine.name ?? ""), base.name)
    }

    /// What one pass does (the effect in `usePackItemSync.js`, branch for branch). `theirShape` is today's shape of `item`, asked only
    /// when needed.
    public static func reconcile(
        _ base: PackBaseline?, _ item: PackItemView?, _ mine: EditVersion, readOnly: Bool, theirShape: () -> JSONTree?
    ) -> Reconcile {
        guard let item else { return base != nil ? .removed : .nothing }
        guard let base else { return .settle }
        let changed = changedHere(base, mine)
        if base.justSent {
            // Still being changed: that goes once it is still, and is compared with the pack after.
            if changed { return .sendLater }
            return !PackDiff.sameData(theirShape(), base.doc) || !Js.same(item.name, base.name) ? .takeTheirs : .settle
        }
        if !item.data.isIdentical(to: base.data) || !Js.same(item.name, base.name) {
            if changed { return .flushFirst }
            return !PackDiff.sameData(theirShape(), mine.doc) || !Js.same(item.name, mine.name ?? "") ? .takeTheirs : .settle
        }
        if !changed { return .nothing }
        return readOnly ? .putBack : .sendLater
    }

    /// The baseline once the pack has `plan`'s operations.
    public static func sent(_ base: PackBaseline, _ plan: FlushPlan) -> PackBaseline {
        PackBaseline(data: nil, name: plan.sentName, doc: plan.sentDoc, carryFrom: base.carryFrom)
    }

    /// `doc`, one version of an editor's document as a shape, with `delta` applied in order as the pack applies operations. An operation
    /// whose target that version lacks (an older undo step) is passed over.
    public static func rebase(_ doc: JSONTree?, _ delta: [JSONObject], kind: String) -> JSONTree? {
        guard let doc else { return nil }
        var items: PackItems = [item: PackItemState(kind: kind, name: "", data: doc)]
        for op in delta { items = PackOps.apply(items, .object(op.setting("item", .string(item)))).items }
        return items[item]?.data
    }

    // MARK: - The same, for an editor's document of a kind

    /// The editor's `document` as `reconcile` and `flushPlan` read it, keeping what `base` (or `item`) carries.
    public static func mine<K: PackKind>(_ kind: K, _ base: PackBaseline?, _ item: PackItemView?, _ document: K.Document) -> EditVersion {
        EditVersion(name: kind.nameOf(document), doc: kind.docOf(document, carryFrom: base?.carryFrom ?? item?.data))
    }

    public static func reconcile<K: PackKind>(
        _ kind: K, _ localId: String, _ base: PackBaseline?, _ item: PackItemView?, _ document: K.Document, readOnly: Bool
    ) -> Reconcile {
        reconcile(base, item, mine(kind, base, item, document), readOnly: readOnly) { item.map { kind.currentShape(localId, $0) } }
    }

    public static func settled<K: PackKind>(_ kind: K, _ localId: String, _ item: PackItemView) -> PackBaseline {
        settled(item, shape: kind.currentShape(localId, item))
    }

    /// What the editor's `document` is sent as, by `actor`, each value that is one to a person sent whole; nil when nothing changed since
    /// `base`. A rename first; then, only with a change to the content, whatever brings the pack's data to today's shape; then the change
    /// from `base`'s document. Throws when the content would have to be replaced whole.
    public static func flushPlan<K: PackKind>(
        _ kind: K, _ localId: String, _ base: PackBaseline, _ item: PackItemView, _ document: K.Document, actor: String?
    ) throws(PackDiffError) -> FlushPlan? {
        let mine = mine(kind, base, item, document)
        guard
            let edit = try PackEdit.composeEdit(
                uuid: item.uuid, base: EditVersion(name: base.name, doc: base.doc), mine: mine, item: item,
                shared: { kind.shared(item.data) }, current: { kind.currentShape(localId, item) }, describe: kind.describe, actor: actor)
        else { return nil }
        return FlushPlan(ops: kind.keepWhole(edit.ops, after: mine.doc), sentName: edit.name, sentDoc: mine.doc)
    }

    /// How an editor takes the pack's version of `item` without breaking its undo. Remember the baseline first, then apply to every
    /// version of the document the editor holds: someone else's change since `base` is laid over each one's own shape, keeping its own
    /// fields. The version showing then becomes exactly the pack's; an older one keeps what this person did there, with the other's change
    /// carried in, so undo takes back only this person's own steps. With no `base`, or a change that would replace the content whole, each
    /// version takes the pack's whole shape.
    public static func takeTheirs<K: PackKind>(
        _ kind: K, _ localId: String, _ base: PackBaseline?, _ item: PackItemView
    ) -> TakeTheirs<K.Document> {
        let theirs = kind.currentShape(localId, item)
        let baseline = settled(item, shape: theirs)
        guard let base, let delta = try? PackDiff.diffData(base.doc, theirs) else {
            return TakeTheirs(baseline: baseline) { kind.withShared($0, theirs, name: item.name) }
        }
        // A value that is one to a person (a route point's place) is carried into an older version whole, never half of it.
        let whole = kind.keepWhole(delta, after: theirs)
        return TakeTheirs(baseline: baseline) { document in
            let name = kind.nameOf(document)
            let shape = rebase(kind.docOf(document, carryFrom: base.carryFrom), whole, kind: kind.kind) ?? theirs
            return kind.withShared(document, shape, name: Js.same(Js.trim(name), base.name) ? item.name : name)
        }
    }

    /// How an editor puts the pack's version of `item` back over a change the pack will not take: every version of the document takes the
    /// pack's whole shape and name, keeping its own fields. Not `takeTheirs`, which would keep the change that can never be sent.
    public static func putBack<K: PackKind>(_ kind: K, _ localId: String, _ item: PackItemView) -> TakeTheirs<K.Document> {
        let theirs = kind.currentShape(localId, item)
        return TakeTheirs(baseline: settled(item, shape: theirs)) { kind.withShared($0, theirs, name: item.name) }
    }
}
