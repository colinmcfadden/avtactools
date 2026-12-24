import CoreFormats
import CoreGeo
import CoreJS
import CoreModel
import CorePlanning
import CoreSync
import Foundation
import Observation

/// One saved set of local points in a list.
public struct PointSetSummary: Sendable, Equatable, Identifiable {
    public var uuid: String
    public var name: String
    public var pointCount: Int
    public var sync: SyncStatus
    public var conflictOf: String?
    public var updatedAt: String?
    public var id: String { uuid }
}

/// The saved sets of local points (Android's `PointSetRepository`): a record is the server's list of points, held as
/// `{"points": [...]}` (`PointSets`), synced as any record. The server refuses a set with no points, so one emptied here is deleted, never
/// saved.
public struct PointSetRepository: Sendable {
    let sync: SyncRepository
    let requests: any SyncRequests
    let newId: @Sendable () -> String

    public init(
        sync: SyncRepository, requests: any SyncRequests = NoSyncRequests(),
        newId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.sync = sync
        self.requests = requests
        self.newId = newId
    }

    public func sets() async throws -> [PointSet] {
        try await sync.records(.pointSet).map(setOf)
    }

    public func summaries() async throws -> [PointSetSummary] {
        try await sync.records(.pointSet).map { record in
            PointSetSummary(
                uuid: record.uuid, name: record.name, pointCount: setOf(record).pointCount, sync: record.status,
                conflictOf: record.conflictOf, updatedAt: record.updatedAt)
        }
    }

    public func read(_ uuid: String) async throws -> PointSet? {
        try await sync.record(.pointSet, uuid).map(setOf)
    }

    /// A new set of `points`, queued for the server. Nil, and nothing kept, when there are none.
    @discardableResult
    public func create(name: String, points: [SetPoint], uuid: String? = nil) async throws -> PointSet? {
        guard !points.isEmpty else { return nil }
        let set = PointSet(id: uuid ?? newId(), name: name, points: points)
        try await sync.create(.pointSet, name: name, data: PointSets.serialize(set), uuid: set.id)
        requests.requestSync()
        return set
    }

    /// Writes `set`; one left with no points is deleted.
    public func save(_ set: PointSet) async throws {
        if set.pointCount == 0 {
            try await delete(set.id)
            return
        }
        try await sync.edit(.pointSet, set.id, name: set.name, data: PointSets.serialize(set))
        requests.requestSync()
    }

    public func rename(_ uuid: String, to name: String) async throws {
        try await sync.edit(.pointSet, uuid, name: name)
        requests.requestSync()
    }

    public func delete(_ uuid: String) async throws {
        try await sync.delete(.pointSet, uuid)
        requests.requestSync()
    }

    public func duplicate(_ uuid: String, name: String) async throws -> String? {
        guard let record = try await sync.record(.pointSet, uuid) else { return nil }
        let copy = newId()
        try await sync.create(.pointSet, name: name, data: record.data, uuid: copy)
        requests.requestSync()
        return copy
    }

    func setOf(_ record: LocalRecord) -> PointSet {
        PointSets.parse(id: record.uuid, savedId: record.serverId, name: record.name, data: record.data)
    }
}

/// How each set is drawn on this device: its colour and whether it is shown. The server has no field for either, so they are kept here
/// (Android's `PointSetViews`). Colours are only `#RRGGBB`: the value reaches the map as a style value.
public protocol PointViewStore: AnyObject {
    func load() -> [String: PointView]
    func save(_ views: [String: PointView])
}

public struct PointView: Codable, Equatable, Sendable {
    public var color: String
    public var shown: Bool

    public init(color: String, shown: Bool) {
        self.color = color
        self.shown = shown
    }

    static func validColor(_ c: String) -> Bool {
        let u = Array(c.utf8)
        return u.count == 7 && u[0] == 0x23
            && u.dropFirst().allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}

public final class InMemoryPointViewStore: PointViewStore {
    public var kept: [String: PointView]
    public init(_ kept: [String: PointView] = [:]) { self.kept = kept }
    public func load() -> [String: PointView] { kept }
    public func save(_ views: [String: PointView]) { kept = views }
}

/// The views kept as JSON in the device's defaults: untrusted text, so anything that does not read is no view.
public final class DefaultsPointViewStore: PointViewStore {
    let defaults: UserDefaults
    let key: String

    public init(_ key: String, defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
    }

    public func load() -> [String: PointView] {
        guard let data = defaults.data(forKey: key), let views = try? JSONDecoder().decode([String: PointView].self, from: data) else {
            return [:]
        }
        return views.filter { PointView.validColor($0.value.color) }
    }

    public func save(_ views: [String: PointView]) {
        defaults.set(try? JSONEncoder().encode(views), forKey: key)
    }
}

/// A set of points as the map and the Imports panel see it: saved in the Library, or held for this session only.
public struct ShownPointSet: Equatable, Identifiable, Sendable {
    public var set: PointSet
    public var color: String
    public var shown: Bool
    /// Held in memory only: never saved, gone at sign-out.
    public var session: Bool
    public var sync: SyncStatus?
    public var conflictOf: String?
    public var updatedAt: String?
    public var id: String { self.set.id }
}

/// A point held on the map or in the panel: a point id is unique only within its set.
public struct HeldPoint: Equatable, Sendable {
    public var setId: String
    public var pointId: String

    public init(setId: String, pointId: String) {
        self.setId = setId
        self.pointId = pointId
    }
}

/// A point typed into the point form, as the web's `pointFromForm` reads it.
public struct LocalPointDraft: Equatable, Sendable {
    public var name = ""
    public var position = ""
    public var elevation = ""
    public var group = ""
    public var description = ""

    public init(name: String = "", position: String = "", elevation: String = "", group: String = "", description: String = "") {
        self.name = name
        self.position = position
        self.elevation = elevation
        self.group = group
        self.description = description
    }

    public enum Field: Hashable, Sendable { case name, position, elevation }

    public static let limits = (name: 50, description: 255, group: 50, elevationFt: 100_000.0)

    /// The point it comes to (its id still to be given), or the words for each field that is wrong. Blank elevation is no elevation,
    /// never 0.
    public func check() -> Result<SetPoint, Problems> {
        var problems: [Field: String] = [:]
        let cleanName = Self.cut(name, Self.limits.name).uppercased(with: Locale(identifier: "en_US_POSIX"))
        if cleanName.isEmpty { problems[.name] = "Give the point a name." }
        var at: LatLon?
        if case .found(let found, _) = PlaceSearch.resolve(position) { at = found }
        if at == nil { problems[.position] = "Enter an MGRS grid or a lat/long the point is at." }
        var elevationFt: Double?
        let typed = Js.trim(elevation)
        if !typed.isEmpty {
            let n = JsNumber.of(.string(typed))
            if !n.isFinite || abs(n) > Self.limits.elevationFt {
                problems[.elevation] = "Elevation is a number of feet, or blank if it is not known."
            } else {
                elevationFt = n
            }
        }
        guard problems.isEmpty, let at else { return .failure(Problems(words: problems)) }
        let groupText = Self.cut(group, Self.limits.group)
        return .success(
            SetPoint(
                id: "", name: cleanName, description: Self.cut(description, Self.limits.description),
                group: groupText.isEmpty ? PointFiles.defaultGroup : groupText, icon: "", elevationFt: elevationFt, lat: at.lat, lon: at.lon
            ))
    }

    public struct Problems: Error, Equatable, Sendable {
        public var words: [Field: String]
    }

    /// By characters, so an emoji at the limit is left whole or left out, never split.
    static func cut(_ text: String, _ limit: Int) -> String { String(Js.trim(text).prefix(limit)) }
}

/// The local points: the saved sets, the sets held for this session, how each is drawn, the point held, and points made by hand
/// (Android's `LocalPoints` and `PointsViewModel`; the web's `useLocalPoints`).
@MainActor
@Observable
public final class PointsWorkspace {
    public let repository: PointSetRepository
    @ObservationIgnored let viewStore: PointViewStore

    public private(set) var library: [PointSet] = []
    @ObservationIgnored private var librarySync: [String: (SyncStatus, String?, String?)] = [:]
    public private(set) var sessionSets: [PointSet] = []
    public private(set) var views: [String: PointView]
    public var held: HeldPoint?
    public var error: String?
    public var notice: String?
    @ObservationIgnored var newPointId: () -> String = {
        "pt-\(Int64(Date().timeIntervalSince1970 * 1000))-\(String(UUID().uuidString.lowercased().prefix(6)))"
    }
    @ObservationIgnored var newSetId: () -> String = { UUID().uuidString.lowercased() }

    public static let maxSessionSets = 10
    public static let newSetName = "CUSTOM POINTS"

    public init(repository: PointSetRepository, views: PointViewStore) {
        self.repository = repository
        viewStore = views
        self.views = views.load()
    }

    public func reload() async {
        guard let sets = try? await repository.sets(), let summaries = try? await repository.summaries() else { return }
        library = sets
        librarySync = Dictionary(summaries.map { ($0.uuid, ($0.sync, $0.conflictOf, $0.updatedAt)) }, uniquingKeysWith: { a, _ in a })
        settle()
    }

    /// Every set, the Library's then this session's, with how each is drawn.
    public var sets: [ShownPointSet] {
        let all = library.map { ($0, false) } + sessionSets.map { ($0, true) }
        var taken = Set(views.values.map(\.color))
        return all.map { set, session in
            let view =
                views[set.id]
                ?? {
                    let color = RouteColors.next(taken)
                    taken.insert(color)
                    return PointView(color: color, shown: true)
                }()
            return ShownPointSet(
                set: set, color: view.color, shown: view.shown, session: session, sync: librarySync[set.id]?.0,
                conflictOf: librarySync[set.id]?.1, updatedAt: librarySync[set.id]?.2)
        }
    }

    /// Every point of every set, hidden ones included, for a name typed on a route point to snap onto.
    public var names: LocalPointNames { LocalPointNames(library.flatMap(\.points) + sessionSets.flatMap(\.points)) }

    public func set(_ id: String) -> PointSet? { library.first { $0.id == id } ?? sessionSets.first { $0.id == id } }

    public func isSession(_ id: String) -> Bool { sessionSets.contains { $0.id == id } }

    public var heldPoint: (set: ShownPointSet, point: SetPoint)? {
        guard let held, let set = sets.first(where: { $0.id == held.setId }), set.shown, let point = set.set.point(held.pointId) else {
            return nil
        }
        return (set, point)
    }

    // MARK: Views

    public func toggleShown(_ id: String) {
        guard var view = sets.first(where: { $0.id == id }).map({ PointView(color: $0.color, shown: $0.shown) }) else { return }
        view.shown.toggle()
        views[id] = view
        if !view.shown, held?.setId == id { held = nil }
        viewStore.save(views)
    }

    public func setColor(_ id: String, _ color: String) {
        guard RouteColors.palette.contains(color), let current = sets.first(where: { $0.id == id }) else { return }
        views[id] = PointView(color: color, shown: current.shown)
        viewStore.save(views)
    }

    /// Gives every set its colour for good, and lets go of the views of sets that are gone so their colours are free.
    private func settle() {
        let ids = Set(library.map(\.id) + sessionSets.map(\.id))
        var next = views.filter { ids.contains($0.key) }
        for shown in sets where next[shown.id] == nil { next[shown.id] = PointView(color: shown.color, shown: shown.shown) }
        if next != views {
            views = next
            viewStore.save(next)
        }
    }

    // MARK: Sets

    /// Brings in points read from a file: saved to the Library under `name`, or held for this session only.
    @discardableResult
    public func bringIn(_ parsed: LocalPointSet, name: String, toLibrary: Bool) async -> PointSet? {
        let clean = Js.trim(name).uppercased(with: Locale(identifier: "en_US_POSIX"))
        guard !clean.isEmpty else {
            error = "Give the set a name."
            return nil
        }
        let id = newSetId()
        let suffix = String(id.prefix(6))
        let set = PointSets.fromLps(id: id, parsed: LocalPointSet(name: clean, points: parsed.points)) { "lps-\($0)-\(suffix)" }
        guard !set.points.isEmpty else {
            error = "No points found in this file."
            return nil
        }
        if toLibrary {
            do {
                try await repository.create(name: clean, points: set.points, uuid: id)
            } catch {
                self.error = "The points could not be kept."
                return nil
            }
            await reload()
        } else {
            if sessionSets.count >= Self.maxSessionSets { sessionSets.removeFirst() }
            sessionSets.append(set)
            settle()
        }
        return set
    }

    /// Keeps a session's set in the Library under its own id; it leaves the session once the Library lists it.
    public func saveToLibrary(_ id: String) async {
        guard let set = sessionSets.first(where: { $0.id == id }) else { return }
        do {
            try await repository.create(name: set.name, points: set.points, uuid: set.id)
        } catch {
            self.error = "The set could not be kept."
            return
        }
        await reload()
        if library.contains(where: { $0.id == id }) { sessionSets.removeAll { $0.id == id } }
        notice = "Saved \(set.name) to your Library."
    }

    public func removeFromSession(_ id: String) {
        sessionSets.removeAll { $0.id == id }
        if held?.setId == id { held = nil }
        settle()
    }

    public func rename(_ id: String, to name: String) async {
        let clean = Js.trim(name).uppercased(with: Locale(identifier: "en_US_POSIX"))
        guard !clean.isEmpty else {
            error = "Give the set a name."
            return
        }
        if let i = sessionSets.firstIndex(where: { $0.id == id }) {
            sessionSets[i].name = clean
            return
        }
        do { try await repository.rename(id, to: clean) } catch { self.error = "The set could not be renamed." }
        await reload()
    }

    public func delete(_ id: String) async {
        if isSession(id) {
            removeFromSession(id)
            return
        }
        do { try await repository.delete(id) } catch { self.error = "The set could not be deleted." }
        if held?.setId == id { held = nil }
        await reload()
    }

    public func duplicate(_ id: String) async -> String? {
        guard let set = library.first(where: { $0.id == id }) else { return nil }
        let name = LzNames.free(set.name, library.map(\.name))
        let copy = try? await repository.duplicate(id, name: name)
        await reload()
        return copy
    }

    // MARK: Points made by hand

    /// Adds a point typed in the form to the set `setId`, or to a new `CUSTOM POINTS` set in the Library when there is none, and holds
    /// it. The words for what is wrong, or nil once added.
    public func addPoint(_ draft: LocalPointDraft, to setId: String?) async -> LocalPointDraft.Problems? {
        let point: SetPoint
        switch draft.check() {
        case .failure(let problems): return problems
        case .success(var made):
            made.id = newPointId()
            point = made
        }
        if let setId, let i = sessionSets.firstIndex(where: { $0.id == setId }) {
            sessionSets[i].points.append(point)
            held = HeldPoint(setId: setId, pointId: point.id)
            return nil
        }
        if let setId, var set = library.first(where: { $0.id == setId }) {
            set.points.append(point)
            do { try await repository.save(set) } catch { self.error = "The point could not be kept." }
            await reload()
            held = HeldPoint(setId: setId, pointId: point.id)
            return nil
        }
        let name = LzNames.free(Self.newSetName, library.map(\.name))
        do {
            if let made = try await repository.create(name: name, points: [point], uuid: newSetId()) {
                await reload()
                held = HeldPoint(setId: made.id, pointId: point.id)
            }
        } catch {
            self.error = "The point could not be kept."
        }
        return nil
    }

    /// Changes a point's fields from the form; its id stays.
    public func editPoint(_ held: HeldPoint, _ draft: LocalPointDraft) async -> LocalPointDraft.Problems? {
        guard case .success(var made) = draft.check() else {
            if case .failure(let problems) = draft.check() { return problems }
            return nil
        }
        made.id = held.pointId
        await change(held.setId) { set in
            guard let i = set.points.firstIndex(where: { $0.id == held.pointId }) else { return }
            made.icon = set.points[i].icon
            made.extras = set.points[i].extras
            set.points[i] = made
        }
        return nil
    }

    /// Takes a point out of its set; a Library set left with none is deleted, as the server keeps none empty.
    public func deletePoint(_ held: HeldPoint) async {
        await change(held.setId) { $0.points.removeAll { $0.id == held.pointId } }
        if self.held == held { self.held = nil }
    }

    private func change(_ setId: String, _ edit: (inout PointSet) -> Void) async {
        if let i = sessionSets.firstIndex(where: { $0.id == setId }) {
            edit(&sessionSets[i])
            if sessionSets[i].pointCount == 0 { sessionSets.remove(at: i) }
            return
        }
        guard var set = library.first(where: { $0.id == setId }) else { return }
        edit(&set)
        do { try await repository.save(set) } catch { self.error = "The change could not be kept." }
        await reload()
    }

    // MARK: Out

    /// The set's points as GPX waypoints, to share.
    public func gpx(_ id: String) -> ExportFile? {
        guard let set = set(id), !set.points.isEmpty else { return nil }
        return ExportFile(
            fileName: PointFiles.fileName(set.name, "gpx"), bytes: Data(PointFiles.gpx(name: set.name, points: set.points).utf8),
            warning: nil)
    }

    public func signedOut() {
        sessionSets = []
        library = []
        librarySync = [:]
        held = nil
    }
}

/// A map overlay brought in from a KMZ or a KML: held for this session only (the server's overlay library is not one the apps may rely on
/// yet), drawn until it is hidden or taken away.
public struct SessionOverlay: Identifiable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var overlay: Overlay
    public var shown: Bool
}

@MainActor
@Observable
public final class OverlayWorkspace {
    public private(set) var overlays: [SessionOverlay] = []
    public static let max = 10

    public init() {}

    @discardableResult
    public func add(_ overlay: Overlay, name: String) -> SessionOverlay {
        let clean = Js.trim(name).isEmpty ? overlay.name : Js.trim(name)
        let made = SessionOverlay(
            id: UUID().uuidString.lowercased(), name: clean.uppercased(with: Locale(identifier: "en_US_POSIX")), overlay: overlay,
            shown: true)
        if overlays.count >= Self.max { overlays.removeFirst() }
        overlays.append(made)
        return made
    }

    public func toggle(_ id: String) {
        guard let i = overlays.firstIndex(where: { $0.id == id }) else { return }
        overlays[i].shown.toggle()
    }

    public func remove(_ id: String) { overlays.removeAll { $0.id == id } }

    public func signedOut() { overlays = [] }
}
