import CoreFormats
import CoreGeo
import CoreJS
import CoreModel
import CoreNetwork
import CorePlanning
import Foundation
import Observation

/// The form for a threat being made (`id` nil) or changed: its fields and where it is, both applied only by Save, so closing it leaves the
/// threat as it was.
public struct ThreatEdit: Equatable, Sendable, Identifiable {
    public var threat: String?
    public var at: LatLon
    public var draft: ThreatDraft
    /// What is wrong with it, in words for the form itself.
    public var error: String?
    public let startedAt: LatLon
    public let startedDraft: ThreatDraft
    public let id = UUID()

    init(threat: String?, at: LatLon, draft: ThreatDraft) {
        self.threat = threat
        self.at = at
        self.draft = draft
        startedAt = at
        startedDraft = draft
    }

    public var isNew: Bool { threat == nil }
    /// Something was typed or moved since the form opened.
    public var changed: Bool { at != startedAt || draft != startedDraft }
    public var grid: String { ThreatWords.grid(at) }
}

/// What is said of a threat (Android's `ThreatsViewModel`, the web's `radarText`).
public enum ThreatWords {
    /// The common threat `sidc` is, or nil: the web's presets are a character short of a code's fifteen, so trailing dashes do not count.
    public static func preset(_ sidc: String) -> SymbolPreset? {
        func bare(_ s: String) -> String { String(s.reversed().drop { $0 == "-" }.reversed()).uppercased() }
        return SymbolPresets.threats.first { bare($0.sidc) == bare(sidc) }
    }

    public static func symbol(_ sidc: String) -> String { preset(sidc)?.label ?? "Custom symbol" }

    /// `Detect 25 nm · Engage 15 nm`.
    public static func reach(_ radars: [Radar]) -> String {
        let parts = radars.map { "\($0.type == Radars.engagement ? "Engage" : "Detect") \(JsNumber.toText($0.rangeNmi)) nm" }
        return parts.isEmpty ? "No radar" : parts.joined(separator: " · ")
    }

    public static func grid(_ at: LatLon) -> String {
        MgrsConverter.toMgrs(at.lat, at.lon)?.format() ?? "\(JsNumber.toFixed(at.lat, 5)), \(JsNumber.toFixed(at.lon, 5))"
    }

    public static func count(_ n: Int) -> String { n == 1 ? "1 threat" : "\(n) threats" }
}

/// Threats in and out: what the Threats panel, its form, the map and the import review do to the threats (Android's `ThreatsViewModel` and
/// `ThreatTransfer`), over the store, the masks and what this device leaves off.
@MainActor
@Observable
public final class ThreatsWorkspace {
    public let store: ThreatStore
    public let masks: ThreatMasks
    public let display: ThreatDisplay
    @ObservationIgnored private let api: ThreatApi
    /// Writes a `.ths` (the platform's SQLite, on the template); the app sets it.
    @ObservationIgnored private let writeThs: @Sendable ([Threat], Date) throws -> Data

    /// The threat held: on the map, and in the panel's list.
    public private(set) var held: String?
    public var editing: ThreatEdit?
    public var error: String?
    /// Said in the frame's toasts.
    public var notice: String?
    /// A file being made, in words, for its button.
    public private(set) var making: String?
    /// The saved sets, for the Library.
    public private(set) var library: [ThreatSetListing] = []
    /// Whether the account has threats at all: without them none is drawn, held or brought in.
    public private(set) var offered = false
    @ObservationIgnored private var seenWipes = 0
    @ObservationIgnored private var dragging: (id: String, grabbed: LatLon, start: LatLon, last: LatLon)?

    /// More than this in one file is not a threat picture, and would be held in memory and written whole at every change.
    public nonisolated static let maxImport = 1_000

    public init(
        store: ThreatStore, masks: ThreatMasks, display: ThreatDisplay, api: ThreatApi,
        writeThs: @escaping @Sendable ([Threat], Date) throws -> Data
    ) {
        self.store = store
        self.masks = masks
        self.display = display
        self.api = api
        self.writeThs = writeThs
    }

    // MARK: The account

    /// Whose threats these are, and what that account may do. `threats` off: none on the map (what is kept stays, for if they are turned on
    /// again). Saving needs `threats` and `cloud_save` both, since the server refuses a write without them.
    public func opened(account: String, threats: Bool, cloudSave: Bool) async {
        offered = threats
        await store.attach(account, saves: threats && cloudSave)
        masks.automatic = threats
        if !threats { letGo() }
        await reload()
    }

    /// The records changed: what is open follows them, and the Library's list is read again.
    public func reload() async {
        await store.followed()
        if let listed = try? await store.library.summaries() { library = listed }
        if let held, store.entry(held) == nil { self.held = nil }
        if let id = editing?.threat, store.entry(id) == nil { editing = nil }
    }

    public func signedOut() async {
        masks.automatic = false
        await store.signedOut()
        offered = false
        library = []
        error = nil
        making = nil
        letGo()
    }

    private func letGo() {
        held = nil
        editing = nil
        dragging = nil
    }

    // MARK: What is read

    /// The threats on the map and in the panel: none for an account without them.
    public var entries: [ThreatEntry] { offered ? store.entries : [] }

    public var heldEntry: ThreatEntry? { held.flatMap { id in entries.first { $0.id == id && $0.visible } } }

    // MARK: Holding

    /// Holds a threat, or puts down the one held. A hidden threat is not held: the map does not draw it, and the held bar would not show it.
    public func hold(_ id: String) {
        guard store.entry(id)?.visible == true else { return }
        held = held == id ? nil : id
    }

    public func putDown() { held = nil }

    public func toggleVisible(_ id: String) {
        guard let entry = store.entry(id) else { return }
        store.setVisible(id, !entry.visible)
        if entry.visible, held == id { held = nil }
    }

    /// Picks a threat up under the finger at `grabbed`.
    public func pickUp(_ id: String, at grabbed: LatLon) -> Bool {
        guard let t = store.entry(id)?.threat else { return false }
        held = id
        let start = LatLon(lat: t.lat, lon: t.lon)
        dragging = (id, grabbed, start, start)
        return true
    }

    public var isDragging: Bool { dragging != nil }

    /// Where the finger now is: the threat moves the ground the finger has travelled, so it does not jump to the finger.
    public func dragged(to at: LatLon) {
        guard var drag = dragging else { return }
        drag.last = LatLon(lat: drag.start.lat + at.lat - drag.grabbed.lat, lon: drag.start.lon + at.lon - drag.grabbed.lon)
        dragging = drag
        store.previewMove(drag.id, to: drag.last)
    }

    /// The finger lifted: what was moved is written. One not moved is written nothing.
    public func dragEnded() {
        if let drag = dragging, drag.last != drag.start { store.settle() }
        dragging = nil
    }

    // MARK: The form

    public func beginAdd(at: LatLon?) {
        guard let at else {
            error = "Move the map to where the threat should go first."
            return
        }
        error = nil
        editing = ThreatEdit(threat: nil, at: at, draft: .forNew(store.entries.count))
    }

    public func beginEdit(_ id: String) {
        guard let entry = store.entry(id) else { return }
        if entry.visible { held = id }
        error = nil
        editing = ThreatEdit(threat: id, at: LatLon(lat: entry.threat.lat, lon: entry.threat.lon), draft: .of(entry.threat))
    }

    /// Moves the threat in the form, feet north and east (negative: south, west).
    public func formNudge(_ northFt: Double, _ eastFt: Double) {
        guard let at = editing?.at else { return }
        formMove(GraphicEdits.offset(at, northM: northFt / Units.metersToFeet, eastM: eastFt / Units.metersToFeet))
    }

    public func formToCrosshair(_ at: LatLon?) {
        if let at { formMove(at) } else { editing?.error = "Move the map to where the threat should be first." }
    }

    /// Puts the threat in the form at a grid or coordinate typed. Nil when it is moved, else the words for the field.
    public func formToText(_ text: String) -> String? {
        switch PlaceSearch.resolve(text) {
        case .found(let at, _):
            formMove(at)
            return nil
        case .notUnderstood(let message): return message
        }
    }

    private func formMove(_ at: LatLon) {
        editing?.at = at
        editing?.error = nil
    }

    public func saveEdit() {
        guard let edit = editing else { return }
        switch edit.draft.check(at: edit.at, base: edit.threat.flatMap { store.entry($0)?.threat }) {
        case .refused(let words): editing?.error = words
        case .valid(let threat):
            editing = nil
            guard let id = edit.threat else {
                held = store.add(threat)
                notice = "Threat added."
                return
            }
            if store.replace(id, threat) {
                if store.entry(id)?.visible == true { held = id }
                notice = "Threat updated."
            } else {  // deleted, or wiped, while the form was open
                notice = "That threat is no longer here."
            }
        }
    }

    public func cancelEdit() { editing = nil }

    // MARK: Removing

    public func remove(_ id: String) {
        guard store.remove(id) else { return }
        if held == id { held = nil }
        if editing?.threat == id { editing = nil }
    }

    /// Takes every threat off the map. Saved sets stay, with nothing in them; a device's own picture goes, here and in its file.
    public func removeAll() {
        letGo()
        store.removeAll()
    }

    // MARK: The sets

    public func closeSet(_ id: String) async {
        guard let set = store.sets.first(where: { $0.id == id }) else { return }
        if await store.close(id) {
            letGo(of: set.entries.map(\.id))
        } else {
            notice = "“\(set.name)” could not be saved, so it stays open."
        }
    }

    /// The Library's *Open*: a saved set joins those on the map. Where its threats lie, for the map to go there.
    public func openSaved(_ uuid: String) async -> LatLon? {
        guard (try? await store.openSaved(uuid)) == true else {
            notice = "That set could not be opened."
            return nil
        }
        return Self.middle(store.sets.first { $0.id == uuid }?.entries.map(\.threat) ?? [])
    }

    public func renameSaved(_ uuid: String, to name: String) async {
        if (try? await store.renameSaved(uuid, to: name)) != true { notice = "The set could not be renamed." }
        await reload()
    }

    public func deleteSaved(_ uuid: String) async {
        let threats = store.sets.first { $0.id == uuid }?.entries.map(\.id) ?? []
        do {
            try await store.delete(uuid)
            letGo(of: threats)
        } catch { notice = "The set could not be deleted." }
        await reload()
    }

    public func duplicateSaved(_ uuid: String) async {
        if (try? await store.library.duplicate(uuid)) == nil { notice = "The set could not be duplicated." }
        await reload()
    }

    private func letGo(of threats: [String]) {
        if let held, threats.contains(held) { self.held = nil }
        if let id = editing?.threat, threats.contains(id) { editing = nil }
    }

    static func middle(_ threats: [Threat]) -> LatLon? {
        guard !threats.isEmpty else { return nil }
        let lats = threats.map(\.lat)
        let lons = threats.map(\.lon)
        return LatLon(lat: (lats.min()! + lats.max()!) / 2, lon: (lons.min()! + lons.max()!) / 2)
    }

    // MARK: In and out

    /// A file's threats as a set of their own called `name` (joining the picture, for an account that saves nothing). Their middle and how far
    /// they spread, for the map; nil when they are not brought in.
    public func bringIn(_ threats: [Threat], name: String) -> LatLon? {
        guard offered, !threats.isEmpty, threats.count <= Self.maxImport else { return nil }
        store.addAsSet(threats, name: name)
        return Self.middle(threats)
    }

    /// What goes in a file: every open set with threats, or the one called `set`; for an account with no sets, the picture as one.
    public func groups(_ set: String? = nil) -> [ThreatSend.Group] {
        let sets = store.saves ? store.sets.map { ($0.id, $0.name, $0.entries) } : [("device", ThreatSets.firstSetName, store.entries)]
        return sets.filter { (set == nil || $0.0 == set) && !$0.2.isEmpty }.map {
            ThreatSend.Group(name: $0.1, threats: $0.2.map(\.threat))
        }
    }

    private func baseName(_ groups: [ThreatSend.Group], _ set: String?) -> String {
        set == nil ? "threats" : groups.first?.name ?? "threats"
    }

    /// The `.ths` for every open set, or one: one flat list, since AMPS keeps no folders. Built on this device; nothing is sent.
    public func ths(_ set: String? = nil, named: String? = nil) async -> ExportFile? {
        let groups = groups(set)
        let threats = groups.flatMap(\.threats)
        guard !threats.isEmpty else {
            error = "There are no threats to export."
            return nil
        }
        making = "ths"
        defer { making = nil }
        let write = writeThs
        let built = await Task.detached { try? write(threats, Date()) }.value
        guard let built else {
            error = "The threat file could not be built."
            return nil
        }
        return ExportFile(fileName: ThreatSend.fileName(named ?? baseName(groups, set), "ths"), bytes: built)
    }

    /// The threats as a KMZ or KML, made by the server. **The only thing that sends threats to be made into a file, and only when the person
    /// presses the button for it** (docs/IOS_PLAN.md F2): their places, radars and words go up once, and nothing is kept.
    public func kmz(_ set: String? = nil, format: ThreatSend.Format) async -> ExportFile? {
        let groups = groups(set)
        let count = ThreatSend.count(groups)
        guard count > 0 else {
            error = "There are no threats to export."
            return nil
        }
        guard count <= ThreatSend.maxThreats else {
            error = "At most 1,000 threats can go in one file. Send one set at a time."
            return nil
        }
        error = nil
        making = format.rawValue
        defer { making = nil }
        let name = ThreatSend.fileName(baseName(groups, set), format.rawValue)
        let wipes = store.wipes
        do {
            let bytes = try await api.threatsKmz(ThreatSend.body(groups, fileName: name, format: format))
            guard store.wipes == wipes else { return nil }  // signed out meanwhile: it is nobody's here now
            return ExportFile(fileName: name, bytes: bytes)
        } catch let failure {
            error =
                if case .network? = (failure as? ApiError)?.kind {
                    "There is no connection to the server, which makes this file. The .ths is built on this device."
                } else { "The server could not make the file. Try again in a moment." }
        }
        return nil
    }
}
