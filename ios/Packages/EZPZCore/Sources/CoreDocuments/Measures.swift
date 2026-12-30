import CoreGeo
import CoreJS
import CoreMap
import CoreMissionPacks
import CoreModel
import CorePlanning
import Foundation
import Observation

/// A line of a set of control measures: a FLOT or a phase line.
public enum LineKind: String, Sendable, Equatable {
    case flot, phaseLine

    /// The key of the set's document the kind's lines are under.
    public var key: String { self == .flot ? "flots" : "phaseLines" }
    public var noun: String { self == .flot ? "FLOT" : "phase line" }
}

/// One line of an open set of control measures, as the map, the panel and the held bar read it.
public struct MeasureLine: Equatable, Identifiable, Sendable {
    public var setId: String
    public var kind: LineKind
    /// The line as it is kept, `{id, points, flipped?}` or `{id, name, points}`, with whatever a newer release adds.
    public var data: JSONObject
    public var lineId: String { data["id"].map { Js.text($0) } ?? "" }
    public var id: String { "\(setId)/\(kind.rawValue)/\(lineId)" }
    public var points: [LatLon] { SetLines.linePoints(.object(data)) }
    public var flipped: Bool { Js.truthy(data["flipped"]) }
    /// `FLOT`, or `PL <NAME>`.
    public var label: String { kind == .flot ? "FLOT" : PhaseLines.label(.object(data)) }
    public var lengthKm: Double { SetLines.lineLengthKm(.object(data)) }

    public static func == (a: MeasureLine, b: MeasureLine) -> Bool {
        a.setId == b.setId && a.kind == b.kind && JSONTree.object(a.data) == .object(b.data)
    }
}

/// An open set of control measures: its record and its lines.
public struct MeasuresSet: Equatable, Identifiable, Sendable {
    public var set: RouteSet
    public var id: String { self.set.id }
    public var name: String { self.set.name }

    public func lines(_ kind: LineKind) -> [MeasureLine] {
        SetLines.linesFromData(.object(set.extras), key: kind.key).compactMap { tree in
            guard case .object(let o) = tree else { return nil }
            return MeasureLine(setId: set.id, kind: kind, data: o)
        }
    }

    public var lines: [MeasureLine] { lines(.flot) + lines(.phaseLine) }

    /// The set with the kind's lines replaced; the key is left out when there are none, as the web saves it.
    func with(_ kind: LineKind, _ list: [JSONObject]) -> MeasuresSet {
        var copy = self
        copy.set.extras = list.isEmpty ? set.extras.removing(kind.key) : set.extras.setting(kind.key, .array(list.map { .object($0) }))
        return copy
    }
}

/// A line being drawn: its kind and the points so far.
public struct LineDraft: Equatable, Sendable {
    public var kind: LineKind
    public var points: [LatLon]
    public var canFinish: Bool { points.count >= 2 }
}

/// The line held on the map.
public struct HeldLine: Equatable, Hashable, Sendable {
    public var setId: String
    public var kind: LineKind
    public var lineId: String

    public init(setId: String, kind: LineKind, lineId: String) {
        self.setId = setId
        self.kind = kind
        self.lineId = lineId
    }
}

/// FLOTs and phase lines (the web's `useSetLines`, `useFlots`, `usePhaseLines`; docs/IOS_PLAN.md §1.4). They belong to no route set: a
/// set of control measures is a route set's record with no routes, `{version: 1, flots?, phaseLines?, routes: []}`, named CONTROL
/// MEASURES, so the server, the sync and the web know it already (`SetLines.isMeasuresSet`). The first line drawn makes one; new lines
/// go into the first one open. Each change is saved at once (the record is the document, as for a route set), and none is under undo,
/// as on the web. A line needs two points; one line is drawn at a time, and nothing else is drawn meanwhile (`DrawingMode`).
@MainActor
@Observable
public final class MeasuresWorkspace {
    /// The person's own sets open now; set aside, unseen, while a mission pack is open.
    private var own: [MeasuresSet] = []
    /// The open pack's control measures (one item, a route set with no routes), while a pack is open.
    @ObservationIgnored public let packSession: RouteSession
    public private(set) var inPack = false
    /// The pack's set with a vertex under the finger, before it is sent.
    private var dragged: MeasuresSet?
    /// The sets on the map: the open pack's while one is open, else the person's own.
    public var sets: [MeasuresSet] {
        if !inPack { return own }
        if let dragged { return [dragged] }
        return packSession.active.map { [MeasuresSet(set: $0)] } ?? []
    }
    /// The pack's half of what is done here, given by `PackWorkspace`.
    @ObservationIgnored weak var packs: PackWorkspace?
    /// Every saved set of control measures, for the Library and for telling them apart from route sets.
    public private(set) var library: [RouteSetSummary] = []
    public private(set) var draft: LineDraft?
    public var held: HeldLine?
    public var error: String?
    public var notice: String?

    @ObservationIgnored let repository: RouteRepository
    @ObservationIgnored let mode: DrawingMode
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var newId: () -> String = {
        "\(Int64(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8).lowercased())"
    }
    // A vertex being dragged: where the line was before, so a drag that ends where it began saves nothing.
    @ObservationIgnored private var drag: (line: HeldLine, index: Int, before: MeasuresSet)?
    @ObservationIgnored private var restored = false

    static let openKey = "ezpz.openMeasures"

    public init(
        repository: RouteRepository, mode: DrawingMode, packSession: RouteSession? = nil, defaults: UserDefaults = .standard
    ) {
        self.packSession = packSession ?? .routes(repository)
        self.repository = repository
        self.mode = mode
        self.defaults = defaults
    }

    // MARK: Lists

    /// The saved sets that are control measures: no routes, and lines (or the name a set of them is made with).
    public func reload() async {
        guard let all = try? await repository.summaries() else { return }
        var found: [RouteSetSummary] = []
        for summary in all where !summary.isMission && summary.routeCount == 0 {
            guard let set = try? await repository.read(summary.uuid) else { continue }
            if Self.isMeasures(set) { found.append(summary) }
        }
        library = found
        // A set deleted elsewhere is let go of; one renamed elsewhere is read again.
        let names = Dictionary(found.map { ($0.uuid, $0.name) }, uniquingKeysWith: { a, _ in a })
        var next: [MeasuresSet] = []
        for open in own {
            guard names[open.id] != nil else { continue }
            if let fresh = try? await repository.read(open.id) { next.append(MeasuresSet(set: fresh)) } else { next.append(open) }
        }
        if next != own { own = next }
        keepOpenIds()
        if let held, line(held) == nil { self.held = nil }
    }

    /// Whether a set is control measures and no route set.
    public static func isMeasures(_ set: RouteSet) -> Bool {
        guard set.mission == nil, set.routes.isEmpty, set.unreadable.isEmpty else { return false }
        let document = JSONTree.object(set.extras.setting("routes", .array([])))
        let made = set.name.uppercased().hasPrefix(SetLines.measuresName)
        return SetLines.isMeasuresSet(document, made: made)
    }

    public var ids: Set<String> { Set(library.map(\.uuid)) }

    /// Opens the sets that were open at the last launch.
    public func restore() async {
        guard !restored else { return }
        restored = true
        // Read before the reload, which writes the open list as it is (empty at launch).
        let last = defaults.stringArray(forKey: Self.openKey) ?? []
        for id in last where !own.contains(where: { $0.id == id }) {
            if let set = try? await repository.read(id), Self.isMeasures(set) { own.append(MeasuresSet(set: set)) }
        }
        await reload()
    }

    public func set(_ id: String) -> MeasuresSet? { sets.first { $0.id == id } }

    public func line(_ held: HeldLine) -> MeasureLine? {
        set(held.setId)?.lines(held.kind).first { $0.lineId == held.lineId }
    }

    public var heldLine: MeasureLine? { held.flatMap(line) }

    public var lines: [MeasureLine] { sets.flatMap(\.lines) }

    // MARK: Sets

    @discardableResult
    public func open(_ id: String) async -> Bool {
        if set(id) != nil { return true }
        if inPack {
            guard let ref = PackRef.parse(id) else {
                error = Self.ownInPack
                return false
            }
            return await packs?.openItem(ref.item) ?? false
        }
        guard let found = try? await repository.read(id), Self.isMeasures(found) else {
            error = "Those control measures are no longer here."
            return false
        }
        own.append(MeasuresSet(set: found))
        keepOpenIds()
        return true
    }

    /// Takes the set off the map; it stays in the Library.
    public func close(_ id: String) {
        if held?.setId == id { held = nil }
        if let ref = PackRef.parse(id) {
            Task { await packs?.closeHere(ref.item) }
            return
        }
        own.removeAll { $0.id == id }
        keepOpenIds()
    }

    public func delete(_ id: String) async {
        if let ref = PackRef.parse(id) {
            if held?.setId == id { held = nil }
            if let why = await packs?.removeItem(ref.item) { error = why }
            return
        }
        close(id)
        do {
            try await repository.delete(id)
        } catch {
            self.error = "Those control measures could not be deleted."
        }
        await reload()
    }

    /// Renames the set. Nil when done; else why not.
    public func rename(_ id: String, to typed: String) async -> String? {
        let name = RouteSetNames.clean(typed)
        guard !name.isEmpty else { return "Type a name." }
        if let ref = PackRef.parse(id) { return await packs?.renameItem(ref.item, to: name) }
        guard var open = set(id) else {
            do { try await repository.rename(id, to: name) } catch { return "They could not be renamed." }
            await reload()
            return nil
        }
        open.set.name = name
        await write(open)
        await reload()
        return nil
    }

    static let ownInPack = "Your own control measures open in Personal: switch to it from the workspace to open these."

    private func keepOpenIds() { defaults.set(own.map(\.id), forKey: Self.openKey) }

    // MARK: Drawing

    /// Starts a line. Nil when drawing has started, or why not in words.
    @discardableResult
    public func start(_ kind: LineKind) -> String? {
        if draft?.kind == kind { return nil }
        if draft != nil { cancel() }
        if let refusal = mode.begin(.line) { return refusal }
        held = nil
        draft = LineDraft(kind: kind, points: [])
        return nil
    }

    @discardableResult
    public func add(_ at: LatLon) -> Bool {
        guard var current = draft, (-90.0...90.0).contains(at.lat), (-180.0...180.0).contains(at.lon) else { return false }
        current.points.append(at)
        draft = current
        return true
    }

    public func removeLast() {
        guard var current = draft, !current.points.isEmpty else { return }
        current.points.removeLast()
        draft = current
    }

    public func cancel() {
        draft = nil
        mode.end(.line)
    }

    /// The name a new phase line is offered: a word of the phonetic alphabet no phase line open has.
    public var nextPhaseLineName: String {
        PhaseLines.nextName(lines.filter { $0.kind == .phaseLine }.map { .object($0.data) })
    }

    /// Makes the draft a line in the first set open, or in a new set of control measures. A phase line takes `name` (cleaned; an
    /// empty one is the offered name). Nil when made; else why not, and drawing goes on.
    @discardableResult
    public func finish(name: String = "") async -> String? {
        guard let current = draft else { return "Nothing is being drawn." }
        guard current.canFinish else { return "A \(current.kind.noun) needs at least 2 points." }
        var target: MeasuresSet
        if inPack {
            guard await packs?.openMeasures() != nil, let ours = sets.first else { return "The control measures could not be made." }
            target = ours
        } else if let first = sets.first {
            target = first
        } else {
            let title = RouteSetNames.free(SetLines.measuresName, (try? await repository.summaries())?.map(\.name) ?? [])
            guard let made = try? await repository.create(name: title) else { return "The control measures could not be made." }
            target = MeasuresSet(set: made)
            own.insert(target, at: 0)
            keepOpenIds()
        }
        let lineId = "\(current.kind == .flot ? "flot" : "pl")-\(newId())"
        let line: JSONObject =
            current.kind == .flot
            ? Flots.create(points: current.points, id: lineId)
            : PhaseLines.create(
                points: current.points, id: lineId,
                name: .string(PhaseLines.cleanName(.string(name)).isEmpty ? nextPhaseLineName : name))
        target = target.with(current.kind, target.lines(current.kind).map(\.data) + [line])
        cancel()
        await write(target)
        held = HeldLine(setId: target.id, kind: current.kind, lineId: lineId)
        await reload()
        return nil
    }

    // MARK: Changes

    private func change(_ held: HeldLine, _ edit: (JSONObject) -> JSONObject?) async {
        guard let open = set(held.setId) else { return }
        let list = open.lines(held.kind).compactMap { line in line.lineId == held.lineId ? edit(line.data) : line.data }
        await write(open.with(held.kind, list))
    }

    /// Flips a FLOT's scallops to the other side.
    public func flip(_ held: HeldLine) async { await change(held) { Flots.flip($0) } }

    /// Renames a phase line; a name with nothing in it changes nothing.
    public func renameLine(_ held: HeldLine, to typed: String) async {
        await change(held) { PhaseLines.rename($0, to: .string(typed)) }
    }

    public func deleteLine(_ held: HeldLine) async {
        if self.held == held { self.held = nil }
        await change(held) { _ in nil }
    }

    /// The index of the held line's vertex within `reach` of a screen point, the nearest first.
    public func vertex(near point: CoreMap.ScreenPoint, reach: Double, project: (LatLon) -> CoreMap.ScreenPoint?) -> Int? {
        guard let line = heldLine else { return nil }
        var best: (Int, Double)?
        for (i, p) in line.points.enumerated() {
            guard let s = project(p) else { continue }
            let d = hypot(s.x - point.x, s.y - point.y)
            if d <= reach, d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best?.0
    }

    /// Picks up a vertex of the held line.
    public func pickUp(_ index: Int) -> Bool {
        if let why = packs?.lockedReason(held?.setId) {
            error = why
            return false
        }
        guard let held, let open = set(held.setId), let line = line(held), line.points.indices.contains(index) else { return false }
        drag = (held, index, open)
        return true
    }

    public var dragging: Bool { drag != nil }

    /// Moves the vertex picked up; the line is drawn where it is, and saved when the finger lifts.
    public func dragged(to at: LatLon) {
        guard let drag, let open = set(drag.line.setId) else { return }
        let list = open.lines(drag.line.kind).map { line -> JSONObject in
            guard line.lineId == drag.line.lineId else { return line.data }
            var points = line.points
            guard points.indices.contains(drag.index) else { return line.data }
            points[drag.index] = at
            return line.data.setting("points", SetLines.plainPoints(points))
        }
        let moved = open.with(drag.line.kind, list)
        if inPack { dragged = moved } else if let index = own.firstIndex(where: { $0.id == open.id }) { own[index] = moved }
    }

    public func dragEnded() async {
        guard let ended = drag else { return }
        drag = nil
        defer { dragged = nil }
        guard let now = set(ended.line.setId), now != ended.before else { return }
        await write(now)
    }

    /// Writes the set and keeps what was written (a set deleted elsewhere comes back under a new id).
    private func write(_ next: MeasuresSet) async {
        if inPack {
            if let why = packs?.lockedReason(next.id) {
                error = why
                return
            }
            // Someone else may have changed another line since: what is written is this change, measured from what the editor holds now.
            packSession.edit("Change control measures") { _ in next.set }
            dragged = nil
            do { try await packSession.flush() } catch { self.error = "The control measures could not be saved." }
            return
        }
        do {
            let saved = try await repository.save(next.set)
            let kept = MeasuresSet(set: saved)
            if let index = own.firstIndex(where: { $0.id == next.id }) { own[index] = kept } else { own.append(kept) }
            if saved.id != next.id {
                if held?.setId == next.id { held?.setId = saved.id }
                keepOpenIds()
            }
        } catch {
            self.error = "The control measures could not be saved."
        }
    }

    /// A mission pack is open: its control measures are the ones on the map, and the person's own are set aside.
    func enterPack() {
        cancel()
        held = nil
        drag = nil
        inPack = true
    }

    func leavePack() {
        cancel()
        held = nil
        drag = nil
        dragged = nil
        inPack = false
        Task { await reload() }
    }

    public func signedOut() {
        cancel()
        own = []
        library = []
        held = nil
        drag = nil
        restored = false
    }
}
