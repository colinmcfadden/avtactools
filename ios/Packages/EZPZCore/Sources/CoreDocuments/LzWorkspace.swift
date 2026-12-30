import CoreGeo
import CoreJS
import CoreMap
import CoreMissionPacks
import CoreModel
import CoreNetwork
import CorePlanning
import CoreSync
import Foundation
import Observation

/// What the slope tile says.
public enum SlopeTile: Equatable, Sendable {
    case measuring
    case unavailable(String)
    case measured(CorePlanning.LzSummary.SlopeCall, source: String, resolutionM: Double)
}

/// The open LZ/PZ's summary tiles (the web's `MissionSummary`): capacity for the mission aircraft, area, elevation, slope.
public struct LzSummaryTiles: Equatable, Sendable {
    public var aircraft: String
    public var capacity: Int
    public var areaSqFt: Int64
    public var elevation: String?
    public var slope: SlopeTile
    public var profile: SlopeProfile.Profile?
    /// The route's leg whose course the slope is judged on, in place of the landing doghouse's heading.
    public var landingLeg: String?
}

/// One open LZ/PZ in the panel's list.
public struct OpenLz: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var grid: String?
    public var status: DiagramStatus
    public var sync: SyncStatus?
    public var conflictOf: String?
    /// What holds of it in the open pack; nil for the person's own.
    public var pack: PackRowFacts?

    public init(
        id: String, name: String, grid: String?, status: DiagramStatus, sync: SyncStatus?, conflictOf: String?, pack: PackRowFacts? = nil
    ) {
        self.pack = pack
        self.id = id
        self.name = name
        self.grid = grid
        self.status = status
        self.sync = sync
        self.conflictOf = conflictOf
    }
}

/// The slope map's opacity: a percentage of the raster's own alpha, 10 to 100 in steps of 5 (the web's `slopeOpacityOf`). The person's,
/// on this device, never saved with a plan.
public enum SlopeOpacity {
    public static let defaultPercent = 55
    public static let min = 10
    public static let max = 100
    public static let step = 5
    public static func of(_ percent: Int) -> Int { (Swift.min(max, Swift.max(min, percent)) + step / 2) / step * step }
}

/// The LZ/PZ panel's work joined together (Android's `DiagramsViewModel` with the LZ/PZ parts of `HomeViewModel`): the open set,
/// making one at the crosshair, opening, closing, naming, analysing, the summary and weather of the open one, what a tap or a press
/// on the map is for, and dragging what is held.
@MainActor
@Observable
public final class LzWorkspace {
    public let repository: DiagramRepository
    public let session: DiagramSession
    public let open: OpenDiagrams
    public let analysis: AnalysisService
    public let weather: WeatherService
    public let aircraft: AircraftProfiles
    public let drawing: DrawingMode
    public let placement: GraphicPlacement
    public let boundary: BoundaryDrawing
    public let backstop: BackstopDrawing
    public let editor: GraphicsEditor

    /// Every LZ/PZ in the Library, as last read.
    public private(set) var library: [DiagramSummary] = []
    /// What went wrong last, in words for the panel's banner.
    public var error: String?
    /// Said once, then let go of (a toast).
    public var notice: String?
    public private(set) var busy = false
    /// The corner of the boundary held, if one is.
    public private(set) var heldCorner: BoundaryCornerRef?
    /// Whether the slope map is drawn: a device choice, on at each launch.
    public var slopeShown = true
    /// The slope map's opacity, a percentage; remembered on the device.
    public var slopeOpacity: Int {
        didSet {
            slopeOpacity = SlopeOpacity.of(slopeOpacity)
            defaults.set(slopeOpacity, forKey: Keys.opacity)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var drag: Drag?
    @ObservationIgnored private var restored = false
    /// The mission packs' half of what is done here; nil until packs are joined to the editors.
    @ObservationIgnored weak var packs: PackWorkspace?
    // Each of the open pack's LZ/PZs as last read for its row: read again only when its data is another instance.
    @ObservationIgnored private var packRows: [String: (data: JSONTree, grid: String?, status: DiagramStatus)] = [:]

    public init(
        repository: DiagramRepository, session: DiagramSession, open: OpenDiagrams, analysis: AnalysisService, weather: WeatherService,
        aircraft: AircraftProfiles, defaults: UserDefaults = .standard
    ) {
        self.repository = repository
        self.session = session
        self.open = open
        self.analysis = analysis
        self.weather = weather
        self.aircraft = aircraft
        self.defaults = defaults
        drawing = DrawingMode()
        placement = GraphicPlacement(session: session, aircraft: aircraft, drawing: drawing)
        boundary = BoundaryDrawing(session: session, mode: drawing)
        backstop = BackstopDrawing(session: session, mode: drawing)
        editor = GraphicsEditor(session: session, aircraft: aircraft, placement: placement)
        let kept = defaults.object(forKey: Keys.opacity) as? Int
        slopeOpacity = SlopeOpacity.of(kept ?? SlopeOpacity.defaultPercent)
    }

    // MARK: Lists

    /// Reads the Library again (the app calls it when LZ records change).
    public func reload() async {
        if let list = try? await repository.summaries() { library = list }
        await aircraft.reload()
    }

    /// The open LZ/PZs, in the order they were opened, the one on the map included.
    ///
    /// While a mission pack is open they are the pack's, in the order they were added; the person's own are set aside.
    public var openList: [OpenLz] {
        if let glance = packs?.glance { return packList(glance) }
        let byId = Dictionary(library.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        return open.ids.compactMap { id in
            if let active = session.active, active.id == id {
                return OpenLz(
                    id: id, name: active.name, grid: active.target?.mgrs, status: active.status, sync: byId[id]?.sync,
                    conflictOf: byId[id]?.conflictOf)
            }
            guard let s = byId[id] else { return nil }
            return OpenLz(id: id, name: s.name, grid: s.target?.mgrs, status: s.status, sync: s.sync, conflictOf: s.conflictOf)
        }
    }

    private func packList(_ glance: PackGlance) -> [OpenLz] {
        var rows: [String: (data: JSONTree, grid: String?, status: DiagramStatus)] = [:]
        let list = glance.items.filter { $0.kind == "lz" }.map { item -> OpenLz in
            let id = glance.localId(item)
            let facts = PackRowFacts(glance, item)
            if let active = session.active, active.id == id {
                return OpenLz(
                    id: id, name: active.name, grid: active.target?.mgrs, status: active.status, sync: nil, conflictOf: nil, pack: facts)
            }
            let row: (data: JSONTree, grid: String?, status: DiagramStatus)
            if let known = packRows[id], known.data.isIdentical(to: item.data) {
                row = known
            } else {
                let d = LzPackKind().fromItem(id, item, own: nil)
                row = (item.data, d.target?.mgrs, d.status)
            }
            rows[id] = row
            return OpenLz(id: id, name: item.name, grid: row.grid, status: row.status, sync: nil, conflictOf: nil, pack: facts)
        }
        packRows = rows
        return list
    }

    /// Opens the LZ/PZ that was on the map at the last launch, once, if it is still among the open ones.
    public func restore() async {
        // The person's own wait while a pack is open: this is asked again as it is left.
        guard !restored, packs?.state == nil else { return }
        restored = true
        await reload()
        // The pack open last may have come back meanwhile: the person's own wait until it is left.
        guard packs?.state == nil else {
            restored = false
            return
        }
        // One gone since (deleted elsewhere, another account's) is the list to start from, not a fault to tell of.
        guard session.active == nil, let last = defaults.string(forKey: Keys.last), open.ids.contains(last),
            library.contains(where: { $0.id == last })
        else { return }
        _ = await openLz(last)
    }

    // MARK: Opening and closing

    /// A new LZ/PZ at `at` (the crosshair, or where the map was pressed), opened. Its target is the grid there.
    @discardableResult
    public func newAt(_ at: LatLon?) async -> Diagram? {
        guard let at else {
            error = "Move the map to where the LZ/PZ should be first."
            return nil
        }
        guard let mgrs = MgrsConverter.toMgrs(at.lat, at.lon)?.format() else {
            error = "That is not a position."
            return nil
        }
        if let packs, packs.state != nil {
            if packs.lock != nil {
                error = PackFacts.nothingNew
                return nil
            }
            error = nil
            guard await packs.createLz(DiagramTarget(lat: at.lat, lon: at.lon, mgrs: mgrs)) != nil else { return nil }
            return session.active
        }
        return await run("The LZ/PZ could not be made.") {
            let name = LzNames.next(self.library.map(\.name))
            let made = try await self.repository.create(target: DiagramTarget(lat: at.lat, lon: at.lon, mgrs: mgrs), name: name)
            await self.reload()
            _ = try await self.switchTo(made.id)
            return made
        }
    }

    /// Opens `id` on the map, writing whatever was open first.
    @discardableResult
    public func openLz(_ id: String) async -> Bool {
        if let packs, packs.state != nil {
            guard let ref = PackRef.parse(id) else {
                error = Self.ownInPack
                return false
            }
            if await packs.openItem(ref.item) { return true }
            if error == nil { error = "That LZ/PZ is no longer in the pack." }
            return false
        }
        return await run("That LZ/PZ could not be opened.") { try await self.switchTo(id) } ?? false
    }

    static let ownInPack = "Your own LZ/PZs open in Personal: switch to it from the workspace to open this one."

    /// Puts down and ends whatever is being done on the open one.
    func letGo() {
        placement.end()
        boundary.cancel()
        backstop.cancel()
        editor.deselect()
        heldCorner = nil
        drag = nil
    }

    /// Opens LZ/PZ `id` of the open pack: never among the person's own open ones, nor the one opened again at the next launch.
    func openPacks(_ id: String) async -> Bool {
        if session.activeId == id { return true }
        letGo()
        guard (try? await session.open(id)) == true else { return false }
        afterOpening()
        return true
    }

    /// The person's own, closed as a pack opens (it was written first). Its id, to come back to; nil with none open.
    func setAside() async -> String? {
        guard let id = session.activeId, PackRef.parse(id) == nil else { return nil }
        letGo()
        try? await session.close()
        return id
    }

    /// The pack is left: the one set aside is on the map again, or what a launch into a pack never opened.
    func comeBack(_ id: String?) async {
        packRows = [:]
        guard session.active == nil else { return }
        if let id { _ = await run("That LZ/PZ could not be opened.") { try await self.switchTo(id) } } else { await restore() }
    }

    private func switchTo(_ id: String) async throws -> Bool {
        letGo()
        guard try await session.open(id) else {
            open.remove(id)
            error = "That LZ/PZ is no longer here."
            return false
        }
        open.add(id)
        defaults.set(id, forKey: Keys.last)
        afterOpening()
        return true
    }

    /// What follows an LZ/PZ being on the map: its slope measured, its weather fetched, when it is analysed.
    public func afterOpening() {
        guard let d = session.active else { return }
        if d.status == .analyzed {
            analysis.ensureSlope(d)
            if let t = d.target { weather.ensureFresh(d.id, at: LatLon(lat: t.lat, lon: t.lon)) }
        }
    }

    /// Takes `id` out of the open set (the LZ/PZ stays in the Library); the one on the map closes, and the last still open opens.
    public func close(_ id: String) async {
        if let ref = PackRef.parse(id) {
            await packs?.closeHere(ref.item)
            return
        }
        _ = await run("That LZ/PZ could not be closed.") {
            self.open.remove(id)
            if self.session.activeId == id {
                self.placement.end()
                self.boundary.cancel()
                self.backstop.cancel()
                self.editor.deselect()
                try await self.session.close()
                if let next = self.open.ids.last { _ = try await self.switchTo(next) }
            }
            await self.reload()
            return true
        }
    }

    /// Deletes `id` for good (asked first by the screen); undo cannot bring it back.
    public func delete(_ id: String) async {
        if let ref = PackRef.parse(id) {
            if let why = await packs?.removeItem(ref.item) { error = why }
            return
        }
        _ = await run("That LZ/PZ could not be deleted.") {
            if self.session.activeId == id { try await self.session.close() }
            self.open.remove(id)
            try await self.repository.delete(id)
            if self.session.active == nil, let next = self.open.ids.last { _ = try await self.switchTo(next) }
            await self.reload()
            return true
        }
    }

    /// Names the open LZ/PZ: refused in words when blank, made up, or too long; a name taken becomes `NAME 2` (the web's *Keep both*).
    /// Nil when named, else why not.
    @discardableResult
    public func rename(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let active = session.active else { return "Open an LZ/PZ first." }
        if name.isEmpty { return "Enter a name." }
        if PackRef.parse(active.id) != nil {
            // A pack's is renamed for everyone in it, and takes any name, its own LZ/PZ n included.
            if let why = session.lockedReason { return why }
            if name.unicodeScalars.count > maxName { return "Enter a name of up to \(maxName) characters." }
            session.edit("Rename") { DiagramOps.setName($0, name.uppercased()) }
            Task { try? await session.flush() }
            return nil
        }
        if LzNames.isMadeUp(name) { return LzNames.madeUpRefused }
        if name.unicodeScalars.count > maxName { return "Enter a name of up to \(maxName) characters." }
        let free = LzNames.free(name, library.filter { $0.uuid != active.id }.map(\.name))
        session.edit("Rename") { DiagramOps.setName($0, free) }
        if free != name { notice = "Saved as \(free): \(name) was taken." } else { notice = "Saved as \(free)." }
        Task {
            try? await session.flush(); await reload()
        }
        return nil
    }

    /// Renames an LZ/PZ from the Library: the open one as *Save* names it, another in its record. Nil when named, else why not.
    @discardableResult
    public func renameSaved(_ id: String, _ typed: String) async -> String? {
        if session.activeId == id { return rename(typed) }
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Enter a name." }
        if LzNames.isMadeUp(name) { return LzNames.madeUpRefused }
        if name.unicodeScalars.count > maxName { return "Enter a name of up to \(maxName) characters." }
        let free = LzNames.free(name, library.filter { $0.uuid != id }.map(\.name))
        _ = await run("That LZ/PZ could not be renamed.") {
            try await self.repository.rename(id, to: free)
            await self.reload()
            return true
        }
        return nil
    }

    /// *Duplicate* in the Library: a copy as `NAME 2` under an identity of its own; the open one is written first.
    public func duplicate(_ id: String) async {
        guard let source = library.first(where: { $0.uuid == id }) else { return }
        _ = await run("That LZ/PZ could not be copied.") {
            if self.session.activeId == id { try await self.session.flush() }
            let name = LzNames.free(source.name, self.library.map(\.name))
            _ = try await self.repository.duplicate(id, name: name)
            await self.reload()
            self.notice = "Copied as \(name)."
            return true
        }
    }

    /// Whether the open one is saved as the web's `savedId` says (named and analysed): *Save* shows *Saved*.
    public var activeSaved: Bool {
        guard let d = session.active else { return false }
        if PackRef.parse(d.id) != nil { return true }  // saved to the pack as it changes
        return LzNames.isSaved(name: d.name, status: d.status, conflictOf: library.first { $0.uuid == d.id }?.conflictOf)
    }

    /// Writes the open LZ/PZ now (the app going to the back).
    public func flush() async { try? await session.flush() }

    // MARK: Analysis and the view

    public func analyze() {
        guard let id = session.activeId else { return }
        // Asked of nobody in a read-only pack: what came back would be put back.
        if let why = session.lockedReason {
            error = why
            return
        }
        analysis.analyze(id)
    }

    /// The analysis came back for the open one: its weather and slope follow (the panel calls it when the status goes idle).
    public func analysisSettled() { afterOpening() }

    /// The LZ box: the diagram's own view (`view.showLZOutline`), a quiet change saved with it.
    public func setBoundaryShown(_ shown: Bool) {
        session.setQuietly { d in
            var d = d
            d.view.showLZOutline = shown
            return d
        }
    }

    /// The base map looked at, saved with the diagram quietly.
    public func setMapStyle(_ id: String) {
        session.setQuietly { d in
            var d = d
            d.view.mapStyle = id
            return d
        }
    }

    /// The summary tiles of the open LZ/PZ, once analysed.
    public var summary: LzSummaryTiles? {
        guard let saved = session.active, saved.status == .analyzed else { return nil }
        let legs = legs(of: saved)
        let d = legs.flown(saved)
        let polygon = DiagramGeometry.boundary(d)
        guard !polygon.isEmpty else { return nil }
        let craft = aircraft.active
        let fit = CorePlanning.LzSummary.areaAndCapacity(polygon, craft)
        let measured = analysis.slope(for: d)
        let heading = Doghouses.landingHeading(d.flightData)
        let tile: SlopeTile
        if let measured {
            let byHeading = measured.byHeading?.map {
                CorePlanning.LzSummary.HeadingSlope($0.heading, $0.noseHighMaxDeg, $0.noseLowMaxDeg, $0.crossSlopeMaxDeg)
            }
            let wind = CorePlanning.LzSummary.slopeWindOf(weather.state(of: d.id).snapshot?.observation)
            tile = .measured(
                CorePlanning.LzSummary.slopeCall(measured.stats.maxDeg, byHeading, heading, wind), source: measured.source,
                resolutionM: measured.resolutionM)
        } else if case .unavailable(let words)? = analysis.slopes[d.id] {
            tile = .unavailable(words)
        } else {
            tile = .measuring
        }
        let ground = measured?.profiles.map { p in
            SlopeProfile.Ground(
                stepM: p.stepM, halfLengthM: p.halfLengthM, headingStepDeg: p.headingStepDeg,
                lines: p.lines.map { SlopeProfile.GroundLine(heading: $0.heading, elevationsFt: $0.elevationsFt, lz: $0.lz) })
        }
        let elevation = d.analysis.gridElevation.stringValue.flatMap { $0.isBlank ? nil : $0 }
        return LzSummaryTiles(
            aircraft: craft.designation, capacity: fit.capacity, areaSqFt: fit.areaSqFt, elevation: elevation, slope: tile,
            profile: SlopeProfile.slopeProfileFor(ground, heading), landingLeg: legs.landing?.words)
    }

    /// The routes shown, whose legs into and out of an LZ/PZ stand in for its doghouses (`LzLegs`): the open set's, given by the app.
    @ObservationIgnored public var shownRoutes: () -> [SketchRoute] = { [] }

    public func legs(of diagram: Diagram) -> LzLegs {
        LzLegs.of(diagram.target.map { LatLon(lat: $0.lat, lon: $0.lon) }, shownRoutes())
    }

    /// The LZ/PZ as the routes fly it: what the map, the card and the slope read. Never what is edited or saved.
    public func flown(_ diagram: Diagram) -> Diagram { legs(of: diagram).flown(diagram) }

    // MARK: The map

    /// A tap on the map, with what is under it worked out by the map (`graphic`, `corner`). True when it was taken; false when it was
    /// the frame's (a tap on nothing with nothing held).
    public func tapped(at: LatLon, graphic: GraphicRef?, corner: BoundaryCornerRef?) -> Bool {
        if boundary.draft != nil {
            boundary.add(at)
            return true
        }
        if backstop.draft != nil {
            backstop.add(at)
            return true
        }
        if placement.placing != nil {
            placement.place(at: at)
            return true
        }
        if let graphic {
            heldCorner = nil
            editor.toggle(graphic)
            return true
        }
        if let corner {
            editor.deselect()
            heldCorner = heldCorner == corner ? nil : corner
            return true
        }
        if editor.selected != nil || heldCorner != nil {
            editor.deselect()
            heldCorner = nil
            return true
        }
        return false
    }

    /// A long press on `graphic` (or a PZ marker's tip): holds it and picks it up.
    public func pressed(at: LatLon, graphic: GraphicRef?, tip: Bool) -> Bool {
        guard let graphic else { return false }
        return pressed(at: at, target: tip ? .pzTip(graphic) : .graphic(graphic))
    }

    /// A long press on what the map found under the finger: holds it and picks it up, so the finger moves it until it lifts. False
    /// when there is nothing to pick up there (the map's menu is then the press's).
    public func pressed(at: LatLon, target: PressTarget?) -> Bool {
        guard boundary.draft == nil, backstop.draft == nil, placement.placing == nil else { return false }
        guard let target, let d = session.active, d.canEditGraphics else { return false }
        let mode: DragMode
        let held: GraphicRef
        switch target {
        case .graphic(let ref), .pzTip(let ref):
            guard let saved = DiagramOps.graphic(d, ref.collection, ref.key) else { return false }
            let isTip = if case .pzTip = target { true } else { false }
            guard let start = isTip ? GraphicEdits.pzTip(saved) : GraphicEdits.position(ref.collection, saved) else { return false }
            mode = .graphic(ref, start: start, tip: isTip)
            held = ref
        case .backstopTip(let ref), .backstopArrow(let ref):
            guard let saved = DiagramOps.graphic(d, "backstops", ref.key),
                let arrow = Backstops.arrow(.object(saved), target: Self.targetTree(d))
            else { return false }
            let aiming = if case .backstopTip = target { true } else { false }
            mode = .backstop(ref, saved: saved, arrow: arrow, aiming: aiming)
            held = ref
        case .measure(let part):
            guard Js.truthy(d.analysis.detectedLZ), let line = LzMeasure.line(d.graphics.measurements, d.analysis.detectedLZ) else {
                return false
            }
            mode = .measure(part, line: line)
            held = LzHitTest.measureRef
        }
        heldCorner = nil
        editor.select(held)
        if session.lockedReason != nil { return true }  // held, so its bar answers the press; nothing of it moves
        drag = Drag(mode: mode, finger: at, key: UUID())
        return true
    }

    /// The finger has moved to `at`: the thing held follows, by as far as the finger has travelled on the ground. A backstop's head is
    /// aimed at the finger, and goes back onto the target near it; `pointsTo(place)` is how far a place is from the finger on screen.
    public func dragged(to at: LatLon, pointsTo: ((LatLon) -> Double)? = nil) {
        guard let drag, let d = session.active else { return }
        let travelled = GraphicEdits.metresBetween(drag.finger, at)
        func followed(_ start: LatLon) -> LatLon { GraphicEdits.offset(start, northM: travelled.north, eastM: travelled.east) }
        switch drag.mode {
        case .graphic(let ref, let start, let tip):
            guard let saved = DiagramOps.graphic(d, ref.collection, ref.key) else { return }
            let to = followed(start)
            let patch = tip ? GraphicEdits.setPzTip(saved, to) : GraphicEdits.moveTo(ref.collection, saved, to)
            guard let patch else { return }
            session.edit("Move", coalesce: drag.key) { DiagramOps.patchGraphic($0, ref.collection, saved["id"], .object(patch)) }
        case .backstop(let ref, let saved, let arrow, let aiming):
            let item: JSONObject
            if aiming {
                guard let pointsTo, let aimed = Backstops.aim(arrow, at: at, target: Self.targetTree(d), pointsTo: pointsTo) else { return }
                // A head picked up from the target and put back on it has changed nothing.
                if aimed.tip == nil && arrow.onTarget {
                    item = saved
                } else {
                    var moved = JSONObject([("tail", Self.place(aimed.tail))])
                    if let tip = aimed.tip { moved = moved.setting("tip", Self.place(tip)) }
                    item = saved.setting("arrow", .object(moved))
                }
            } else {
                let moved = Backstops.move(arrow, dLat: at.lat - drag.finger.lat, dLon: at.lon - drag.finger.lon)
                item = saved.setting("arrow", .object(JSONObject([("tail", Self.place(moved.tail)), ("tip", Self.place(moved.tip))])))
            }
            session.edit("Move backstop", coalesce: drag.key) { Self.replacing($0, "backstops", ref.key, .object(item)) }
        case .measure(let part, let line):
            let moved = LzMeasure.moving(line, part, to: followed(LzMeasure.position(line, part)))
            session.edit("Move the LZ measurement", coalesce: drag.key) {
                DiagramOps.setGraphicItems($0, "measurements", LzMeasure.with($0.graphics.measurements, moved))
            }
        }
    }

    public func dragEnded() { drag = nil }
    public var dragging: Bool { drag != nil }

    private enum DragMode {
        case graphic(GraphicRef, start: LatLon, tip: Bool)
        case backstop(GraphicRef, saved: JSONObject, arrow: Backstops.Arrow, aiming: Bool)
        case measure(LzMeasure.Part, line: LzMeasure.Line)
    }

    private struct Drag {
        var mode: DragMode
        var finger: LatLon
        var key: UUID
    }

    /// The diagram's target as the web passes it to the backstops, `[lat, lon]`.
    static func targetTree(_ d: Diagram) -> JSONTree? { d.target.map { .array([.number($0.lat), .number($0.lon)]) } }

    static func place(_ p: LatLon) -> JSONTree { .object(["lat": .number(p.lat), "lon": .number(p.lon)]) }

    /// The diagram with the item `key` of `collection` replaced whole (a merge could not take a field away).
    static func replacing(_ d: Diagram, _ collection: String, _ key: String, _ item: JSONTree) -> Diagram {
        let items = GraphicsEditor.items(d, collection)
        return DiagramOps.setGraphicItems(d, collection, items.map { DiagramOps.idText($0["id"]) == key ? item : $0 })
    }

    /// What the held bar says of a backstop or the measurement line, which the graphics' inspector does not list.
    public enum HeldExtra: Equatable, Sendable {
        case backstop(reading: String?, onTarget: Bool)
        case measure(length: String, width: String)
    }

    public var heldExtra: HeldExtra? {
        guard let ref = editor.selected, let d = session.active else { return nil }
        if ref == LzHitTest.measureRef {
            guard Js.truthy(d.analysis.detectedLZ), let line = LzMeasure.line(d.graphics.measurements, d.analysis.detectedLZ) else {
                return nil
            }
            return .measure(length: "\(line.lengthFt) ft", width: "\(line.widthFt) ft")
        }
        guard ref.collection == "backstops", let saved = DiagramOps.graphic(d, "backstops", ref.key),
            let arrow = Backstops.arrow(.object(saved), target: Self.targetTree(d))
        else { return nil }
        return .backstop(reading: Backstops.reading(arrow)?.text, onTarget: arrow.onTarget)
    }

    /// Deletes the held corner (a boundary keeps three). Nil when gone, else why not.
    @discardableResult
    public func deleteHeldCorner() -> String? {
        guard let corner = heldCorner else { return "No corner is held." }
        if let why = session.lockedReason { return why }
        guard let d = session.active else { return "Open an LZ/PZ first." }
        let points = DiagramGeometry.polygon(corner.drawn ? d.analysis.customLZ : d.analysis.detectedLZ)
        guard points.indices.contains(corner.index) else {
            heldCorner = nil
            return "That corner is no longer there."
        }
        if points.count <= 3 { return "A boundary needs at least 3 corners." }
        let ring = JSONTree.array(
            points.enumerated().filter { $0.offset != corner.index }.map { .array([.number($0.element.lat), .number($0.element.lon)]) })
        let key = corner.drawn ? "customLZ" : "detectedLZ"
        session.edit("Delete boundary corner") { DiagramOps.setAnalysisDraft($0, .object(JSONObject([(key, ring)]))) }
        heldCorner = nil
        if !corner.drawn, let after = session.active { analysis.ensureSlope(after) }
        return nil
    }

    public func releaseCorner() { heldCorner = nil }

    /// Starts a backstop, putting down what was held (its handles and bar would stand over the drawing), or finishes the one drawn.
    public func toggleBackstop() -> String? {
        let starting = backstop.draft == nil
        let why = backstop.toggle()
        if starting, why == nil {
            editor.select(nil)
            heldCorner = nil
        }
        return why
    }

    // MARK: Signing out

    /// Writes and closes what is open and forgets what the device knows of the last account's places.
    public func signedOut() async {
        letGo()
        try? await session.close()
        analysis.clear()
        weather.clear()
        library = []
        restored = false
    }

    private func run<T>(_ fallback: String, _ block: () async throws -> T) async -> T? {
        if busy {
            error = "Still working on the last thing asked. Try again in a moment."
            return nil
        }
        busy = true
        error = nil
        defer { busy = false }
        do { return try await block() } catch {
            self.error = fallback
            return nil
        }
    }

    /// The open LZ/PZ as one history among the others (`UndoAcross`).
    public var undoSource: UndoSource {
        UndoSource(
            undoTop: { [session] in session.undoTop }, redoTop: { [session] in session.redoTop }, undo: { [editor] in editor.undo() },
            redo: { [editor] in editor.redo() })
    }

    private enum Keys {
        static let opacity = "ezpz.slopeOpacity"
        static let last = "ezpz.lastDiagram"
    }
}
