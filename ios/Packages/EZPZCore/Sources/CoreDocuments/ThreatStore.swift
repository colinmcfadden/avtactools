import CoreJS
import CoreMissionPacks
import CoreModel
import CoreNetwork
import CoreSync
import CryptoKit
import Foundation
import Observation

/// How an open set of threats stands against the Library.
public enum ThreatSetStanding: Sendable {
    case saved
    /// A change is waiting for the pause to end, or being written.
    case saving
    /// A change could not be written. It is held here and tried again at the next change, or as the app goes to the back.
    case notSaved
}

/// A set of threats open on the map.
public struct ThreatSetView: Equatable, Sendable, Identifiable {
    /// The record's identity.
    public var id: String
    public var name: String
    public var entries: [ThreatEntry]
    public var standing: ThreatSetStanding
}

/// What the threat store asks of the open mission pack while its sets are the ones on the map (`PackThreatSync`, which keeps them in step
/// the other way).
@MainActor
protocol PackThreatLink: AnyObject {
    /// The identity and name a new set of the open pack gets (`name`, or the kind's own for none); nil with no pack to make it in.
    func newSet(_ name: String?) -> PackThreatSet?
    /// Puts `set` in the pack as a new item. Nil once it is on its way; else why not.
    func create(_ set: PackThreatSet) async throws -> String?
    /// Sends the pack what changed in `set`, or holds it back, or has it put back.
    func save(_ set: PackThreatSet) async throws
    /// `id` is off the map here, and stays in the pack.
    func closed(_ id: String)
    /// The set made here that the pack would not take, by `reason`: it has gone from the map, and the person is to hear why.
    func refused(_ set: PackThreatSet, _ reason: String)
}

/// The threats a crew is planning against: what the screens and the map read, in memory, and where it is kept. Android's `ThreatStore`.
///
/// **For an account that can save them** (`attach` with `saves`), they are named sets in the person's Library, as local points and routes
/// are (AGENTS.md §2, the owner's decision of 2026-10-12): every set open is drawn, a change is saved by itself a moment later and synced
/// like any record, and sign-out leaves them there for the next sign-in. Which are open is kept apart (`open`). A document another device
/// changed is laid over this one's threat by threat (`ThreatSets.merge`), never in place of it.
///
/// **For an account that cannot**, there are no sets and no records: the picture lives in one sealed file on the device and is wiped at
/// sign-out. One found there when an account that can save attaches becomes a set of that account's.
///
/// **While a mission pack is open** (`enterPack`) the sets on the map are the pack's, in place of the person's own, which are set aside
/// until it is left (`leavePack`), as the web's `packSets` replace them: a change goes to the pack through a `PackThreatLink` after the
/// same pause, each person's hidden threats and terrain masks stay here, and every set of the pack is drawn unless it was taken off the
/// map here. Nothing of a pack's threats reaches the Library, the sealed file or the list of open sets.
///
/// Easy to get wrong, each with a test:
/// - a write still queued must not bring back what was wiped: a queued write saves what the picture is *when it runs*, and an empty
///   picture is removed, not saved;
/// - a file or a record that cannot be written is never thrown at whoever edited: the change stays owed;
/// - a set not yet saved, with nothing in it, is never saved, so looking at the panel leaves no empty item in the Library.
@MainActor
@Observable
public final class ThreatStore {
    struct Held {
        var id: String
        var name: String
        var document = ThreatSetDocument()
        /// What the record says, as last read or written; nil for a set not saved yet.
        var savedDoc: JSONObject?
        var savedName: String?
        var owed = false
        var failed = false
        /// Counts the changes made, so a save can tell one made while it wrote.
        var changes = 0

        /// A set made here, in the open pack, that the pack has not been given yet.
        var unmade = false

        var packSet: PackThreatSet { PackThreatSet(id: id, name: name, document: document) }

        var hasContent: Bool { !document.threats.isEmpty || !document.unreadable.isEmpty }
    }

    /// The sets, oldest first: for an account that saves nothing, one with no name.
    private(set) var held: [Held] = []
    /// Whose sets `held` is, or nil while the picture is the device's alone.
    private(set) var account: String?
    private var chosen: String?

    /// The open pack whose sets `held` is, with the person's own set aside in `parked`; nil outside one.
    @ObservationIgnored private var pack: (any PackThreatLink)?
    @ObservationIgnored private var parked: (held: [Held], chosen: String?)?
    /// The pack's sets taken off the map here: a look at the pack does not put them back.
    @ObservationIgnored private var closedHere: Set<String> = []
    /// Whose the threats became while a pack was open: taken up as it is left.
    @ObservationIgnored private var attachLater: (account: String, saves: Bool)?
    /// Whether the threats on the map are the open pack's.
    public private(set) var inPack = false
    /// Why the threats on the map may not be changed (the open pack is read-only), or nil. What is each person's own (whether a threat is
    /// hidden, its mask) may.
    @ObservationIgnored public var lockedReason: @MainActor () -> String? = { nil }
    /// Told why a change was refused, for the person to hear.
    @ObservationIgnored public var refused: @MainActor (String) -> Void = { _ in }

    private var locked: Bool {
        guard inPack, let why = lockedReason() else { return false }
        refused(why)
        return true
    }

    /// The device's alone: no account that saves them, and no pack.
    private var deviceOnly: Bool { account == nil && !inPack }

    /// Goes up each time the picture is emptied or let go of (a wipe, *Remove all*, a sign-out): what was being done to it, a form open or a
    /// threat held, is to be let go.
    public private(set) var wipes = 0

    @ObservationIgnored private let vault: ThreatVault
    @ObservationIgnored let library: ThreatSetRepository
    @ObservationIgnored private let open: OpenDiagrams
    @ObservationIgnored private let clock: () -> Int64
    @ObservationIgnored private let wait: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var lastChangeAt: Int64 = 0
    @ObservationIgnored private var saveJobs: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let saving = AsyncLock()
    @ObservationIgnored private let attaching = AsyncLock()
    @ObservationIgnored private var offeredCopies: Set<String> = []
    /// Told of every change to the threats, for the masks.
    @ObservationIgnored var changed: () -> Void = {}

    /// How long a change waits for the next before it is saved, as an LZ/PZ's does.
    public nonisolated static let savePause = Duration.milliseconds(600)
    private static let device = "device"

    public init(
        vault: ThreatVault, library: ThreatSetRepository, open: OpenDiagrams,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.vault = vault
        self.library = library
        self.open = open
        self.clock = clock
        self.wait = wait
        if let kept = vault.load() {
            lastChangeAt = kept.savedAtMillis
            held = [Held(id: Self.device, name: ThreatSets.firstSetName, document: Self.document(kept.entries))]
        }
    }

    private static func document(_ entries: [ThreatEntry]) -> ThreatSetDocument {
        ThreatSetDocument(threats: entries.map { StoredThreat(entry: $0) })
    }

    // MARK: What is read

    /// The threats of every open set, each set's in the order they were made, the sets in the order they were opened.
    public var entries: [ThreatEntry] { held.flatMap { $0.document.threats.map(\.entry) } }

    /// The sets open now. Empty for an account that cannot save threats, whose picture has no sets.
    public var sets: [ThreatSetView] {
        if deviceOnly { return [] }
        return held.map {
            ThreatSetView(
                id: $0.id, name: $0.name, entries: $0.document.threats.map(\.entry),
                standing: $0.failed ? .notSaved : $0.owed ? .saving : .saved)
        }
    }

    /// The set a new threat goes into: the one chosen, else the last opened.
    public var activeSet: String? { chosen.flatMap { id in held.contains { $0.id == id } ? id : nil } ?? held.last?.id }

    /// The terrain masks held with the threats, whole, by the threat's id. One may be out of date; `ThreatSets.maskFits` says so.
    public var masks: [String: JSONObject] {
        var out: [String: JSONObject] = [:]
        for set in held { for t in set.document.threats { if let mask = t.mask { out[t.entry.id] = mask } } }
        return out
    }

    /// Whether the threats are this account's saved sets, rather than the device's own picture.
    public var saves: Bool { !deviceOnly }

    public func entry(_ id: String) -> ThreatEntry? {
        for set in held { if let t = set.document.threats.first(where: { $0.entry.id == id }) { return t.entry } }
        return nil
    }

    private var takenIds: Set<String> { Set(held.flatMap { $0.document.threats.map(\.entry.id) }) }

    private func setOf(_ threat: String) -> Int? { held.firstIndex { $0.document.threats.contains { $0.entry.id == threat } } }

    private func mark(_ i: Int) {
        held[i].owed = true
        held[i].changes += 1
    }

    // MARK: What is done to the threats

    /// Makes a threat of `threat`, at the end of the set new threats go into, and says what it was called.
    @discardableResult
    public func add(_ threat: Threat) -> String { addAll([threat]).first ?? "" }

    /// Makes a threat of each, in order, as one change, and says what each was called. With no set open, one is made.
    @discardableResult
    public func addAll(_ threats: [Threat]) -> [String] {
        guard !threats.isEmpty, !locked else { return [] }
        let made = entries(of: threats)
        if let target = activeSet, let i = held.firstIndex(where: { $0.id == target }) {
            held[i].document.threats += made
            mark(i)
            lastChangeAt = clock()
            written(target)
        } else {
            start(made, named: inPack ? nil : ThreatSets.firstSetName)
        }
        return made.map(\.entry.id)
    }

    /// Brings a file's threats in as a set of their own called `name`. For an account that saves nothing there are no sets, and they join
    /// the picture.
    @discardableResult
    public func addAsSet(_ threats: [Threat], name: String) -> [String] {
        guard !threats.isEmpty, !locked else { return [] }
        if deviceOnly { return addAll(threats) }
        let made = entries(of: threats)
        let clean = ThreatSets.cleanName(name)
        start(made, named: clean.isEmpty ? (inPack ? nil : ThreatSets.firstSetName) : clean)
        return made.map(\.entry.id)
    }

    private func entries(of threats: [Threat]) -> [StoredThreat] {
        var taken = takenIds
        let now = clock()
        return threats.map { threat in
            let id = ThreatIds.next(taken, now)
            taken.insert(id)
            return StoredThreat(entry: ThreatEntry(id: id, threat: threat))
        }
    }

    /// A new set of the threats `made`: in the open pack (named by it when `name` is nil), else the person's own.
    private func start(_ made: [StoredThreat], named name: String?) {
        let id: String
        if let pack {
            guard let fresh = pack.newSet(name) else { return }
            id = fresh.id
            held.append(
                Held(id: id, name: fresh.name, document: ThreatSetDocument(threats: made), owed: true, changes: 1, unmade: true))
        } else {
            id = account == nil ? Self.device : library.newId()
            held.append(
                Held(
                    id: id, name: name ?? ThreatSets.firstSetName, document: ThreatSetDocument(threats: made), owed: true, changes: 1))
            if account != nil { open.add(id) }
        }
        lastChangeAt = clock()
        written(id)
    }

    /// Puts `threat` in place of the one called `id`, keeping whether it is shown. False if there is no such threat.
    @discardableResult
    public func replace(_ id: String, _ threat: Threat) -> Bool { edit(id) { $0.entry.threat = threat } }

    @discardableResult
    public func move(_ id: String, to at: LatLon) -> Bool { edit(id) { Self.move(&$0, at) } }

    private static func move(_ t: inout StoredThreat, _ at: LatLon) {
        t.entry.threat.lat = at.lat
        t.entry.threat.lon = at.lon
    }

    /// Moves a threat as a finger drags it: shown at once but not yet written, since what it is written to is rewritten whole for every
    /// change. `settle` writes it when the finger lifts.
    @discardableResult
    public func previewMove(_ id: String, to at: LatLon) -> Bool { edit(id, writes: false) { Self.move(&$0, at) } }

    /// Writes the picture as it is now, after a drag.
    public func settle() {
        lastChangeAt = clock()
        for id in deviceOnly ? [Self.device] : held.filter(\.owed).map(\.id) { written(id) }
    }

    @discardableResult
    public func setVisible(_ id: String, _ visible: Bool) -> Bool { edit(id, own: true) { $0.entry.visible = visible } }

    @discardableResult
    public func remove(_ id: String) -> Bool {
        guard let i = setOf(id), !locked else { return false }
        held[i].document.threats.removeAll { $0.entry.id == id }
        mark(i)
        lastChangeAt = clock()
        written(held[i].id)
        return true
    }

    /// Keeps `mask` with a threat, in the saved form the web keeps it.
    @discardableResult
    func setMask(_ id: String, _ mask: JSONObject) -> Bool { edit(id, device: false, own: true) { $0.mask = mask } }

    /// `device` false: nothing in the device's sealed file changes, since it holds no masks. `own`: what is each person's own, which may
    /// be changed in a read-only pack too.
    private func edit(
        _ id: String, writes: Bool = true, device: Bool = true, own: Bool = false, _ how: (inout StoredThreat) -> Void
    ) -> Bool {
        guard let i = setOf(id), let n = held[i].document.threats.firstIndex(where: { $0.entry.id == id }), own || !locked else {
            return false
        }
        how(&held[i].document.threats[n])
        if device || !inPack { mark(i) }
        if device { lastChangeAt = clock() }
        // A mask in a pack is this device's alone, so nothing is owed for one.
        if inPack && !device {
            changed()
            return true
        }
        if writes && (device || !deviceOnly) { written(held[i].id) } else { changed() }
        return true
    }

    /// Empties every open set (the panel's *Remove all*): the sets stay, with nothing in them. For an account that saves nothing, the same
    /// as `wipe`.
    public func removeAll() {
        if locked { return }
        if deviceOnly {
            wipe()
            return
        }
        for i in held.indices {
            held[i].document.threats = []
            mark(i)
            written(held[i].id)
        }
        wipes += 1
    }

    /// Forgets every threat in memory and in the sealed file. What is in the Library stays.
    public func wipe() {
        held = []
        chosen = nil
        lastChangeAt = 0
        for job in saveJobs.values { job.cancel() }
        saveJobs = [:]
        vault.wipe()
        wipes += 1
        changed()
    }

    // MARK: The sets

    /// Chooses the set new threats go into.
    public func setActive(_ id: String) { if held.contains(where: { $0.id == id }) { chosen = id } }

    /// Names a set, in capitals, as the web does. False for a name with nothing in it, or a set that is not open.
    @discardableResult
    public func rename(_ id: String, to name: String) -> Bool {
        let clean = ThreatSets.cleanName(name)
        guard !clean.isEmpty, let i = held.firstIndex(where: { $0.id == id }), !locked else { return false }
        held[i].name = clean
        mark(i)
        written(id)
        return true
    }

    /// Names a saved set, open or not. False for a name with nothing in it, or a set that is no longer there.
    public func renameSaved(_ uuid: String, to name: String) async throws -> Bool {
        let clean = ThreatSets.cleanName(name)
        if clean.isEmpty { return false }
        if held.contains(where: { $0.id == uuid }) { return rename(uuid, to: clean) }
        return try await saving.run {
            guard try await library.record(uuid) != nil else { return false }
            try await library.rename(uuid, to: clean)
            return true
        }
    }

    /// Opens a saved set beside those open. False when it is not in the Library. A set open already stays as it is.
    public func openSaved(_ uuid: String) async throws -> Bool {
        try await saving.run {
            // The person's own are set aside while a pack is open.
            guard account != nil, !inPack else { return false }
            if held.contains(where: { $0.id == uuid }) { return true }
            guard let record = try await library.record(uuid) else { return false }
            take(record)
            return true
        }
    }

    private func take(_ record: LocalRecord) {
        held.append(heldOf(record, takenIds))
        open.add(record.uuid)
        changed()
    }

    private func heldOf(_ record: LocalRecord, _ used: Set<String>) -> Held {
        Held(
            id: record.uuid, name: record.name, document: ThreatSets.read(record.data, usedIds: used, freshPrefix: prefix(record.uuid)),
            savedDoc: record.data, savedName: record.name)
    }

    private func prefix(_ uuid: String) -> String { "threat-\(uuid.prefix(8))" }

    /// Takes a set off the map, once what was changed is saved. False when a change could not be saved, and the set stays open.
    public func close(_ id: String) async -> Bool {
        await save(id)
        guard let set = held.first(where: { $0.id == id }) else { return true }
        if let pack {
            // It stays in the pack; only this map lets it go. A change that could not go now is the join's to keep once it sees that.
            closedHere.insert(id)
            forget(id)
            pack.closed(id)
            return true
        }
        if set.owed && (set.hasContent || set.savedDoc != nil) { return false }
        forget(id)
        return true
    }

    /// Deletes a saved set. One open comes off the map, and nothing more of it is saved.
    public func delete(_ uuid: String) async throws {
        try await saving.run {
            forget(uuid)
            try await library.delete(uuid)
        }
    }

    private func forget(_ id: String) {
        saveJobs.removeValue(forKey: id)?.cancel()
        if chosen == id { chosen = nil }
        held.removeAll { $0.id == id }
        open.remove(id)
        changed()
    }

    private struct Read { let record: LocalRecord? }

    // MARK: Being one account's

    /// The threats are now this account's. With `saves` (the account has `threats` and `cloud_save`), its open sets come back, and a picture
    /// left on the device becomes a set in its Library. Without it, the picture stays the device's alone. Asked again for the same account,
    /// it does nothing.
    public func attach(_ account: String, saves: Bool) async {
        if inPack {
            attachLater = (account, saves)
            return
        }
        await attaching.run {
            guard saves else {
                await detach()
                return
            }
            if self.account == account { return }
            await detach()
            await saving.run {
                do {
                    let carried = try await carryOver(account)
                    var opened: [Held] = []
                    var used: Set<String> = []
                    for id in open.ids {
                        guard let record = try await library.record(id) else {
                            open.remove(id)  // deleted, or another account's: an id names nothing else
                            continue
                        }
                        let set = heldOf(record, used)
                        used.formUnion(set.document.threats.map(\.entry.id))
                        opened.append(set)
                    }
                    held = opened
                    chosen = nil
                    self.account = account
                    changed()
                    if carried { library.requests.requestSync() }
                } catch {
                    // The database could not be read: the picture stays the device's, and the next attach tries again.
                }
            }
        }
    }

    /// Makes the device's picture a set of `account`'s, named by what is in it, so a crash before the file is wiped cannot make a second.
    private func carryOver(_ account: String) async throws -> Bool {
        let threats = held.flatMap(\.document.threats)
        if threats.isEmpty { return false }
        let document = ThreatSets.write(ThreatSetDocument(threats: threats))
        let uuid = Self.uuid(of: "threats:carry:\(account):\(JSONTree.object(document).serialized)")
        if try await library.record(uuid) == nil {
            try await library.create(uuid, name: try await library.freeName(ThreatSets.firstSetName), document: document)
        }
        open.add(uuid)
        held = []
        vault.wipe()
        return true
    }

    nonisolated static func uuid(of text: String) -> String {
        var b = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        b[6] = b[6] & 0x0F | 0x80
        b[8] = b[8] & 0x3F | 0x80
        let t = (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])
        return UUID(uuid: t).uuidString.lowercased()
    }

    private func detach() async {
        if account == nil { return }
        await flush()
        account = nil
        held = []
        chosen = nil
        wipes += 1
        changed()
    }

    /// Signing out: what was changed is saved first, then memory and the sealed file are cleared. The Library's sets stay for the next
    /// sign-in.
    public func signedOut() async {
        await attaching.run {
            await flush()
            account = nil
            offeredCopies = []
            wipe()
        }
    }

    // MARK: Writing, and following what others write

    private func written(_ id: String) {
        changed()
        if deviceOnly { writeVault() } else { schedule(id) }
    }

    private func schedule(_ id: String, now: Bool = false) {
        saveJobs.removeValue(forKey: id)?.cancel()
        let wait = wait
        saveJobs[id] = Task { [weak self] in
            if !now { do { try await wait(Self.savePause) } catch { return } }
            guard let self, !Task.isCancelled else { return }
            // Off this task, which nothing can cancel part way through a write now.
            self.saveJobs[id] = nil
            Task { await self.save(id) }
        }
    }

    private func writeVault() {
        let now = entries
        // A file that cannot be written costs the next launch its picture, not this session its threats.
        if now.isEmpty { vault.wipe() } else { try? vault.save(ThreatPicture(savedAtMillis: lastChangeAt, entries: now)) }
    }

    /// Writes every change waiting, now: the app is going to the back, or the person is signing out.
    public func flush() async {
        if deviceOnly { return }
        for job in saveJobs.values { job.cancel() }
        saveJobs = [:]
        for id in held.filter(\.owed).map(\.id) { await save(id) }
    }

    private func index(_ id: String) -> Int? { held.firstIndex { $0.id == id } }

    private func save(_ id: String) async {
        if let pack {
            await save(id, to: pack)
            return
        }
        await saving.run {
            guard let i = index(id), held[i].owed, account != nil else { return }
            if held[i].savedDoc == nil && !held[i].hasContent {
                held[i].owed = false
                held[i].failed = false
                return
            }
            do { try await write(id) } catch { if let i = index(id) { held[i].failed = true } }
        }
    }

    // MARK: A mission pack's sets

    /// Why a new set may not go to the pack yet, not that it never can: it stays, to be tried again.
    private static let packLater: Set<String> = [PackHeld.paused, PackHeld.loading]

    /// A pack's set goes to the pack: a set made here first as a new item, and after that what changed in it.
    private func save(_ id: String, to link: any PackThreatLink) async {
        await saving.run {
            guard let i = index(id), held[i].owed else { return }
            let set = held[i]
            @MainActor func note(_ change: (inout Held) -> Void) { if let i = index(id) { change(&held[i]) } }
            do {
                if set.unmade {
                    if let refused = try await link.create(set.packSet) {
                        if Self.packLater.contains(refused) {
                            note { $0.failed = true }
                        } else {
                            forget(id)
                            link.refused(set.packSet, refused)
                        }
                        return
                    }
                    note { $0.unmade = false }
                } else {
                    try await link.save(set.packSet)
                }
                note {
                    $0.owed = $0.changes != set.changes
                    $0.failed = false
                }
            } catch { note { $0.failed = true } }
            if let i = index(id), held[i].owed { schedule(id) }
        }
    }

    /// The sets on the map are now `link`'s pack's, none of them yet; the person's own are written and set aside until `leavePack`.
    func enterPack(_ link: any PackThreatLink) async {
        await flush()
        guard pack == nil else { return }
        parked = (held, chosen)
        held = []
        chosen = nil
        pack = link
        inPack = true
        closedHere = []
        cancelSaves()
        wipes += 1
        changed()
    }

    /// Sends what waits, takes the pack's sets off the map and brings the person's own back. What the pack's sets were, for what could
    /// not be delivered.
    func leavePack() async -> [(set: PackThreatSet, unmade: Bool)] {
        await flush()
        guard let aside = parked else { return [] }
        let left = held
        cancelSaves()
        held = aside.held
        chosen = aside.chosen
        parked = nil
        pack = nil
        inPack = false
        closedHere = []
        wipes += 1
        changed()
        for id in held.filter(\.owed).map(\.id) { written(id) }
        if let later = attachLater {
            attachLater = nil
            await attach(later.account, saves: later.saves)
        }
        // What the Library made of them meanwhile (a pull, a delete) is taken up now.
        await followed()
        return left.map { ($0.packSet, $0.unmade) }
    }

    private func cancelSaves() {
        for job in saveJobs.values { job.cancel() }
        saveJobs = [:]
    }

    /// The pack's sets on the map, as they are now.
    var packSets: [PackThreatSet] { inPack ? held.map(\.packSet) : [] }
    func packSet(_ id: String) -> PackThreatSet? { inPack ? held.first { $0.id == id }?.packSet : nil }
    /// Whether `id` was made here and has not gone to the pack yet.
    func isUnmade(_ id: String) -> Bool { held.first { $0.id == id }?.unmade == true }
    func isClosedHere(_ id: String) -> Bool { closedHere.contains(id) }

    /// `set` of the open pack goes on the map, after those there.
    func takePackSet(_ set: PackThreatSet) {
        guard inPack, index(set.id) == nil else { return }
        closedHere.remove(set.id)
        held.append(Held(id: set.id, name: set.name, document: set.document))
        changed()
    }

    /// Lets `id` come back on the map at the next look at the pack.
    func reopenPackSet(_ id: String) { closedHere.remove(id) }

    /// Someone else's change to `id`, or one put back: laid over what is on the map, and nothing is owed for it.
    func layOverPackSet(_ id: String, _ how: (PackThreatSet) -> PackThreatSet) {
        guard let i = index(id) else { return }
        let after = how(held[i].packSet)
        saveJobs.removeValue(forKey: id)?.cancel()
        held[i].name = after.name
        held[i].document = after.document
        held[i].owed = false
        held[i].failed = false
        changed()
    }

    /// What is in `id` differs from what the pack was last given, with nothing to say a change is on its way: it is owed, after the pause
    /// or, `now`, at once.
    func owePackSet(_ id: String, now: Bool) {
        guard let i = index(id), now || saveJobs[id] == nil else { return }
        held[i].owed = true
        schedule(id, now: now)
    }

    /// `id` has left the pack (removed, or the pack gone): off the map, and what it was.
    func forgetPackSet(_ id: String) -> PackThreatSet? {
        guard let i = index(id) else { return nil }
        let set = held[i].packSet
        forget(id)
        return set
    }

    private func write(_ id: String) async throws {
        var working = id
        if let i = index(id), held[i].savedDoc != nil {
            if let record = try await library.record(id) {
                if let i = index(id), differs(record, held[i]) { layOver(id, record) }
            } else {
                // Deleted elsewhere while this was being changed: the work is kept, under an identity of its own.
                working = library.newId()
                adopt(id, as: working)
                if let i = index(working) {
                    held[i].savedDoc = nil
                    held[i].savedName = nil
                }
            }
        }
        guard let i = index(working) else { return }
        let set = held[i]
        let document = ThreatSets.write(set.document)
        var named = set.name
        if let saved = set.savedDoc {
            let sameName = set.name == set.savedName
            if !sameName || !ThreatSets.sameValue(.object(document), .object(saved)) {
                try await library.edit(working, name: sameName ? nil : set.name, document: document)
            }
        } else {
            named = try await library.freeName(set.name)
            try await library.create(working, name: named, document: document)
        }
        if let i = index(working) {
            if held[i].name == set.name { held[i].name = named }
            held[i].savedDoc = document
            held[i].savedName = named
            held[i].owed = held[i].changes != set.changes
            held[i].failed = false
            if held[i].owed { written(working) }
        }
        library.requests.requestSync()
    }

    private func adopt(_ from: String, as to: String) {
        saveJobs.removeValue(forKey: from)?.cancel()
        if chosen == from { chosen = to }
        if let i = index(from) { held[i].id = to }
        open.remove(from)
        open.add(to)
    }

    private func differs(_ record: LocalRecord, _ set: Held) -> Bool {
        record.name != set.savedName || !ThreatSets.sameValue(.object(record.data), set.savedDoc.map(JSONTree.object))
    }

    /// The records of the sets changed (a pull, another screen): what is open follows them.
    public func followed() async {
        guard account != nil, !inPack else { return }
        await saving.run {
            for set in held where set.savedDoc != nil {
                // A read that failed is tried again at the next change; nothing was altered.
                guard index(set.id) != nil, let read = try? await Read(record: library.record(set.id)) else { continue }
                if let record = read.record {
                    if let now = index(set.id), differs(record, held[now]) {
                        layOver(set.id, record)
                        await offerCopy(set.id)
                    }
                } else {
                    await gone(set)
                }
            }
        }
    }

    /// Someone else's version laid over this device's: what they changed comes in, what was changed here and not yet written stays.
    private func layOver(_ id: String, _ record: LocalRecord) {
        guard let i = index(id), let base = held[i].savedDoc else { return }
        let used = Set(held.filter { $0.id != id }.flatMap { $0.document.threats.map(\.entry.id) })
        var theirs = ThreatSets.read(record.data, usedIds: used, freshPrefix: prefix(id))
        theirs.threats = ThreatSets.merge(
            base: ThreatSets.read(base, usedIds: used, freshPrefix: prefix(id)).threats, mine: held[i].document.threats,
            theirs: theirs.threats)
        held[i].document = theirs
        if held[i].name == held[i].savedName { held[i].name = record.name }
        held[i].savedDoc = record.data
        held[i].savedName = record.name
        changed()
    }

    /// After a conflict the record is the server's, and this device's version is a copy beside it: shown too, so nothing seems to have
    /// vanished. Once.
    private func offerCopy(_ id: String) async {
        guard let records = try? await library.records(),
            let copy = records.first(where: { $0.conflictOf == id && !offeredCopies.contains($0.uuid) && index($0.uuid) == nil })
        else { return }
        offeredCopies.insert(copy.uuid)
        take(copy)
    }

    /// A record no longer there: gone for good, or moved to a new identity by the sync engine.
    private func gone(_ set: Held) async {
        guard let records = try? await library.records() else { return }
        let twin = records.first {
            $0.conflictOf == nil && $0.name == set.savedName && index($0.uuid) == nil
                && ThreatSets.sameValue(.object($0.data), set.savedDoc.map(JSONTree.object))
        }
        if let twin {
            adopt(set.id, as: twin.uuid)
        } else if let i = index(set.id), !held[i].owed {
            forget(set.id)  // one with a change owed is kept by its next save
        }
    }
}
