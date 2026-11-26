import CoreGeo
import CoreJS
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
}

/// One open LZ/PZ in the panel's list.
public struct OpenLz: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var grid: String?
    public var status: DiagramStatus
    public var sync: SyncStatus?
    public var conflictOf: String?

    public init(id: String, name: String, grid: String?, status: DiagramStatus, sync: SyncStatus?, conflictOf: String?) {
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
    public var openList: [OpenLz] {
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

    /// Opens the LZ/PZ that was on the map at the last launch, once, if it is still among the open ones.
    public func restore() async {
        guard !restored else { return }
        restored = true
        await reload()
        guard session.active == nil, let last = defaults.string(forKey: Keys.last), open.ids.contains(last) else { return }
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
        await run("That LZ/PZ could not be opened.") { try await self.switchTo(id) } ?? false
    }

    private func switchTo(_ id: String) async throws -> Bool {
        placement.end()
        boundary.cancel()
        editor.deselect()
        heldCorner = nil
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
        _ = await run("That LZ/PZ could not be closed.") {
            self.open.remove(id)
            if self.session.activeId == id {
                self.placement.end()
                self.boundary.cancel()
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

    /// Whether the open one is saved as the web's `savedId` says (named and analysed): *Save* shows *Saved*.
    public var activeSaved: Bool {
        guard let d = session.active else { return false }
        return LzNames.isSaved(name: d.name, status: d.status, conflictOf: library.first { $0.uuid == d.id }?.conflictOf)
    }

    /// Writes the open LZ/PZ now (the app going to the back).
    public func flush() async { try? await session.flush() }

    // MARK: Analysis and the view

    public func analyze() {
        guard let id = session.activeId else { return }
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
        guard let d = session.active, d.status == .analyzed else { return nil }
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
            profile: SlopeProfile.slopeProfileFor(ground, heading))
    }

    // MARK: The map

    /// A tap on the map, with what is under it worked out by the map (`graphic`, `corner`). True when it was taken; false when it was
    /// the frame's (a tap on nothing with nothing held).
    public func tapped(at: LatLon, graphic: GraphicRef?, corner: BoundaryCornerRef?) -> Bool {
        if boundary.draft != nil {
            boundary.add(at)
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

    /// A long press on `graphic` (or a PZ marker's tip): holds it and picks it up, so the finger moves it until it lifts. False when
    /// there is nothing to pick up there (the map's menu is then the press's).
    public func pressed(at: LatLon, graphic: GraphicRef?, tip: Bool) -> Bool {
        guard boundary.draft == nil, placement.placing == nil else { return false }
        guard let graphic, let d = session.active, d.canEditGraphics,
            let saved = DiagramOps.graphic(d, graphic.collection, graphic.key)
        else { return false }
        let start = tip ? GraphicEdits.pzTip(saved) : GraphicEdits.position(graphic.collection, saved)
        guard let start else { return false }
        heldCorner = nil
        editor.select(graphic)
        drag = Drag(ref: graphic, finger: at, start: start, tip: tip, key: UUID())
        return true
    }

    /// The finger has moved to `at`: the thing held follows, by as far as the finger has travelled on the ground.
    public func dragged(to at: LatLon) {
        guard let drag else { return }
        let moved = GraphicEdits.metresBetween(drag.finger, at)
        let to = GraphicEdits.offset(drag.start, northM: moved.north, eastM: moved.east)
        guard let d = session.active, let saved = DiagramOps.graphic(d, drag.ref.collection, drag.ref.key) else { return }
        let patch = drag.tip ? GraphicEdits.setPzTip(saved, to) : GraphicEdits.moveTo(drag.ref.collection, saved, to)
        guard let patch else { return }
        session.edit("Move", coalesce: drag.key) { DiagramOps.patchGraphic($0, drag.ref.collection, saved["id"], .object(patch)) }
    }

    public func dragEnded() { drag = nil }
    public var dragging: Bool { drag != nil }

    private struct Drag {
        var ref: GraphicRef
        var finger: LatLon
        var start: LatLon
        var tip: Bool
        var key: UUID
    }

    /// Deletes the held corner (a boundary keeps three). Nil when gone, else why not.
    @discardableResult
    public func deleteHeldCorner() -> String? {
        guard let corner = heldCorner else { return "No corner is held." }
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

    // MARK: Signing out

    /// Writes and closes what is open and forgets what the device knows of the last account's places.
    public func signedOut() async {
        placement.end()
        boundary.cancel()
        editor.deselect()
        heldCorner = nil
        try? await session.close()
        analysis.clear()
        weather.clear()
        library = []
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

    private enum Keys {
        static let opacity = "ezpz.slopeOpacity"
        static let last = "ezpz.lastDiagram"
    }
}
