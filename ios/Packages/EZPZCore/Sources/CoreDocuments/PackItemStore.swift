import CoreJS
import CoreMissionPacks
import CoreNetwork
import Foundation

/// A change to pack item `localId` the pack will never take (`reason`), to be put back in the editor (`PackEditorSync`).
struct PutBack: Sendable {
    var localId: String
    var reason: String
}

/// A change to a pack item the pack could not take when it was saved: the document then, what it is measured from, whose it is, and why.
struct Undelivered<D: Sendable>: Sendable {
    var document: D
    var base: PackBaseline
    var owner: Int?
    var reason: String
}

/// Why a change to a pack's item was put back or held back.
public enum PackHeld {
    /// Put back: the pack takes nothing from this person (finished, or they may only view it).
    static let readOnly = "read_only"
    /// Put back: the item's data is not something an operation can change.
    static let replacedWhole = "replaced_whole"
    /// Held back: the pack is paused for the account's sake (owner decision 4: nothing is dropped).
    public static let paused = "paused"
    /// Held back: its pack is not the open one any more.
    static let closed = "closed"
    static let gone = "gone"
    /// Held back: the pack's client is still reading the device's copy.
    public static let loading = "loading"
    /// Held back: the item is not in the pack any more.
    static let removed = "removed"
    /// The engine's refusals that say the change cannot go now, not that it never can.
    static let notNow: Set<String> = [paused, closed, gone, loading]
}

/// Where an editor's documents of one kind are read and written when they are a mission pack's items (Android's `PackItemStore`): an
/// LZ/PZ in the diagram session, a route set in the route session, open under an id naming the pack and the item (`PackRef`). Opening one
/// gives the open pack's item as `kind` makes it a document, with this person's own fields from the device. Saving one sends the pack the
/// change since the version the editor was last in step with (`PackItemSync.flushPlan`), every operation with one sentence for the
/// history. `PackEditorSync` keeps the open document in step the other way, through the same baselines.
///
/// The session's own pause before a save stands for the web's 400 ms, so a drag is one change. Nothing of the Library's is ever done for a
/// pack's item: a save gives back the same document, so the session never takes a new identity for it.
///
/// A change is measured from nothing newer than its document: each remembers the version of the item it was made from, so its first look,
/// or a save made before that, never undoes someone else's change that arrived meanwhile. A change the pack cannot take now is held back,
/// never put back: it stays in the document, goes when it can, and is kept in the Library if the document leaves the editor first.
@MainActor
public final class PackItemStore<K: PackKind> {
    public typealias D = K.Document
    let engine: PackEngine
    let kind: K
    let store: any PackStore
    let idOf: (D) -> String

    // What each document open in an editor was last in step with, by its local id.
    private var baselines: [String: PackBaseline] = [:]
    // The version of the item each document was made from, until its first look or a save measures from it.
    private var madeFrom: [String: PackItemView] = [:]
    // Whose each document is: the account the packs were for when it was opened.
    private var owners: [String: Int] = [:]
    // The documents being saved now, counted: the editor's sync leaves one alone until its save is over.
    private var saving: [String: Int] = [:]
    // Each document's own fields as last written to the device.
    private var owns: [String: String] = [:]
    // Changes the pack could not take when they were saved, the latest of each document.
    private var held: [String: Undelivered<D>] = [:]

    /// Told each time a save is over (sent, nothing to send, held back or put back): the editor's sync looks again then.
    var saved: () -> Void = {}
    /// Told of a change the pack will never take.
    var refusedChange: (PutBack) -> Void = { _ in }

    public init(engine: PackEngine, kind: K, store: any PackStore, idOf: @escaping (D) -> String) {
        self.engine = engine
        self.kind = kind
        self.store = store
        self.idOf = idOf
    }

    func baseline(_ id: String) -> PackBaseline? { baselines[id] }
    func setBaseline(_ id: String, _ baseline: PackBaseline?) { baselines[id] = baseline }
    /// Forgets every baseline but those of `open`: a document no longer open starts again from the pack's version.
    func forgetAllBut(_ open: Set<String>) { baselines = baselines.filter { open.contains($0.key) } }
    func isSaving(_ id: String) -> Bool { saving[id] != nil }
    /// The version of the item `id` was made from, let go of: its first look measures from it.
    func takeMadeFrom(_ id: String) -> PackItemView? { madeFrom.removeValue(forKey: id) }
    func takeUndelivered(_ id: String) -> Undelivered<D>? { held.removeValue(forKey: id) }
    /// The changes held back for every document but those of `open`, let go of: documents that left the editor with them.
    func takeUndelivered(except open: Set<String>) -> [(String, Undelivered<D>)] {
        let left = held.filter { !open.contains($0.key) }
        for id in left.keys { held[id] = nil }
        return left.map { ($0.key, $0.value) }
    }
    /// Holds back again a change that could not be kept yet (nobody the packs are for).
    func holdAgain(_ id: String, _ undelivered: Undelivered<D>) { if held[id] == nil { held[id] = undelivered } }

    /// The document for pack item `id` (a local id): only while its pack is the open one, holds the item as this kind, and is neither
    /// loading nor gone. It settles no baseline: it remembers the version it was made from, which the editor's sync settles on when it
    /// first sees the document.
    func open(_ id: String) async throws -> D? {
        guard let ref = PackRef.parse(id), item(ref, engine.open.value) != nil else { return nil }
        let own = try await store.own(ref.pack, item: ref.item)
        // Read again: the pack may have changed while the device was read.
        guard let item = item(ref, engine.open.value) else { return nil }
        let document = kind.fromItem(id, item, own: own)
        // A document made anew starts again: nothing it was in step with before applies to it.
        baselines[id] = nil
        madeFrom[id] = item
        owners[id] = engine.me.value?.id
        owns[id] = JSONTree.object(kind.ownOf(document)).serialized
        return document
    }

    /// Sends the change `document` makes to its item, and gives back the same document. In a task of its own, so nothing that cancels
    /// the caller cuts it off between the pack taking its operations and its baseline moving on, which would send the change again.
    func save(_ document: D) async throws -> D {
        let id = idOf(document)
        guard let ref = PackRef.parse(id) else { throw NotAPacks(id: id) }
        saving[id, default: 0] += 1
        defer {
            saving[id] = saving[id].flatMap { $0 > 1 ? $0 - 1 : nil }
            saved()
        }
        try await Task { try await self.send(document, id, ref) }.value
        return document
    }

    struct NotAPacks: Error { var id: String }

    /// The document is closed: it starts again from the pack's version when opened. A change held back stays.
    func release(_ id: String) {
        baselines[id] = nil
        madeFrom[id] = nil
        owners[id] = nil
        owns[id] = nil
    }

    /// This store as a session reads it.
    var documents: DocumentStore<D> {
        DocumentStore(open: { try await self.open($0) }, save: { try await self.save($0) }, release: { self.release($0) })
    }

    private func send(_ document: D, _ id: String, _ ref: PackItemRef) async throws {
        let state = engine.open.value
        let item = item(ref, state)
        let owner = owners[id] ?? engine.me.value?.id
        // With no baseline (a document saved before the editor first looked at it, or one not open at all, as an analysis that came back),
        // the version it was made from: the change is then exactly the one made to it, whatever arrived since.
        if baselines[id] == nil, let from = madeFrom.removeValue(forKey: id) ?? item {
            baselines[id] = PackItemSync.settled(kind, id, from)
        }
        guard let base = baselines[id] else { return }  // nothing to measure a change from: this document was never opened here
        func hold(_ reason: String) { held[id] = Undelivered(document: document, base: base, owner: owner, reason: reason) }
        guard let state, let item else {
            hold(away(state, ref))
            return
        }
        await keepOwn(document, id, ref)
        if state.status == .paused {
            hold(PackHeld.paused)
            return
        }
        let plan: FlushPlan?
        do { plan = try PackItemSync.flushPlan(kind, id, base, item, document, actor: engine.me.value?.name) } catch {
            // Only an item whose data is not an object can need replacing whole, which no operation does.
            refuse(id, PackHeld.replacedWhole)
            return
        }
        guard let plan else {
            held[id] = nil  // in step: nothing is owed
            return
        }
        if state.readOnly {
            refuse(id, PackHeld.readOnly)
            return
        }
        let refused = try await engine.edit(ref.pack, plan.ops)
        if let refused {
            if PackHeld.notNow.contains(refused) { hold(refused) } else { refuse(id, refused) }
        } else {
            held[id] = nil
            // The next change is measured from what was just sent.
            if baselines[id] != nil { baselines[id] = PackItemSync.sent(base, plan) }
        }
    }

    private func refuse(_ id: String, _ reason: String) {
        held[id] = nil
        refusedChange(PutBack(localId: id, reason: reason))
    }

    private func away(_ state: PackState?, _ ref: PackItemRef) -> String {
        guard let state, state.uuid == ref.pack else { return PackHeld.closed }
        if state.isGone { return PackHeld.gone }
        return state.session == nil ? PackHeld.loading : PackHeld.removed
    }

    /// This person's own fields (an LZ/PZ's view, the routes they hid), kept on the device and never sent, while the pack is open and has
    /// the item: a base map changed in a finished pack is kept too. One that cannot be written costs only the next opening its view.
    private func keepOwn(_ document: D, _ id: String, _ ref: PackItemRef) async {
        let own = kind.ownOf(document)
        let text = JSONTree.object(own).serialized
        if owns[id] == text { return }
        if (try? await store.putOwn(ref.pack, item: ref.item, own)) != nil { owns[id] = text }
    }

    private func item(_ ref: PackItemRef, _ state: PackState?) -> PackItemView? {
        guard let state, state.uuid == ref.pack, !state.isGone, let item = state.item(ref.item), item.kind == kind.kind else { return nil }
        return item
    }
}

extension PackState {
    var isGone: Bool { status == .gone || session?.gone != nil }

    /// Whether a look at the editors would find nothing new in `other`: the same pack, standing the same way, with the same items and
    /// edits. A presence frame changes only the people, and comes many times a second.
    func sameForALook(_ other: PackState) -> Bool {
        uuid == other.uuid && status == other.status && readOnly == other.readOnly && error == other.error
            && (session == nil) == (other.session == nil) && session?.seq == other.session?.seq && session?.gone == other.session?.gone
            && session?.pack === other.session?.pack && session?.members === other.session?.members
            && session?.dropped.count == other.session?.dropped.count && session?.pending.count == other.session?.pending.count
            && zip(session?.pending ?? [], other.session?.pending ?? []).allSatisfy { $0.op === $1.op && $0.state == $1.state }
            && items.count == other.items.count && zip(items, other.items).allSatisfy { $0.isIdentical(to: $1) }
    }
}

extension DocumentStore {
    /// A session's store with mission packs: an id naming a pack item goes to `packs`, every other to this one, the Library's. A pack's
    /// item never reaches the Library, whose save of an id it does not hold would keep the pack's work as a new record of this person's.
    @MainActor
    public func routed<K: PackKind>(packs: PackItemStore<K>) -> DocumentStore<D> where K.Document == D {
        let library = self
        let theirs = packs.documents
        func isPack(_ id: String) -> Bool { PackRef.parse(id) != nil }
        return DocumentStore(
            open: { isPack($0) ? try await theirs.open($0) : try await library.open($0) },
            save: { isPack(packs.idOf($0)) ? try await theirs.save($0) : try await library.save($0) },
            release: { isPack($0) ? theirs.release($0) : library.release($0) })
    }
}
