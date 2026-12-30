import CoreJS
import CoreMissionPacks
import CoreModel
import CoreNetwork
import Foundation
import Observation

/// The open mission pack in the editors (docs/MISSION_PACKS.md §5a; Android's `PackWorkspace`, `OpenPack` and `SessionParking`): its LZ/PZs
/// open in the one diagram session and its route sets in the one route session every editor already uses, under ids naming the pack and
/// the item (`PackRef`), its control measures and threats in place of the person's own, all kept in step with the pack both ways. Opening
/// and closing a pack goes through here: the person's own documents are written and set aside, and come back as it is left; the documents
/// of the pack being left are written into it while it still takes them.
///
/// What the panels draw is `glance`, which changes only when something they show does: a pack's state is published for every pointer that
/// moves, many times a second.
@MainActor
@Observable
public final class PackWorkspace {
    /// The open pack as the panels draw it; nil in the Library.
    public private(set) var glance: PackGlance?
    /// Who has the open pack open, as the live stream says: changes many times a second, so only what draws pointers and faces reads it.
    public private(set) var people: [JSONObject] = []
    /// The items of the open pack open here now, by uuid: an LZ/PZ and a route set in their editors, the control measures, the threats.
    public private(set) var openItems: Set<String> = []
    /// Whose packs these are; nil while packs do not run here (signed out, turned off, past no gate).
    public private(set) var user: PackUser?
    /// What happened to the packs, and to the items open in the editors, that the person should hear about.
    @ObservationIgnored public let notices = Announcer<PackNotice>()

    @ObservationIgnored public let engine: PackEngine
    @ObservationIgnored let lz: LzWorkspace
    @ObservationIgnored let routes: RouteWorkspace
    @ObservationIgnored let measures: MeasuresWorkspace
    @ObservationIgnored let threats: ThreatStore
    @ObservationIgnored private let env: DiagramNormalizer.Environment
    @ObservationIgnored let lzItems: PackItemStore<LzPackKind>
    @ObservationIgnored let routeItems: PackItemStore<RoutePackKind>
    @ObservationIgnored let measureItems: PackItemStore<RoutePackKind>
    @ObservationIgnored private let threatSync: PackThreatSync
    @ObservationIgnored private var editors: [() -> Void] = []
    @ObservationIgnored private var last: PackState?
    @ObservationIgnored private var following: Task<Void, Never>?
    /// The person's own LZ/PZ and route set, set aside while a pack is open.
    @ObservationIgnored private var parked: (lz: String?, routes: String?)?
    /// The pack's control measures were closed here: they do not open again by themselves while the pack is open.
    @ObservationIgnored private var measuresClosed = false
    @ObservationIgnored private lazy var measuresLook = OneAtATime { [weak self] in await self?.followMeasures() }

    /// The stores the editors' sessions read a pack's items through: made before the sessions, which are made with them (`routed`).
    public struct Stores {
        public let lz: PackItemStore<LzPackKind>
        public let routes: PackItemStore<RoutePackKind>
        public let measures: PackItemStore<RoutePackKind>
        public let threats: PackItemStore<ThreatPackKind>
        let env: DiagramNormalizer.Environment

        @MainActor
        public init(engine: PackEngine, store: any PackStore, env: DiagramNormalizer.Environment = .init()) {
            self.env = env
            lz = PackItemStore(engine: engine, kind: LzPackKind(env: env), store: store) { $0.id }
            routes = PackItemStore(engine: engine, kind: RoutePackKind(), store: store) { $0.id }
            measures = PackItemStore(engine: engine, kind: RoutePackKind(), store: store) { $0.id }
            threats = PackItemStore(engine: engine, kind: ThreatPackKind(), store: store) { $0.id }
        }
    }

    /// - Parameter threatsOn: whether the signed-in account has Threats.
    public init(
        engine: PackEngine, keeper: any PackKeeper, stores: Stores, lz: LzWorkspace, routes: RouteWorkspace, measures: MeasuresWorkspace,
        threats: ThreatStore, threatsOn: @escaping () -> Bool
    ) {
        self.engine = engine
        self.lz = lz
        self.routes = routes
        self.measures = measures
        self.threats = threats
        env = stores.env
        lzItems = stores.lz
        routeItems = stores.routes
        measureItems = stores.measures
        let tell: (PackNotice) -> Void = { [notices] in notices.say($0) }
        let diagrams = PackEditorSync(
            session: lz.session, items: stores.lz, engine: engine, keeper: keeper, presence: true, tell: tell)
        let sets = PackEditorSync(
            session: routes.session, items: stores.routes, engine: engine, keeper: keeper, presence: false, tell: tell)
        let lines = PackEditorSync(
            session: measures.packSession, items: stores.measures, engine: engine, keeper: keeper, presence: false, tell: tell)
        let sync = PackThreatSync(
            store: threats, items: stores.threats, engine: engine, keeper: keeper, threatsOn: threatsOn, tell: tell)
        threatSync = sync
        editors = [{ diagrams.look() }, { sets.look() }, { lines.look() }, { sync.look() }]
        lz.packs = self
        routes.packs = self
        measures.packs = self
        lz.session.activeIdChanged.append { [weak self] in self?.countOpen() }
        routes.session.activeIdChanged.append { [weak self] in self?.countOpen() }
        measures.packSession.activeIdChanged.append { [weak self] in self?.countOpen() }
        gate()
        engine.open.onChange { [weak self] in self?.changed($0) }
        engine.me.onChange { [weak self] in
            self?.user = $0
            self?.look()
        }
        following = Task { [weak self, notices] in
            for await notice in engine.notices.values() {
                guard self != nil else { return }
                notices.say(notice)
            }
        }
    }

    /// Nothing of a read-only pack is changed: every edit asks here first, and says why it was refused.
    private func gate() {
        lz.session.refusal = { [weak self] in self?.lockedReason($0) }
        lz.session.refused = { [weak lz] in lz?.error = $0 }
        routes.session.refusal = { [weak self] in self?.lockedReason($0) }
        routes.session.refused = { [weak routes] in routes?.error = $0 }
        lz.drawing.lock = { [weak self] kind in
            guard let self, let lock = self.lock else { return nil }
            switch kind {
            // Drawn on the open LZ/PZ, which may be nothing of the pack's.
            case .boundary, .placement, .backstop: return self.lz.session.lockedReason
            // These go into the pack whatever is open.
            case .route, .line: return lock.reason
            }
        }
        threats.lockedReason = { [weak self] in self?.lock?.reason }
    }

    // MARK: What the panels ask

    public var lock: PackLock? { glance?.lock }

    /// Why `documentId` cannot be changed: an item of the open pack, which is read-only. Nil otherwise.
    public func lockedReason(_ documentId: String?) -> String? { lock?.reason(for: documentId) }

    /// The engine's own state of the open pack, whole.
    public var state: PackState? { engine.open.value }

    private func changed(_ state: PackState?) {
        people = state?.people ?? []
        if let state, let last, last.sameForALook(state) {
            // Who has which item open is in the glance; where they point is not.
            show(state)
            return
        }
        last = state
        show(state)
        look()
    }

    private func show(_ state: PackState?) {
        let next = state.map { PackGlance.of($0) }
        if next == glance { return }
        let was = glance
        glance = next
        if next?.uuid != was?.uuid {
            measuresClosed = false
            if next != nil && !measures.inPack { measures.enterPack() }
            if next == nil { measures.leavePack() }
            countOpen()
        }
        if let lock = next?.lock, was?.uuid == next?.uuid, was?.lock == nil, was?.loaded == true { stopWork(lock) }
        measuresLook.ask()
    }

    private func look() { editors.forEach { $0() } }

    private func countOpen() {
        guard let pack = engine.open.value?.uuid else {
            if !openItems.isEmpty { openItems = [] }
            return
        }
        let ids = [lz.session.activeId, routes.session.activeId, measures.packSession.activeId].compactMap { $0 } + threatSync.onMap
        let now = Set(ids.compactMap(PackRef.parse).filter { $0.pack == pack }.map(\.item))
        if now != openItems { openItems = now }
    }

    /// The sets of threats on the map have changed (the app says so as the store does).
    public func threatsChanged() { countOpen() }

    /// The pack turned read-only: what was under way ends, nothing of it taken back or kept, and one line says what stopped.
    private func stopWork(_ lock: PackLock) {
        var stopped: [String] = []
        if lock.reason(for: lz.session.activeId) != nil {
            if lz.placement.placing != nil {
                lz.placement.end()
                stopped.append("placing")
            }
            if lz.boundary.draft != nil {
                lz.boundary.cancel()
                stopped.append("drawing the boundary")
            }
            if lz.backstop.draft != nil {
                lz.backstop.cancel()
                stopped.append("drawing the backstop")
            }
            if lz.dragging {
                lz.dragEnded()
                stopped.append("moving")
            }
        }
        if lock.reason(for: lz.analysis.status.runningId) != nil {
            lz.analysis.cancel()
            stopped.append("the analysis")
        }
        if routes.sketching.draft != nil {
            routes.sketching.cancel()
            stopped.append("drawing the route")
        }
        if routes.fetching != nil, lock.reason(for: routes.session.activeId) != nil {
            routes.stopFetching(why: lock.reason)
            stopped.append("the fetch")
        }
        if routes.dragging {
            routes.dragEnded()
            stopped.append("moving")
        }
        if measures.draft != nil {
            measures.cancel()
            stopped.append("drawing the line")
        }
        if let first = stopped.first { lz.notice = "\(lock.stopped): \(first) stopped." }
    }

    // MARK: Opening and closing a pack

    /// What an ask to switch came to.
    public enum Switched: Equatable, Sendable {
        case done
        /// The person's own LZ/PZ or routes could not be written, so nothing was switched.
        case ownNotSaved
        /// Switched, but the last change to an item of the pack being left could not be written.
        case lastChangeLost
    }

    /// Opens pack `uuid`. The person's own LZ/PZ and route set are written first and set aside; a write that fails keeps both open and
    /// the pack closed. What is open of another pack is written into it while it is still open.
    @discardableResult
    public func openPack(_ uuid: String) async -> Switched {
        if engine.open.value?.uuid == uuid { return .done }
        if engine.open.value == nil {
            do {
                // Both written before either is closed: closing closes whatever happens.
                try await lz.session.flush()
                try await routes.session.flush()
            } catch { return .ownNotSaved }
            parked = (await lz.setAside() ?? parked?.lz, await routes.setAside() ?? parked?.routes)
        }
        let kept = await leave(staying: uuid)
        await engine.openPack(uuid)
        if engine.open.value == nil {
            await unpark()
            return kept ? .done : .lastChangeLost
        }
        // Something of the person's own opened meanwhile (the launch's own restore): set aside too, never edited inside the pack.
        if let id = await lz.setAside() { parked?.lz = id }
        if let id = await routes.setAside() { parked?.routes = id }
        return kept ? .done : .lastChangeLost
    }

    /// Back to the Library: what is open of the pack is written into it, and the person's own come back.
    @discardableResult
    public func closePack() async -> Switched {
        let kept = await leave(staying: nil)
        await engine.closePack()
        await unpark()
        return kept ? .done : .lastChangeLost
    }

    /// Packs run for `user` from now on.
    public func enable(_ user: PackUser) async throws { try await engine.enable(user) }

    /// Packs stop for this account, whatever the reason: whatever of a pack is open is written into it and closed first, while the engine
    /// still takes it, so its last change waits in this account's queue on the device. Then the engine stops. `restoring`: the person's
    /// own come back (Mission Packs turned off); not at a sign-out, where they are not to be shown again.
    public func stop(restoring: Bool) async {
        await Task { @MainActor in
            _ = await leave(staying: nil)
            await engine.disable()
            if restoring { await unpark() } else { parked = nil }
        }.value
    }

    private func unpark() async {
        guard let own = parked else { return }
        parked = nil
        await lz.comeBack(own.lz)
        await routes.comeBack(own.routes)
    }

    /// Closes what is open in the editors of a pack other than `staying`: their last change goes to their pack first. Each is closed
    /// whatever became of the other's save. False when one could not be written.
    private func leave(staying: String?) async -> Bool {
        var kept = true
        func leaving(_ id: String?) -> String? { id.flatMap { id in PackRef.parse(id).flatMap { $0.pack != staying ? id : nil } } }
        if let id = leaving(lz.session.activeId) {
            lz.letGo()
            do { try await lz.session.closeIfOpen(id) } catch { kept = false }
        }
        if let id = leaving(routes.session.activeId) {
            routes.letGo()
            do { try await routes.session.closeIfOpen(id) } catch { kept = false }
        }
        if let id = leaving(measures.packSession.activeId) {
            do { try await measures.packSession.closeIfOpen(id) } catch { kept = false }
        }
        await threatSync.leaving(staying: staying)
        return kept
    }

    // MARK: The items

    /// The open pack's route sets as they are now, the one on the map as its editor has it: for what asks for every route in the session.
    func routeSets() -> [RouteSet] {
        guard let state = engine.open.value else { return [] }
        return state.items.filter { $0.kind == "route" && !PackRoutes.isMeasures($0) }.map { item in
            let id = PackRef.localId(state.uuid, item.uuid)
            if let active = routes.session.active, active.id == id { return active }
            return routeItems.kind.fromItem(id, item, own: nil)
        }
    }

    /// Opens item `item` of the open pack in its editor. False when the open pack has no such item, or it is a point set (listed in the
    /// pack, edited by nobody, as on the web).
    @discardableResult
    public func openItem(_ item: String) async -> Bool {
        guard let state = engine.open.value, let found = state.item(item) else { return false }
        let id = PackRef.localId(state.uuid, item)
        switch found.kind {
        case "lz": return await lz.openPacks(id)
        case "route":
            if PackRoutes.isMeasures(found) {
                measuresClosed = false
                return await openInMeasures(id)
            }
            return await routes.openPacks(id)
        case "threatset": return await threatSync.show(id)
        default: return false
        }
    }

    private func openInMeasures(_ id: String) async -> Bool {
        if measures.packSession.activeId == id { return true }
        return (try? await measures.packSession.open(id)) ?? false
    }

    /// The pack's control measures are on the map as soon as there are any, as every set of its threats is: a FLOT someone else drew is
    /// there to be seen. Closed here, they stay closed while the pack is open.
    private func followMeasures() async {
        guard let state = engine.open.value, state.session != nil, !measuresClosed, measures.packSession.active == nil,
            let item = state.items.first(where: PackRoutes.isMeasures)
        else { return }
        _ = await openInMeasures(PackRef.localId(state.uuid, item.uuid))
    }

    private var actor: String? { engine.me.value?.name }
    private func newItem(_ kind: PackSentences.Kind) -> String { PackSentences.packItemId(kind, UUID().uuidString.lowercased()) }

    /// A new LZ/PZ at `target` in the open pack, opened. Its local id, or nil when it was not made (the person is told why).
    public func createLz(_ target: DiagramTarget, name: String? = nil) async -> String? {
        guard let state = engine.open.value else { return nil }
        let item = newItem(.lz)
        let id = PackRef.localId(state.uuid, item)
        guard
            let diagram = DiagramNormalizer.fromTarget(
                .object(DiagramJson.encode(target)), mgrs: target.mgrs, id: id, name: name ?? "", env: env)
        else { return nil }
        let count = state.items.count { $0.kind == "lz" }
        let op = PackSentences.newItemOp(
            .lz, item: item, name: name, count: count, data: lzItems.kind.docOf(diagram, carryFrom: nil), actor: actor)
        guard await made(state.uuid, op) else { return nil }
        return await lz.openPacks(id) ? id : nil
    }

    private static let emptySet = JSONTree.object(JSONObject([("version", .number(1)), ("routes", .array(JSONArray()))]))

    /// A new route set in the open pack, of `routes`, left closed. Its local id, or nil when it was not made (the person is told why).
    public func makeRouteSet(_ name: String?, routes made: [SketchRoute] = []) async -> String? {
        guard let state = engine.open.value else { return nil }
        let item = newItem(.route)
        let count = state.items.count { $0.kind == "route" }
        let op = PackSentences.newItemOp(
            .route, item: item, name: name, count: count,
            data: made.isEmpty ? Self.emptySet : routeItems.kind.docOf(RouteSet(id: "", name: "", routes: made), carryFrom: Self.emptySet),
            actor: actor)
        return await self.made(state.uuid, op) ? PackRef.localId(state.uuid, item) : nil
    }

    /// The pack's control measures, opened: the item already there (one emptied is used again), else a new one, made with the web's
    /// sentence. Their local id, or nil when they were not.
    public func openMeasures() async -> String? {
        guard let state = engine.open.value else { return nil }
        if let id = measures.packSession.activeId, PackRef.parse(id)?.pack == state.uuid { return id }
        measuresClosed = false
        if let item = state.items.first(where: PackRoutes.isMeasures) {
            let id = PackRef.localId(state.uuid, item.uuid)
            return await openInMeasures(id) ? id : nil
        }
        let item = newItem(.route)
        let name = PackRoutes.measuresName
        let op = PackSentences.newItemOp(.route, item: item, name: name, count: 0, data: Self.emptySet, actor: actor)
            .setting("summary", .string(PackSentences.measuresCreateSummary(actor, name: name)))
        guard await made(state.uuid, op) else { return nil }
        let id = PackRef.localId(state.uuid, item)
        return await openInMeasures(id) ? id : nil
    }

    /// Closes `item` in its editor; it stays in the pack. Its last change goes to the pack first.
    public func closeItem(_ item: String) async {
        guard let pack = engine.open.value?.uuid else { return }
        let id = PackRef.localId(pack, item)
        if lz.session.activeId == id { lz.letGo() }
        if routes.session.activeId == id { routes.letGo() }
        if measures.packSession.activeId == id { measuresClosed = true }
        _ = try? await lz.session.closeIfOpen(id)
        _ = try? await routes.session.closeIfOpen(id)
        _ = try? await measures.packSession.closeIfOpen(id)
        await threatSync.hide(id)
        countOpen()
    }

    /// *Close here* (the web's `closeItem`): `item` closed in its editor, and a route set with nothing in it then taken out of the pack for
    /// everyone (the owner's call of 2026-12-06): an empty set is nobody's work. Whether it left the pack.
    @discardableResult
    public func closeHere(_ item: String) async -> Bool {
        guard let state = engine.open.value else { return false }
        let found = state.item(item)
        let removable =
            found?.kind == "route" && refusalNow(state) == nil && PackRoutes.holdsNothing(seenData(item))
        await closeItem(item)
        // What it sent as it closed may be something after all; so may what someone else did meanwhile.
        guard removable, let now = engine.open.value, now.uuid == state.uuid, let still = now.item(item),
            PackRoutes.holdsNothing(still.data)
        else { return false }
        return await made(state.uuid, PackSentences.emptySetOp(item, name: still.name, actor: actor))
    }

    /// Whether closing `item` here takes it out of the pack: a route set with nothing in it, in a pack that can be changed.
    public func closingRemoves(_ item: PackItemView) -> Bool {
        guard item.kind == "route", let state = engine.open.value, refusalNow(state) == nil else { return false }
        return PackRoutes.holdsNothing(seenData(item.uuid))
    }

    /// Renames `item` for everyone in the pack, trimmed and in capitals as every name in a pack is. Nil once it is on its way, else why not
    /// in words.
    public func renameItem(_ item: String, to typed: String) async -> String? {
        guard let state = engine.open.value, let found = state.item(item) else { return Self.words("missing") }
        // A document keeps its name as typed (an OPORD's title); the planning items are named in capitals, as everywhere else.
        let name = found.kind == "document" ? Js.trim(typed) : Js.trim(typed).uppercased()
        if name.isEmpty { return "Enter a name." }
        if name.unicodeScalars.count > 100 { return "Enter a name of up to 100 characters." }
        if name.utf16.elementsEqual(found.name.utf16) { return nil }
        let op = JSONObject([
            ("type", .string("item.rename")), ("item", .string(item)), ("name", .string(name)),
            ("summary", .string(PackSentences.renameSummary(actor, found.name, name))),
        ])
        do { return try await engine.edit(state.uuid, [op]).map(Self.words) } catch { return Self.notKept }
    }

    /// Removes `item` from the pack, for everyone in it: closed in its editor first, so its last change reaches the pack before it goes.
    /// Nil once it is on its way, else why not in words. What the pack would refuse is refused before anything is closed.
    public func removeItem(_ item: String) async -> String? {
        guard let state = engine.open.value, let found = state.item(item) else { return Self.words("missing") }
        if let why = refusalNow(state) { return Self.words(why) }
        await closeItem(item)
        do {
            return try await engine.edit(state.uuid, [PackSentences.deleteItemOp(item, name: found.name, actor: actor)]).map(Self.words)
        } catch { return Self.notKept }
    }

    /// Why nothing can be filed from one item to another yet: a route moved now would wait in one set while the other had it.
    var notReady: String? {
        guard let state = engine.open.value, let why = refusalNow(state) else { return nil }
        return Self.words(why)
    }

    /// Whether the pack, as the device has it, holds route `route` in set `id`: a change it refused, or held back, is not in it.
    func holds(route: String, in id: String) -> Bool {
        guard let ref = PackRef.parse(id), let item = engine.open.value?.item(ref.item) else { return false }
        return item.data["routes"]?.arrayValue?.contains { $0["id"]?.stringValue == route } == true
    }

    private func refusalNow(_ state: PackState) -> String? {
        if state.session == nil { return PackHeld.loading }
        if state.status == .paused { return PackHeld.paused }
        if state.isGone { return PackHeld.gone }
        return state.readOnly ? PackHeld.readOnly : nil
    }

    /// Writes whatever of the open pack the editors hold now, so it is on its way: before the pack is finished, which would refuse it.
    public func flushOpen() async throws {
        guard let pack = engine.open.value?.uuid else { return }
        func ours(_ id: String?) -> Bool { id.flatMap(PackRef.parse)?.pack == pack }
        if ours(lz.session.activeId) { try await lz.session.flush() }
        if ours(routes.session.activeId) { try await routes.session.flush() }
        if ours(measures.packSession.activeId) { try await measures.packSession.flush() }
        await threatSync.flush()
    }

    /// `item` as this person sees it, as the pack's data: the editor's document while it is open in one, else the pack's own view of it.
    /// What a copy saved to the Library is made from.
    public func seenData(_ item: String) -> JSONTree? {
        guard let state = engine.open.value, let found = state.item(item) else { return nil }
        let id = PackRef.localId(state.uuid, item)
        func shown<K: PackKind>(_ session: DocumentSession<K.Document>, _ items: PackItemStore<K>) -> JSONTree? {
            guard let document = session.active, items.idOf(document) == id else { return nil }
            return items.kind.docOf(document, carryFrom: items.baseline(id)?.carryFrom ?? found.data)
        }
        return shown(lz.session, lzItems) ?? shown(routes.session, routeItems) ?? shown(measures.packSession, measureItems)
            ?? threatSync.shown(id, found) ?? found.data
    }

    /// `op` made in `pack`: false, with the person told why, when the pack would not take it.
    func made(_ pack: String, _ op: JSONObject) async -> Bool {
        let refused: String?
        do { refused = try await engine.edit(pack, [op]) } catch { refused = "not_kept" }
        guard let refused else { return true }
        notices.say(.refused(pack: pack, localId: nil, reason: refused))
        return false
    }

    static let notKept = "This device could not keep that change. Is its storage full?"

    /// Why a pack would not take something, in words.
    public static func words(_ reason: String) -> String {
        switch reason {
        case "missing": "That item is no longer in the pack."
        case PackHeld.readOnly, "pack_finished": "This pack is read-only, so nothing in it can be changed."
        case PackHeld.loading: "The pack is still opening. Try again in a moment."
        case PackHeld.paused: "Sending to the pack is paused for now. Try again once it is back."
        case PackHeld.gone, PackHeld.closed: "The pack is no longer available."
        case "not_kept": notKept
        default: "The pack would not take that."
        }
    }
}
