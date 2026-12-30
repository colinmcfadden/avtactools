import CoreJS
import CoreMissionPacks
import CoreModel
import Foundation

/// Keeps the open mission pack's sets of threats on the map and in step with the pack: the web's `usePackThreats` over the same decisions
/// as an editor's (Android's `PackThreatSync`). `PackEditorSync` does this for the one document an editor has open; every set of a pack
/// is on the map at once, so this looks at each, and `ThreatStore` holds them in place of the person's own.
///
/// - Every `threatset` item of the pack goes on the map unless it was taken off here, which lasts while the pack is open.
/// - A change goes after the store's pause; someone else's is laid over what is here, keeping what is each person's own.
/// - An item removed, or a pack that is gone or no longer open, takes its sets off the map, and a change here the pack had not taken is
///   kept in the Library as "NAME (my edits)".
/// - An account without Threats neither opens nor is shown a pack's sets of them.
@MainActor
final class PackThreatSync: PackThreatLink {
    private let store: ThreatStore
    private let items: PackItemStore<ThreatPackKind>
    private let engine: PackEngine
    private let keeper: any PackKeeper
    private let threatsOn: () -> Bool
    private let tell: (PackNotice) -> Void

    private lazy var looks = OneAtATime { [weak self] in await self?.pass() }
    private var putBacks: [PutBack] = []
    /// The pack whose sets the store holds.
    private var entered: String?
    /// What each set was last looked at with: a look at a pack where one item changed does not work out every other set's shape again.
    private var seen: [String: (item: PackItemView?, set: PackThreatSet, readOnly: Bool)] = [:]

    init(
        store: ThreatStore, items: PackItemStore<ThreatPackKind>, engine: PackEngine, keeper: any PackKeeper,
        threatsOn: @escaping () -> Bool, tell: @escaping (PackNotice) -> Void
    ) {
        self.store = store
        self.items = items
        self.engine = engine
        self.keeper = keeper
        self.threatsOn = threatsOn
        self.tell = tell
        items.saved = { [weak self] in self?.look() }
        items.refusedChange = { [weak self] in
            self?.putBacks.append($0)
            self?.look()
        }
    }

    func look() { looks.ask() }

    // MARK: What the store asks

    func newSet(_ name: String?) -> PackThreatSet? {
        guard let state = engine.open.value else { return nil }
        let count = state.items.count { $0.kind == items.kind.kind }
        let item = PackSentences.packItemId(.threatset, UUID().uuidString.lowercased())
        return PackThreatSet(
            id: PackRef.localId(state.uuid, item), name: PackSentences.newItemName(.threatset, name: name, count: count),
            document: ThreatSetDocument())
    }

    func create(_ set: PackThreatSet) async throws -> String? {
        guard let ref = PackRef.parse(set.id) else { return "missing" }
        let threats = ThreatSets.write(set.document, maskBudget: 0)["threats"]?.arrayValue ?? JSONArray()
        let id = String(ref.item.dropFirst("ts-".count))
        let op = PackThreats.newThreatSetOp(name: set.name, threats: Array(threats), actor: engine.me.value?.name, count: 0) { id }
        let refused = try await engine.edit(ref.pack, [op])
        if refused == nil {
            _ = try await items.open(set.id)  // whose it is, and that this is what it was made from
            look()
        }
        return refused
    }

    func save(_ set: PackThreatSet) async throws { _ = try await items.save(set) }
    func closed(_: String) { look() }
    func refused(_ set: PackThreatSet, _ reason: String) {
        if let ref = PackRef.parse(set.id) { tell(.refused(pack: ref.pack, localId: nil, reason: reason)) }
    }

    // MARK: Looking

    private func pass() async {
        while !putBacks.isEmpty { putBack(putBacks.removeFirst()) }
        let state = engine.open.value.flatMap { threatsOn() && !$0.isGone ? $0 : nil }
        if state?.uuid != entered {
            await leaveEntered()
            if let state {
                await store.enterPack(self)
                entered = state.uuid
            }
        }
        let onMap = Set(store.packSets.map(\.id))
        seen = seen.filter { onMap.contains($0.key) }
        items.forgetAllBut(onMap)
        await keepLeftBehind(onMap)
        guard let state, state.session != nil, state.status != .paused else { return }
        for item in state.items where item.kind == items.kind.kind {
            let id = PackRef.localId(state.uuid, item.uuid)
            if !onMap.contains(id), !store.isClosedHere(id), let set = try? await items.open(id), entered == state.uuid {
                store.takePackSet(set)
            }
        }
        for set in store.packSets { await look(at: set, state) }
    }

    private func look(at set: PackThreatSet, _ state: PackState) async {
        let id = set.id
        guard let ref = PackRef.parse(id), !items.isSaving(id) else { return }
        if store.isUnmade(id) {
            store.owePackSet(id, now: false)  // it waited for the pack to take it: not for a change
            return
        }
        let item = state.item(ref.item).flatMap { $0.kind == items.kind.kind ? $0 : nil }
        if let before = seen[id], items.baseline(id)?.justSent == false, before.readOnly == state.readOnly, before.set == set,
            before.item == nil && item == nil || before.item.flatMap({ b in item.map { b.isIdentical(to: $0) } }) == true
        {
            return
        }
        let firstLook = items.baseline(id) == nil
        if firstLook {
            guard let from = items.takeMadeFrom(id) ?? item else { return }
            items.setBaseline(id, PackItemSync.settled(items.kind, id, from))
        }
        guard let base = items.baseline(id) else { return }
        switch PackItemSync.reconcile(items.kind, id, base, item, set, readOnly: state.readOnly) {
        case .nothing: break
        case .settle: if let item { items.setBaseline(id, PackItemSync.settled(items.kind, id, item)) }
        case .sendLater:
            store.owePackSet(id, now: false)
            return
        case .flushFirst:
            store.owePackSet(id, now: true)
            return
        case .takeTheirs: if let item { take(id, PackItemSync.takeTheirs(items.kind, id, base, item)) }
        case .putBack:
            if let item { take(id, PackItemSync.putBack(items.kind, id, item)) }
            if !firstLook { tell(.refused(pack: ref.pack, localId: id, reason: PackHeld.readOnly)) }
        case .removed:
            await leaveSet(id, ref, base.name)
            return
        }
        seen[id] = (item, store.packSet(id) ?? set, state.readOnly)
    }

    private func take(_ id: String, _ taken: TakeTheirs<PackThreatSet>) {
        items.setBaseline(id, taken.baseline)
        store.layOverPackSet(id, taken.apply)
    }

    private func putBack(_ request: PutBack) {
        guard let ref = PackRef.parse(request.localId) else { return }
        if let state = engine.open.value, state.uuid == ref.pack, let item = state.item(ref.item), item.kind == items.kind.kind {
            take(request.localId, PackItemSync.putBack(items.kind, request.localId, item))
        }
        tell(.refused(pack: ref.pack, localId: request.localId, reason: request.reason))
    }

    /// An item removed: off the map, and a change here the pack had not taken kept as the person's own.
    private func leaveSet(_ id: String, _ ref: PackItemRef, _ name: String) async {
        let last = store.forgetPackSet(id)
        seen[id] = nil
        var kept: KeptOutcome.Saved?
        if let last {
            // Its last version offered to the pack, which holds back whatever it cannot take: what it held back, to keep.
            _ = try? await items.save(last)
            if let held = items.takeUndelivered(id) { kept = await keepUndelivered(items, keeper, id, ref, held) }
        }
        items.release(id)
        tell(.itemRemoved(pack: ref.pack, localId: id, name: name, kept: kept))
    }

    private func keepLeftBehind(_ onMap: Set<String>) async {
        for (id, held) in items.takeUndelivered(except: onMap) {
            guard let ref = PackRef.parse(id), let saved = await keepUndelivered(items, keeper, id, ref, held) else { continue }
            tell(.kept(pack: ref.pack, packName: engine.packName(ref.pack), saved: [saved], reasons: [held.reason]))
        }
    }

    /// The sets of the pack being left, sent what waits and off the map, the person's own back in their place; a pack other than
    /// `staying` only. Before the engine lets the pack go, while it still takes them.
    func leaving(staying: String?) async {
        if entered == nil || entered == staying { return }
        await leaveEntered()
    }

    private func leaveEntered() async {
        guard let pack = entered else { return }
        entered = nil
        let left = await store.leavePack()
        seen = [:]
        for gone in left {
            let set = gone.set
            guard let ref = PackRef.parse(set.id) else { continue }
            if gone.unmade {
                await keepMade(pack, ref, set)
            } else if let held = items.takeUndelivered(set.id), let saved = await keepUndelivered(items, keeper, set.id, ref, held) {
                tell(.kept(pack: pack, packName: engine.packName(pack), saved: [saved], reasons: [held.reason]))
            }
            items.release(set.id)
        }
    }

    /// A set made here that never reached its pack: it has no baseline to measure from, so all of it is what was changed.
    private func keepMade(_ pack: String, _ ref: PackItemRef, _ set: PackThreatSet) async {
        if engine.me.value == nil || set.document.threats.isEmpty { return }
        let version = KeptVersion(
            key: "\(ref.pack):\(ref.item):unsent:\(UUID().uuidString.lowercased())", kind: items.kind.kind,
            name: PackSentences.myEditsName(set.name), data: items.kind.docOf(set, carryFrom: nil))
        guard let saved = (try? await keeper.keep(ref.pack, [version]))?.savedFirst else { return }
        tell(.kept(pack: pack, packName: engine.packName(pack), saved: [saved], reasons: [PackHeld.closed]))
    }

    // MARK: What the workspace asks

    var onMap: Set<String> { Set(store.packSets.map(\.id)) }

    /// Puts set `id` of the open pack on the map again. False when the open pack has no such set.
    func show(_ id: String) async -> Bool {
        guard let set = try? await items.open(id) else { return false }
        store.reopenPackSet(id)
        store.takePackSet(set)
        look()
        return true
    }

    /// Takes set `id` off the map here; it stays in the pack.
    func hide(_ id: String) async { if store.packSet(id) != nil { _ = await store.close(id) } }

    /// Whatever waits in the pack's sets goes to it now.
    func flush() async { await store.flush() }

    /// Set `id` as this person sees it, as the pack's data; nil when it is not on the map.
    func shown(_ id: String, _ item: PackItemView) -> JSONTree? {
        store.packSet(id).map { items.kind.docOf($0, carryFrom: items.baseline(id)?.carryFrom ?? item.data) }
    }
}
