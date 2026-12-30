import CoreJS
import CoreMissionPacks
import Foundation

/// Runs one job at a time, however often it is asked for meanwhile: any number of asks while it runs are one more run.
@MainActor
final class OneAtATime {
    private var running = false
    private var again = false
    private let job: @MainActor () async -> Void

    init(_ job: @escaping @MainActor () async -> Void) { self.job = job }

    func ask() {
        again = true
        if running { return }
        running = true
        Task {
            while again {
                again = false
                await job()
            }
            running = false
        }
    }
}

/// Keeps the document open in one editor (`session`) in step with the open mission pack when it is one of the pack's items (Android's
/// `PackEditorSync`, the web's `usePackItemSync` effect), by `PackItemSync.reconcile`'s decisions. Sending is `PackItemStore.save`'s; this
/// is the other way, and the moments around a send:
///
/// - The first look at a document settles on the version of the item it was made from, then compares: someone else's change that arrived
///   since is taken, and a change made as it was opened (the headings an LZ/PZ's doghouses give) is owed to the pack.
/// - A change made here waits for the session's own pause; when someone else's arrives meanwhile, this one goes first, and the look after
///   it is sent takes theirs.
/// - Someone else's change is put into every version the session holds, the one showing and each undo step, with the baseline moved on
///   first: undo then takes back only this person's own steps, and the save the quiet change brings finds nothing to send back.
/// - A change the pack will never take is put back to the pack's version and the person told. One it cannot take now stays in the document.
/// - An item someone removed, or a pack gone or no longer open, closes the document, and a change here that had not gone is kept in the
///   Library as "NAME (my edits)".
@MainActor
final class PackEditorSync<K: PackKind> where K.Document: Equatable {
    private let session: DocumentSession<K.Document>
    private let items: PackItemStore<K>
    private let engine: PackEngine
    private let keeper: any PackKeeper
    /// Whether this editor tells everyone else which item this person has open (an LZ/PZ's does).
    private let presence: Bool
    private let tell: (PackNotice) -> Void

    private lazy var looks = OneAtATime { [weak self] in await self?.pass() }
    private var putBacks: [PutBack] = []
    private var flushing: Task<Void, Never>?
    private var flushFailed = false
    // The pack's shape last worked out and the data it is of: a look after a change here does not work it out again.
    private var theirs: (id: String, data: JSONTree, shape: JSONTree)?
    // The open item last told to the pack for presence, and the pack's status then.
    private var focused: String?
    private var focusedOn: PackStatus?

    init(
        session: DocumentSession<K.Document>, items: PackItemStore<K>, engine: PackEngine, keeper: any PackKeeper, presence: Bool,
        tell: @escaping (PackNotice) -> Void
    ) {
        self.session = session
        self.items = items
        self.engine = engine
        self.keeper = keeper
        self.presence = presence
        self.tell = tell
        session.activeIdChanged.append { [weak self] in self?.look() }
        items.saved = { [weak self] in self?.look() }
        items.refusedChange = { [weak self] in
            self?.putBacks.append($0)
            self?.look()
        }
    }

    /// Something a look reads has changed.
    func look() { looks.ask() }

    private func pass() async {
        while !putBacks.isEmpty { putBack(putBacks.removeFirst()) }
        let document = session.active
        let id = session.activeId
        let ref = id.flatMap(PackRef.parse)
        let kept = Set([id].compactMap { $0 })
        items.forgetAllBut(kept)
        await keepLeftBehind(kept)
        let open = engine.open.value
        let state = open.flatMap { ref != nil && $0.uuid == ref?.pack ? $0 : nil }
        if presence { focus(state?.session != nil && state?.isGone == false ? id : nil, open?.status) }
        guard let document, let id, let ref else { return }
        // Another document was opened while a change left behind was kept: its own look is asked for already.
        guard session.activeId == id else { return look() }
        // The look after its save sees the pack as the save left it: a change on its way is never kept as well as sent.
        if items.isSaving(id) { return }
        guard let state, !state.isGone else {
            await leave(id, ref, items.baseline(id)?.name ?? items.kind.nameOf(document))
            return
        }
        // Nothing can be compared while the pack's client reads the device's copy, nor sent while it is paused.
        if state.session == nil || state.status == .paused { return }
        let item = state.item(ref.item).flatMap { $0.kind == items.kind.kind ? $0 : nil }
        let firstLook = items.baseline(id) == nil
        if firstLook {
            // Settled on the version it was made from: someone else's change that arrived since is theirs to take, never one to undo.
            guard let from = items.takeMadeFrom(id) ?? item else { return }
            items.setBaseline(id, PackItemSync.settled(from, shape: theirShape(id, from)))
        }
        guard let base = items.baseline(id) else { return }
        let mine = PackItemSync.mine(items.kind, base, item, document)
        switch PackItemSync.reconcile(base, item, mine, readOnly: state.readOnly, theirShape: { item.map { theirShape(id, $0) } }) {
        case .nothing: break
        case .settle: if let item { items.setBaseline(id, PackItemSync.settled(item, shape: theirShape(id, item))) }
        case .sendLater: session.owe()
        case .flushFirst: flushFirst()
        case .takeTheirs: if let item { take(id, PackItemSync.takeTheirs(items.kind, id, base, item)) }
        case .putBack:
            if let item { take(id, PackItemSync.putBack(items.kind, id, item)) }
            // What came with opening it in a pack that takes nothing was not the person's to be told of.
            if !firstLook { tell(.refused(pack: ref.pack, localId: id, reason: PackHeld.readOnly)) }
        case .removed: await leave(id, ref, base.name)
        }
    }

    private func theirShape(_ id: String, _ item: PackItemView) -> JSONTree {
        if let theirs, theirs.id == id, theirs.data.isIdentical(to: item.data) { return theirs.shape }
        let shape = items.kind.currentShape(id, item)
        theirs = (id, item.data, shape)
        return shape
    }

    /// Someone else's change arrived while one made here waits: this one goes now, and the look after its save takes theirs. After a flush
    /// that failed, the session's own pause paces the next try rather than every look.
    private func flushFirst() {
        session.owe()
        if flushing != nil { return }
        if flushFailed {
            flushFailed = false
            return
        }
        flushing = Task {
            do {
                try await session.flush()
                flushFailed = false
            } catch { flushFailed = true }
            flushing = nil
        }
    }

    /// The pack's version into the editor: the baseline first, then every version the session holds.
    private func take(_ id: String, _ taken: TakeTheirs<K.Document>) {
        items.setBaseline(id, taken.baseline)
        session.setQuietly(taken.apply)
    }

    private func putBack(_ request: PutBack) {
        guard let ref = PackRef.parse(request.localId) else { return }
        if session.activeId == request.localId, let state = engine.open.value, state.uuid == ref.pack, let item = state.item(ref.item),
            item.kind == items.kind.kind
        {
            take(request.localId, PackItemSync.putBack(items.kind, request.localId, item))
        }
        tell(.refused(pack: ref.pack, localId: request.localId, reason: request.reason))
    }

    /// The item is not in the pack any more, the pack is gone, or it is not the open one: the document is closed (unless another was
    /// opened meanwhile), and its last change, which its save on closing could not deliver, is kept in the Library.
    private func leave(_ id: String, _ ref: PackItemRef, _ name: String) async {
        _ = try? await session.closeIfOpen(id)  // closed all the same; a save that failed had nowhere to go
        var kept: KeptOutcome.Saved?
        if let held = items.takeUndelivered(id) { kept = await keepUndelivered(items, keeper, id, ref, held) }
        tell(.itemRemoved(pack: ref.pack, localId: id, name: name, kept: kept))
    }

    /// Changes held back in documents that have left the editor (closed or replaced while their pack could not take them).
    private func keepLeftBehind(_ open: Set<String>) async {
        for (id, held) in items.takeUndelivered(except: open) {
            guard let ref = PackRef.parse(id), let saved = await keepUndelivered(items, keeper, id, ref, held) else { continue }
            tell(.kept(pack: ref.pack, packName: engine.packName(ref.pack), saved: [saved], reasons: [held.reason]))
        }
    }

    /// What this person has open, for everyone else's presence. Said again when the pack's status changes, so a client that replaced the
    /// one told (after a pause) hears it too.
    private func focus(_ id: String?, _ status: PackStatus?) {
        if id == focused && (id == nil || status == focusedOn) { return }
        focused = id
        focusedOn = status
        engine.setFocusItem(id.flatMap(PackRef.parse))
    }
}

extension PackEngine {
    func packName(_ pack: String) -> String? { open.value.flatMap { $0.uuid == pack ? $0.session?.name : nil } }
}

/// `held`'s change, saved to the Library as this person's own version, "NAME (my edits)", named as they had it. Only into its owner's
/// Library: while nobody's packs are on it waits, and once another account's are it is dropped. Nil when it was not kept (nothing was
/// changed, or it waits, or the Library could not be written, in which case it waits too).
@MainActor
func keepUndelivered<K: PackKind>(
    _ items: PackItemStore<K>, _ keeper: any PackKeeper, _ id: String, _ ref: PackItemRef, _ held: Undelivered<K.Document>
) async -> KeptOutcome.Saved? {
    guard let me = items.engine.me.value?.id else {
        items.holdAgain(id, held)
        return nil
    }
    if me != held.owner { return nil }
    let mine = PackItemSync.mine(items.kind, held.base, nil, held.document)
    guard PackItemSync.changedHere(held.base, mine), let data = mine.doc else { return nil }
    let named = Js.trim(items.kind.nameOf(held.document))
    // Its own record each time: an item can leave the editor with a change more than once.
    let version = KeptVersion(
        key: "\(ref.pack):\(ref.item):unsent:\(UUID().uuidString.lowercased())", kind: items.kind.kind,
        name: PackSentences.myEditsName(named.isEmpty ? held.base.name : named), data: data)
    do { return try await keeper.keep(ref.pack, [version]).savedFirst } catch {
        items.holdAgain(id, held)
        return nil
    }
}

extension [KeptOutcome] {
    var savedFirst: KeptOutcome.Saved? {
        for case .saved(let saved) in self { return saved }
        return nil
    }
}
