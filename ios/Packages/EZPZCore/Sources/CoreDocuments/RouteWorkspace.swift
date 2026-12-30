import CoreFormats
import CoreGeo
import CoreJS
import CoreMap
import CoreModel
import CorePlanning
import CoreSync
import Foundation
import Observation

/// One of the sets of routes open now, for the Routes panel's list.
public struct OpenRouteSet: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var routeCount: Int
    public var isMission: Bool
    public var sync: SyncStatus?
    public var conflictOf: String?

    public init(id: String, name: String, routeCount: Int, isMission: Bool, sync: SyncStatus?, conflictOf: String?) {
        self.id = id
        self.name = name
        self.routeCount = routeCount
        self.isMission = isMission
        self.sync = sync
        self.conflictOf = conflictOf
    }
}

/// What the map menu's *Add route point here* does now.
public enum MapPointAction: Equatable, Sendable {
    /// A turn point at the end of the named route.
    case addTo(String)
    /// No route to add to: a new one starts there.
    case startRoute
    /// Routes to choose between, and none held.
    case chooseRoute
    /// An imported mission is open: its routes are its file's.
    case mission
}

/// The open sets of routes and what can be done to them, held by the Routes panel, the route's plan and the map (Android's
/// `RoutesViewModel`, without the mission packs, which are I8): the sets in the session, the one on the map, its routes and their
/// points, drawing a new route, the plan's values, and the winds and ground fetched for it.
@MainActor
@Observable
public final class RouteWorkspace {
    public let repository: RouteRepository
    public let session: RouteSession
    public let open: OpenRouteSets
    public let selection: RouteSelection
    public let sketching: RouteSketching
    public let planning: RoutePlanning
    @ObservationIgnored let aircraft: AircraftProfiles
    @ObservationIgnored let defaults: UserDefaults

    /// Every saved set, missions included, for the Library and the list.
    public private(set) var library: [RouteSetSummary] = []
    /// Why the last thing asked was not done, in words; the screen shows it and puts it away.
    public var error: String?
    /// What was done, for a toast.
    public var notice: String?
    public private(set) var busy = false
    /// What is being fetched for the held route, and what the last fetch came to.
    public private(set) var fetching: Fetch?
    public var fetchNote: (text: String, failed: Bool)?

    public enum Fetch: Equatable, Sendable { case winds, elevations }

    /// Every local point loaded, for a name typed on a route point to snap onto (the Imports panel's sets).
    @ObservationIgnored public var localNames: () -> LocalPointNames = { LocalPointNames([]) }
    /// Where a new point's id comes from; a test sets its own.
    @ObservationIgnored var newPointId: () -> String = { UUID().uuidString.lowercased() }
    // A set made for a sketch, and the one on the map before it: taken away again if the sketch ends with no route.
    @ObservationIgnored private var madeForSketch: (made: String, before: String?)?
    @ObservationIgnored private var drag: (routeId: String, pointId: String, from: LatLon, key: UUID)?
    @ObservationIgnored private var restored = false

    public init(
        repository: RouteRepository, session: RouteSession, open: OpenRouteSets, planning: RoutePlanning, aircraft: AircraftProfiles,
        drawing: DrawingMode, defaults: UserDefaults = .standard
    ) {
        self.repository = repository
        self.session = session
        self.open = open
        self.planning = planning
        self.aircraft = aircraft
        self.defaults = defaults
        selection = RouteSelection()
        sketching = RouteSketching(session: session, mode: drawing) { [aircraft] in aircraft.active }
    }

    static let missionRoutesAreTheFiles =
        "An AMPS mission's routes are part of its file: they can't be drawn, renamed or removed here. Make a new set to draw a route."
    static let missionPointTypesAreTheFiles = "What kind of point this is is fixed in the mission's file."
    static let twoNamedPoints = "A route needs at least two named points."
    static let chooseARoute = "Tap the route to add the point to first: this set has more than one."
    static let moveTheMapFirst = "Move the map to where the point should go first."

    // MARK: Lists

    public func reload() async {
        if let list = try? await repository.summaries() { library = list }
    }

    /// The sets open now, in the order they were opened, the one on the map included.
    public var openList: [OpenRouteSet] {
        let byId = Dictionary(library.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        return open.ids.compactMap { id in
            if let active = session.active, active.id == id {
                return OpenRouteSet(
                    id: id, name: active.name, routeCount: active.routes.count, isMission: active.mission != nil, sync: byId[id]?.sync,
                    conflictOf: byId[id]?.conflictOf)
            }
            guard let s = byId[id] else { return nil }
            return OpenRouteSet(
                id: id, name: s.name, routeCount: s.routeCount, isMission: s.isMission, sync: s.sync, conflictOf: s.conflictOf)
        }
    }

    /// Opens the set that was on the map at the last launch, once, if it is still among the open ones.
    public func restore() async {
        guard !restored else { return }
        restored = true
        await reload()
        // One gone since (deleted elsewhere, another account's) is the list to start from, not a fault to tell of.
        guard session.active == nil, let last = defaults.string(forKey: Keys.last), open.ids.contains(last),
            library.contains(where: { $0.uuid == last })
        else { return }
        _ = await openSet(last)
    }

    /// Whether the open set still offers *Save*: sketched, not named yet, with a route, not a conflict copy.
    public var canSave: Bool {
        guard let set = session.active, set.mission == nil, !set.routes.isEmpty else { return false }
        return RouteSetNames.isMadeUp(set.name) && library.first { $0.uuid == set.id }?.conflictOf == nil
    }

    var isMission: Bool { session.active?.mission != nil }

    // MARK: Sets

    /// An empty set, on the map. A blank `name` is the next made-up one.
    @discardableResult
    public func newSet(_ name: String = "") async -> String? {
        let title = RouteSetNames.clean(name).isEmpty ? RouteSetNames.next(library.map(\.name)) : RouteSetNames.clean(name)
        return await run("The set could not be made.") { try await self.make(title) }
    }

    private func make(_ title: String) async throws -> String {
        let made = try await repository.create(name: title)
        do {
            guard try await switchTo(made.id) else { throw CancellationError() }
        } catch {
            try? await repository.delete(made.id)
            throw error
        }
        await reload()
        return made.id
    }

    @discardableResult
    public func openSet(_ id: String) async -> Bool {
        if session.activeId == id { return true }
        return await run("The set could not be opened.") { try await self.switchTo(id) } ?? false
    }

    private func switchTo(_ id: String) async throws -> Bool {
        endDrag()
        guard try await session.open(id) else {
            open.remove(id)
            error = "That set is no longer here."
            return false
        }
        sketching.dropDraftNotOn(id)
        if let held = selection.held, session.active?.route(held.routeId) == nil { selection.clear() }
        open.add(id)
        defaults.set(id, forKey: Keys.last)
        return true
    }

    /// Takes `id` out of the open sets (it stays in the Library); the one on the map is written, and the last still open opens.
    public func close(_ id: String) async {
        _ = await run("The set could not be closed.") {
            self.open.remove(id)
            if self.session.activeId == id {
                try await self.closeKeepingNothingNew()
                try await self.openNext()
            }
            await self.reload()
            return true
        }
    }

    /// Deletes `id` for good (asked first by the screen).
    public func delete(_ id: String) async {
        _ = await run("The set could not be deleted.") {
            try await self.deleteNow(id)
            await self.reload()
            return true
        }
    }

    private func deleteNow(_ id: String) async throws {
        let wasOpen = session.activeId == id
        if wasOpen { try await closeKeepingNothingNew() }
        try await repository.delete(id)
        open.remove(id)
        if wasOpen { try await openNext() }
    }

    // A record deleted elsewhere while open is kept under a new id by the save closing makes; that id is not opened as "the one before".
    private func closeKeepingNothingNew() async throws {
        let before = Set(open.ids)
        sketching.dropDraftNotOn(nil)
        selection.clear()
        endDrag()
        defer {
            for id in open.ids where !before.contains(id) { open.remove(id) }
            repository.release()
        }
        try await session.close()
    }

    private func openNext() async throws {
        for id in open.ids.reversed() {
            if (try? await switchTo(id)) == true { return }
            open.remove(id)
        }
    }

    /// Names the open set (the design's *Save*: it is saved already, so what saving adds is the name). A name taken becomes `NAME 2`.
    /// Nil once named, else why not, for the field. With `replacing`, the set that has the name is deleted and this takes it.
    @discardableResult
    public func saveAs(_ typed: String, replacing: String? = nil) async -> String? {
        let title = RouteSetNames.clean(typed)
        if title.isEmpty { return "Give the routes a name." }
        guard let set = session.active else { return "Open a set of routes first." }
        if replacing == set.id { return nil }
        let chosen = replacing != nil ? title : RouteSetNames.free(title, library.filter { $0.uuid != set.id }.map(\.name))
        if RouteSetNames.isMadeUp(chosen) { return RouteSetNames.madeUpRefused }
        if chosen.unicodeScalars.count > maxName { return "Enter a name of up to \(maxName) characters." }
        _ = await run("The routes could not be saved.") {
            if let replacing { try await self.deleteNow(replacing) }
            self.session.edit("Name") {
                var s = $0
                s.name = chosen
                return s
            }
            try await self.session.flush()
            await self.reload()
            self.notice = chosen == title ? "Saved as \(chosen)." : "Saved as \(chosen): \(title) was taken."
            return true
        }
        return nil
    }

    /// Renames `id` (the Library's rename). Nil once done, else why not.
    @discardableResult
    public func renameSet(_ id: String, to typed: String, replacing: String? = nil) async -> String? {
        let title = RouteSetNames.clean(typed)
        if title.isEmpty { return "A set needs a name." }
        let mission = library.first { $0.uuid == id }?.isMission == true
        if !mission && RouteSetNames.isMadeUp(title) { return RouteSetNames.madeUpRefused }
        if replacing == id { return nil }
        _ = await run("The set could not be renamed.") {
            if let replacing { try await self.deleteNow(replacing) }
            if self.session.activeId == id {
                self.session.edit("Rename set") {
                    var s = $0
                    s.name = title
                    return s
                }
                try await self.session.flush()
            } else {
                try await self.repository.rename(id, to: title)
            }
            await self.reload()
            return true
        }
        return nil
    }

    /// Writes the open set now (the app going to the back).
    public func flush() async { try? await session.flush() }

    /// *Duplicate* in the Library: a copy as `NAME 2` (the next free) under an identity of its own, a mission with its file. One open
    /// now is written first, so the copy has what is on the map.
    public func duplicate(_ id: String) async {
        guard let source = library.first(where: { $0.uuid == id }) else { return }
        _ = await run("The set could not be copied.") {
            if self.session.activeId == id { try await self.session.flush() }
            let name = LzNames.free(source.name, self.library.map(\.name))
            _ = try await self.repository.duplicate(id, name: name)
            await self.reload()
            self.notice = "Copied as \(name)."
            return true
        }
    }

    // MARK: Missions

    /// Brings an AMPS mission in as it is (Android's `MissionImporter`): the `.msnx` is kept and synced as the saved document, opened as
    /// a set of routes, and what the person changes is written back into it. The routes' extent, for the map to go to; nil when nothing
    /// was brought in (said in `error`).
    public func importMission(fileName: String, bytes: Data) async -> MissionRoutes.Extent? {
        let mission: Mission
        do {
            mission = try await Task.detached { try MsnxReader.read(bytes) }.value
        } catch {
            fail((error as? FormatError)?.message ?? "That file could not be read as an AMPS mission.")
            return nil
        }
        if !mission.routes.contains(where: { !$0.points.isEmpty }) {
            fail("This mission has no routes with points to bring in.")
            return nil
        }
        let uuid = repositoryId()
        var n = 0
        let prefix = String(uuid.prefix(8))
        let made = MissionRoutes.toMissionSketchRoutes(mission, colors: []) {
            defer { n += 1 }
            return "mission-\(prefix)-\(n)"
        }
        let name = Self.missionName(fileName)
        let opened = await run("The mission could not be kept.") {
            let set = try await self.repository.createMission(
                RouteSet(id: uuid, name: name, routes: made), fileName: fileName, bytes: bytes)
            _ = try await self.switchTo(set.id)
            await self.reload()
            return true
        }
        if opened == true { notice = "Brought in \(name): \(RouteWords.count(made.count, "route"))." }
        return opened == true ? MissionRoutes.extentOf(made) : nil
    }

    /// The set's name from its file's: without `.msnx`, in capitals, at most 80 characters.
    /// Brings in the routes of a Garmin flight plan or a GPX as a new set of sketched routes, named `name`, and opens it. The routes'
    /// extent, for the map to go to; nil when nothing was brought in.
    public func importRoutes(_ file: RouteFiles.RouteFile, name: String) async -> MissionRoutes.Extent? {
        guard !file.routes.isEmpty else {
            fail(RouteFiles.noRoute)
            return nil
        }
        let clean = RouteSetNames.clean(name)
        let setName = LzNames.free(clean.isEmpty ? RouteSetNames.clean(file.name) : clean, library.map(\.name))
        let opened = await run("The routes could not be kept.") {
            let set = try await self.repository.create(name: setName, routes: file.routes)
            _ = try await self.switchTo(set.id)
            await self.reload()
            return true
        }
        guard opened == true else { return nil }
        notice = "Brought in \(setName): \(RouteWords.count(file.routes.count, "route"))."
        return MissionRoutes.extentOf(file.routes)
    }

    static func missionName(_ fileName: String) -> String {
        var base = fileName
        if base.lowercased().hasSuffix(".msnx") { base = String(base.dropLast(5)) }
        let name = String(Js.trim(base).uppercased().prefix(80)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "IMPORTED MISSION" : name
    }

    @ObservationIgnored var repositoryId: () -> String = { UUID().uuidString.lowercased() }

    // MARK: Exports

    /// The AMPS mission an export is built on (the app's bundled copy of the web's).
    @ObservationIgnored public var missionTemplate: () -> Data? = { nil }

    /// The open set for AMPS: a mission's own file (its saved changes in it), or the routes built on the template. Nil when refused
    /// (said in `error`).
    public func exportSet() async -> ExportFile? {
        guard let set = session.active else { return nil }
        if let link = set.mission {
            try? await session.flush()
            guard let bytes = try? await repository.missionFile(session.activeId ?? set.id) else {
                fail("This mission's file is not on this device.")
                return nil
            }
            var stem = link.fileName
            if stem.lowercased().hasSuffix(".msnx") { stem = String(stem.dropLast(5)) }
            return ExportFile(fileName: ExportNames.stem(stem, fallback: "MISSION") + "_edited.msnx", bytes: bytes)
        }
        return export(set.routes)
    }

    /// One route for AMPS, built on the template.
    public func exportRoute(_ routeId: String) -> ExportFile? {
        guard let route = session.active?.route(routeId) else { return nil }
        return export([route])
    }

    private func export(_ routes: [SketchRoute]) -> ExportFile? {
        switch RouteExport.build(routes, template: missionTemplate()) {
        case .success(let file): return file
        case .failure(let refusal):
            fail(refusal.message)
            return nil
        }
    }

    /// A route as a GPX or a Garmin flight plan, every point of it (shaping points too, so the path is the one flown).
    public func shareRoute(_ routeId: String, _ format: HandoffFormat, now: Date = Date()) -> ExportFile? {
        guard let route = session.active?.route(routeId) else { return nil }
        if route.points.count < 2 {
            fail("\(route.name) needs at least two points to share.")
            return nil
        }
        switch format {
        case .gpx: return ExportFile(fileName: RouteHandoff.fileName(route, extension: "gpx"), bytes: Data(RouteHandoff.gpx(route).utf8))
        case .fpl:
            return ExportFile(fileName: RouteHandoff.fileName(route, extension: "fpl"), bytes: Data(RouteHandoff.fpl(route, now: now).utf8))
        }
    }

    /// Every route of the open set with two points or more as one GPX, named for the set.
    public func shareSet() -> ExportFile? {
        guard let set = session.active else { return nil }
        if RouteHandoff.exportableRoutes(set.routes).isEmpty {
            fail("No route in this set has two points to share.")
            return nil
        }
        return ExportFile(fileName: RouteHandoff.setFileName(set.name), bytes: Data(RouteHandoff.setGpx(set.routes).utf8))
    }

    /// The set as ForeFlight is to have it: a GPX file for each route of two points or more, in the set's order (the web's
    /// `buildSetRouteGpxFiles`). ForeFlight joins the routes of one GPX into one flight plan, with a straight line from each route's end
    /// to the next one's start (the owner, 2026-12-06), so a route reaches it as itself only in a file of its own. Names that clash are
    /// numbered, so no file is written over another.
    public func shareSetEach() -> [ExportFile] {
        guard let set = session.active else { return [] }
        var taken = Set<String>()
        return RouteHandoff.exportableRoutes(set.routes).map { route in
            let file = RouteHandoff.fileName(route, extension: "gpx")
            let stem = (file as NSString).deletingPathExtension
            var name = file
            var n = 2
            while taken.contains(name.lowercased()) {
                name = "\(stem) \(n).gpx"
                n += 1
            }
            taken.insert(name.lowercased())
            return ExportFile(fileName: name, bytes: Data(RouteHandoff.gpx(route).utf8))
        }
    }

    /// ForeFlight's own link for a route (`foreflightmobile://maps/search?q=…`), which opens it in ForeFlight's map.
    public func foreFlightLink(_ routeId: String) -> URL? {
        guard let route = session.active?.route(routeId), route.points.count >= 2 else { return nil }
        return URL(string: RouteHandoff.foreFlightUrl(route))
    }

    /// A route of an open set, for whoever asks from outside the app's screens (a shortcut).
    public struct OpenRoute: Equatable, Sendable, Identifiable {
        /// Its set's id and its own: a route's id is unique within its set.
        public let id: String
        public let name: String
        public let set: String
        public let link: URL
        /// Its GPX, for a device without ForeFlight.
        public let file: ExportFile
    }

    /// Every route of the open sets that ForeFlight can take (two points at least), as they are now.
    public func openRoutes() async -> [OpenRoute] {
        var out: [OpenRoute] = []
        for id in open.ids {
            let set = session.active?.id == id ? session.active : try? await repository.read(id)
            guard let set else { continue }
            for route in set.routes where route.points.count >= 2 {
                guard let link = URL(string: RouteHandoff.foreFlightUrl(route)) else { continue }
                out.append(
                    OpenRoute(
                        id: "\(id)/\(route.id)", name: route.name, set: set.name, link: link,
                        file: ExportFile(
                            fileName: RouteHandoff.fileName(route, extension: "gpx"), bytes: Data(RouteHandoff.gpx(route).utf8))))
            }
        }
        return out
    }

    // MARK: Routes

    /// Works on `routeId`: the map draws it heavier. Choosing the one held puts it down.
    public func selectRoute(_ routeId: String) {
        guard session.active?.route(routeId) != nil else { return }
        if selection.held?.routeId == routeId { selection.clear() } else { selection.select(routeId) }
    }

    public func toggleVisible(_ routeId: String) {
        session.edit("Show or hide route") { set in
            set.mapRoute(routeId) {
                var r = $0
                r.visible.toggle()
                return r
            }
        }
    }

    public func renameRoute(_ routeId: String, _ name: String) {
        if isMission { return fail(Self.missionRoutesAreTheFiles) }
        let title = Js.trim(name).uppercased()
        if title.isEmpty { return fail("A route needs a name.") }
        session.edit("Rename route") { set in
            set.mapRoute(routeId) {
                var r = $0
                r.name = title
                return r
            }
        }
    }

    public func deleteRoute(_ routeId: String) {
        if isMission { return fail(Self.missionRoutesAreTheFiles) }
        if selection.held?.routeId == routeId { selection.clear() }
        session.edit("Delete route") { $0.without(routeId) }
    }

    // MARK: Winds and ground

    public func fetchWinds() { fetch(.winds) }
    public func fetchElevations() { fetch(.elevations) }

    private func fetch(_ kind: Fetch) {
        guard let set = session.active, let routeId = selection.held?.routeId, set.route(routeId) != nil, fetching == nil else { return }
        fetching = kind
        fetchNote = nil
        Task {
            let outcome =
                kind == .winds
                ? await planning.fetchWinds(setId: set.id, routeId: routeId)
                : await planning.fetchElevations(setId: set.id, routeId: routeId)
            switch outcome {
            case .done(let text): fetchNote = (text, false)
            case .failed(let text): fetchNote = (text, true)
            }
            fetching = nil
        }
    }

    // MARK: The plan and the points

    /// Applies what was typed in the route-wide plan: only what differs from `before`. Nil when applied (or nothing changed), else why
    /// not, for the field. Edits under one `coalesce` key in a row are one undo step.
    public func applyPlan(_ routeId: String, typed: PlanDraft, before: PlanDraft, coalesce: AnyHashable? = nil) -> String? {
        guard session.active?.route(routeId) != nil else { return "That route is no longer here." }
        switch typed.check(before: before) {
        case .refused(let message): return message
        case .valid(let patch):
            if patch != PlanPatch() {
                session.edit("Change plan", coalesce: coalesce) { set in set.mapRoute(routeId) { SketchOps.withPlan($0, patch) } }
            }
            return nil
        }
    }

    /// Applies what was typed for one point: only what changed from `before`, in one undo step.
    public func applyPoint(
        _ routeId: String, _ pointId: String, typed: PointDraft, before: PointDraft, first: Bool, coalesce: AnyHashable? = nil
    ) -> String? {
        guard session.active?.route(routeId) != nil else { return "That route is no longer here." }
        switch typed.check(before: before, first: first) {
        case .refused(let message): return message
        case .valid(let valid):
            if !valid.isEmpty {
                session.edit("Change point", coalesce: coalesce) { set in
                    set.mapRoute(routeId) { route in
                        var next = route
                        let p = valid.patch
                        if p.altitude != nil || p.airspeed != nil || p.wind != nil { next = SketchOps.withOverride(next, pointId, p) }
                        if let clock = valid.clock { next = SketchOps.withClock(next, pointId, clock) }
                        return next
                    }
                }
            }
            return nil
        }
    }

    /// Holds `pointId` of the held route, or puts it down when it is held already.
    public func selectPoint(_ pointId: String) {
        guard let held = selection.held else { return }
        selection.holdPoint(held.pointId == pointId ? nil : pointId)
    }

    /// The local point `typed` would name, for the field to say so before it is saved.
    public func localPointNamed(_ typed: String) -> LocalPointMatch? {
        let m = localNames().match(typed)
        return m.at == nil ? nil : m
    }

    /// Renames a point in capitals. A local point's name puts the point on it, with its charted elevation, as the web does.
    public func renamePoint(_ routeId: String, _ pointId: String, _ name: String) {
        let match = localNames().match(name)
        session.edit("Rename point") { set in
            set.mapRoute(routeId) {
                SketchOps.rename(
                    $0, pointId, match.name, snapTo: match.at.map { (lat: $0.lat, lon: $0.lon) }, chartElevationFt: match.chartElevationFt)
            }
        }
    }

    /// Makes a point of the held route what `role` says, by the plan's rules (`SketchOps.designate`). Nil once done (or it is that
    /// already), else why not.
    @discardableResult
    public func setPointRole(_ routeId: String, _ pointId: String, _ role: PointRole) -> String? {
        if isMission { return Self.missionPointTypesAreTheFiles }
        guard let route = session.active?.route(routeId),
            let point = route.points.first(where: { $0.id?.utf16.elementsEqual(pointId.utf16) == true })
        else { return nil }
        if PointRoles.roleOf(kind: point.kind, ptType: point.ptType, name: point.name) == role { return nil }
        let spec =
            role == .shaping
            ? PointSpec(RoutePoint.kindShaping)
            : PointSpec(RoutePoint.kindAmps, ptType: role.ptType, name: PointRoles.nameFor(role, point.name))
        if SketchOps.designate(route, pointId, spec) == route { return role == .shaping ? Self.twoNamedPoints : nil }
        session.edit(role == .shaping ? "Make shaping point" : "Change point type") { set in
            set.mapRoute(routeId) { SketchOps.designate($0, pointId, spec) }
        }
        return nil
    }

    /// Moves a point `northFt` north and `eastFt` east, as a drag would.
    public func nudgePoint(_ routeId: String, _ pointId: String, northFt: Double, eastFt: Double) {
        movePoint(routeId, pointId) { GraphicEdits.offset($0, northM: northFt / Units.metersToFeet, eastM: eastFt / Units.metersToFeet) }
    }

    /// Puts a point at the crosshair.
    public func pointToCrosshair(_ routeId: String, _ pointId: String, at: LatLon?) {
        guard let at else { return fail(Self.moveTheMapFirst) }
        error = nil
        movePoint(routeId, pointId) { _ in at }
    }

    /// Puts a point at a grid or coordinate typed. Nil when moved, else the words for the field.
    public func pointToText(_ routeId: String, _ pointId: String, _ text: String) -> String? {
        switch PlaceSearch.resolve(text) {
        case .found(let at, _):
            movePoint(routeId, pointId) { _ in at }
            return nil
        case .notUnderstood(let message): return message
        }
    }

    private func movePoint(_ routeId: String, _ pointId: String, _ to: @escaping (LatLon) -> LatLon) {
        guard let route = session.active?.route(routeId),
            route.points.contains(where: { $0.id?.utf16.elementsEqual(pointId.utf16) == true })
        else { return }
        session.edit("Move point") { $0.withPointMoved(routeId, pointId, to) }
    }

    /// A point that only bends the line, at the crosshair, in the leg it is nearest, held so it can be moved into place. In a mission it
    /// is a named point (`.NEWPT`) that splits the leg: the file has no shaping point to give.
    public func addShapingPoint(_ routeId: String, at: LatLon?) {
        guard let at else { return fail(Self.moveTheMapFirst) }
        guard let route = session.active?.route(routeId) else { return }
        let id = newPointId()
        if isMission {
            if SketchOps.insertMissionPoint(route, at.lat, at.lon, newPointId: { id }) == route {
                return fail("A route needs two points before another can be put on it.")
            }
            error = nil
            session.edit("Add point") { set in set.mapRoute(routeId) { SketchOps.insertMissionPoint($0, at.lat, at.lon) { id } } }
        } else {
            if SketchOps.insertShaping(route, at.lat, at.lon, newPointId: { id }) == route {
                return fail("A route needs two points before the line can be bent.")
            }
            error = nil
            session.edit("Add shaping point") { set in set.mapRoute(routeId) { SketchOps.insertShaping($0, at.lat, at.lon) { id } } }
        }
        selection.holdPoint(id)
    }

    /// Takes back the set's last edit. A route moved to another set is taken back out of it too: one step in both.
    public func undo() {
        let link = session.undoTop?.link
        _ = session.undoLast()
        if let link, let move = moves[link] { writeMove(move, back: true) }
        dropStaleSelection()
    }

    public func redo() {
        let link = session.redoTop?.link
        _ = session.redoLast()
        if let link, let move = moves[link] { writeMove(move, back: false) }
        dropStaleSelection()
    }

    /// The set on the map as one history among the others (`UndoAcross`).
    public var undoSource: UndoSource {
        UndoSource(
            undoTop: { [session] in session.undoTop }, redoTop: { [session] in session.redoTop }, undo: { [weak self] in self?.undo() },
            redo: { [weak self] in self?.redo() })
    }

    // MARK: Moving and combining

    /// Where a route of the set on the map can go: a set of sketched routes open now, or a new one by name (the web's
    /// `moveRouteToSet`).
    public enum MoveDestination: Hashable, Sendable {
        case set(String)
        case newSet(String)
    }

    /// The other open sets a route can be moved to: sets of sketched routes, never a mission (its routes are its file's).
    public var moveDestinations: [OpenRouteSet] { openList.filter { $0.id != session.activeId && !$0.isMission } }

    /// The route moved, and the set it went to, by the link its step carries.
    @ObservationIgnored private var moves: [String: (route: SketchRoute, to: String)] = [:]
    @ObservationIgnored private var moveWrites: Task<Void, Never>?

    /// Files `routeId` of the set on the map under another set: one step to undo, in both. The route goes out of sight with this set's
    /// map; the toast says where. A route whose id the other set has already takes a new one.
    public func moveRoute(_ routeId: String, to destination: MoveDestination) async {
        guard let from = session.active else { return fail("Open a set of routes first.") }
        if from.mission != nil { return fail(Self.missionRoutesAreTheFiles) }
        guard let route = from.route(routeId) else { return fail("That route is no longer here.") }
        if case .newSet(let typed) = destination, RouteSetNames.clean(typed).isEmpty { return fail("Give the new set a name.") }
        _ = await run("The route could not be moved.") {
            var to: RouteSet
            switch destination {
            case .set(let id):
                guard self.moveDestinations.contains(where: { $0.id == id }), let stored = try await self.repository.read(id),
                    stored.mission == nil
                else {
                    self.error = "That set can't take a route now."
                    return false
                }
                to = stored
            case .newSet(let typed):
                let title = RouteSetNames.free(RouteSetNames.clean(typed), self.library.map(\.name))
                to = try await self.repository.create(name: title)
                self.open.add(to.id)
            }
            var moved = route
            if to.routes.contains(where: { $0.id == moved.id }) { moved.id = self.sketching.routeId() }
            to.routes.append(moved)
            _ = try await self.repository.save(to)
            let link = UUID().uuidString
            self.moves[link] = (moved, to.id)
            if self.selection.held?.routeId == routeId { self.selection.clear() }
            self.session.edit("Move route", link: link) { $0.without(routeId) }
            await self.reload()
            self.notice = "Moved \(route.name) to \(to.name)."
            return true
        }
    }

    // A move taken back takes the route out of the set it went to; made again, puts it back. One write after another, in order.
    private func writeMove(_ move: (route: SketchRoute, to: String), back: Bool) {
        let previous = moveWrites
        moveWrites = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                guard var to = try await self.repository.read(move.to), to.mission == nil else { return }
                let there = to.routes.contains { $0.id == move.route.id }
                if back, there {
                    to = to.without(move.route.id)
                } else if !back, !there {
                    to.routes.append(move.route)
                } else {
                    return
                }
                _ = try await self.repository.save(to)
                await self.reload()
            } catch {
                self.error =
                    back
                    ? "\(move.route.name) could not be taken back out of the set it was moved to."
                    : "\(move.route.name) could not be moved again."
            }
        }
    }

    /// Waits for the other sets' writes a move's undo or redo made (a test, or the app going to the back).
    public func settleMoves() async { await moveWrites?.value }

    /// Why `secondId` cannot be added to the end of `firstId`, or nil.
    public func whyNotCombined(_ firstId: String, _ secondId: String) -> String? {
        if isMission { return Self.missionRoutesAreTheFiles }
        return RouteSetOps.whyNot(session.active?.route(firstId), session.active?.route(secondId))
    }

    /// Adds `secondId` to the end of `firstId` (the web's `combineRoutes`): one route, `firstId`'s, and one step to undo.
    public func combineRoutes(_ firstId: String, _ secondId: String) {
        if let why = whyNotCombined(firstId, secondId) { return fail(why) }
        guard let first = session.active?.route(firstId), let second = session.active?.route(secondId) else { return }
        let newId = newPointId
        let one = RouteSetOps.combine(first, second, newPointId: newId)
        session.edit("Combine routes") { set in set.without(secondId).mapRoute(firstId) { _ in one } }
        error = nil
        selection.select(firstId)
        notice = "Added \(second.name) to the end of \(first.name)."
    }

    private func dropStaleSelection() {
        guard let held = selection.held else { return }
        if session.active?.route(held.routeId) == nil { selection.clear() }
    }

    // MARK: Drawing

    /// *Sketch a route*: into the set on the map when it is a set of sketched routes, otherwise into a new one, called by the next
    /// made-up name until it is saved. Refused in words, before any set is made, while something else has the map's taps.
    public func startSketch(first: LatLon? = nil) async {
        if let set = session.active, set.mission == nil {
            let refused = sketching.start()
            if refused == nil, let first { sketching.addPoint(first) }
            return fail(refused)
        }
        if let refused = sketching.refusal() { return fail(refused) }
        let before = session.activeId
        guard let made = await run("The routes could not be made.", { try await self.make(RouteSetNames.next(self.library.map(\.name))) })
        else { return }
        if let refused = sketching.start() {
            fail(refused)
            await abandon(made, before)
            return
        }
        madeForSketch = (made, before)
        if let first { sketching.addPoint(first) }
    }

    /// Puts a point down at the crosshair while drawing.
    public func addAtCrosshair(_ at: LatLon?) {
        guard let at else { return fail(Self.moveTheMapFirst) }
        if sketching.addPoint(at) { error = nil } else { fail("That point could not be added.") }
    }

    public func undoPoint() {
        error = nil
        sketching.removeLastPoint()
    }

    /// Makes the drawn line a route of the open set and holds it.
    public func finishDrawing(name: String = "") {
        switch sketching.finish(name: name) {
        case .done(let routeId):
            madeForSketch = nil
            error = nil
            selection.select(routeId)
        case .refused(let reason): fail(reason)
        }
    }

    /// Stops drawing. A set made for this sketch that still has no route goes again, and the set before it comes back.
    public func cancelDrawing() async {
        error = nil
        sketching.cancel()
        if let m = madeForSketch {
            madeForSketch = nil
            await abandon(m.made, m.before)
        }
    }

    // Takes away `made` if it is still empty and still called by its made-up name; the set on the map before it comes back.
    private func abandon(_ made: String, _ before: String?) async {
        let onMap = session.activeId == made ? session.active : nil
        var stored: RouteSet?
        if onMap == nil { stored = (try? await repository.open(made)) ?? nil }
        guard let set = onMap ?? stored, set.routes.isEmpty, set.unreadable.isEmpty,
            RouteSetNames.isMadeUp(set.name)
        else { return }
        do {
            if onMap != nil { try await closeKeepingNothingNew() }
            try await repository.delete(made)
            open.remove(made)
            if onMap != nil, session.active == nil {
                var back = false
                if let before { back = (try? await switchTo(before)) ?? false }
                if !back { try await openNext() }
            }
            await reload()
        } catch {
            self.error = "The empty set could not be taken away."
        }
    }

    // MARK: The map

    /// What *Add route point here* would do now.
    public func pointAction() -> MapPointAction {
        guard let set = session.active else { return .startRoute }
        if set.mission != nil { return .mission }
        if let route = selection.held.flatMap({ set.route($0.routeId) }) ?? (set.routes.count == 1 ? set.routes.first : nil) {
            return .addTo(route.name)
        }
        return set.routes.isEmpty ? .startRoute : .chooseRoute
    }

    /// *Add route point here*: a turn point at the end of the route worked on, held; with none to add to, a new route starts there.
    public func addPointAt(_ at: LatLon) async {
        switch pointAction() {
        case .addTo(let name):
            guard let set = session.active,
                let route = selection.held.flatMap({ set.route($0.routeId) }) ?? (set.routes.count == 1 ? set.routes.first : nil)
            else { return }
            let id = newPointId()
            error = nil
            session.edit("Add point") { s in
                s.mapRoute(route.id) { SketchOps.appendAmps($0, at.lat, at.lon, name: ".CP", ptType: "turn") { id } }
            }
            selection.select(route.id, pointId: id)
            notice = "Added a point to the end of \(name)."
        case .startRoute: await startSketch(first: at)
        case .chooseRoute: fail(Self.chooseARoute)
        case .mission: fail(Self.missionRoutesAreTheFiles)
        }
    }

    /// The route a local point would be added to (the one held, else the set's only one), by name; nil when there is none to choose or
    /// it is a mission's.
    public var routeForLocalPoint: (id: String, name: String)? {
        guard let set = session.active, set.mission == nil,
            let route = selection.held.flatMap({ set.route($0.routeId) }) ?? (set.routes.count == 1 ? set.routes.first : nil)
        else { return nil }
        return (route.id, route.name)
    }

    /// The held route point a local point would be put onto, by its route's and its own name.
    public var pointForLocalPoint: (routeId: String, pointId: String, label: String)? {
        guard let held = selection.held, let pointId = held.pointId, let route = session.active?.route(held.routeId),
            let point = route.points.first(where: { $0.id?.utf16.elementsEqual(pointId.utf16) == true }),
            point.kind?.utf16.elementsEqual(RoutePoint.kindAmps.utf16) == true
        else { return nil }
        return (route.id, pointId, "\(route.name): \(point.name ?? "point")")
    }

    /// *Add to <route>*: the local point appended as a named turn point with its charted elevation, held; one undo step.
    public func addLocalPoint(_ point: SetPoint) {
        guard let target = routeForLocalPoint else { return }
        let id = newPointId()
        session.edit("Add local point") { s in
            s.mapRoute(target.id) {
                SketchOps.appendAmps($0, point.lat, point.lon, name: point.name, ptType: "turn", chartElevationFt: point.elevationFt) { id }
            }
        }
        selection.select(target.id, pointId: id)
        notice = "Added \(point.name) to the end of \(target.name)."
    }

    /// *Use for <route>: <point>*: the held route point put onto the local point, its name and elevation too, as typing its name does.
    public func useLocalPoint(_ point: SetPoint) {
        guard let target = pointForLocalPoint else { return }
        session.edit("Put point on local point") { set in
            set.mapRoute(target.routeId) {
                SketchOps.rename(
                    $0, target.pointId, point.name, snapTo: (lat: point.lat, lon: point.lon), chartElevationFt: point.elevationFt)
            }
        }
    }

    /// A tap on the map, after the LZ/PZ has had its turn: a point while drawing, else a route or its point held (`hit`), else what is
    /// held put down. True when the tap was the routes' (it did something), false when it is the frame's.
    public func tapped(at: LatLon, hit: RouteHit?) -> Bool {
        if sketching.draft != nil { return sketching.addPoint(at) }
        if let hit {
            selection.select(hit.routeId, pointId: hit.pointId)
            return true
        }
        guard let held = selection.held else { return false }
        if held.pointId != nil {
            selection.releasePoint()
            return true
        }
        return false
    }

    /// A long press on a point of a route: it is held and picked up. False when there is nothing to pick up.
    public func pressed(at: LatLon, hit: RouteHit?) -> Bool {
        guard sketching.draft == nil, let hit, let pointId = hit.pointId,
            let point = session.active?.route(hit.routeId)?.points.first(where: { $0.id?.utf16.elementsEqual(pointId.utf16) == true })
        else { return false }
        selection.select(hit.routeId, pointId: pointId)
        drag = (hit.routeId, pointId, LatLon(lat: point.lat, lon: point.lon), UUID())
        return true
    }

    /// The finger moved past the slop: the point is where it now is, one undo step for the whole drag. It forgets the ground fetched for
    /// the place it left, so a drag back to the start is still a step (the screen moves nothing under the slop).
    public func dragged(to at: LatLon) {
        guard let d = drag else { return }
        session.edit("Move point", coalesce: d.key) { $0.withPointMoved(d.routeId, d.pointId) { _ in at } }
    }

    public func dragEnded() { drag = nil }
    public var dragging: Bool { drag != nil }
    private func endDrag() { drag = nil }

    /// What the map draws for the open set.
    /// A doghouse on each leg of the set's routes shown, from each route's plan.
    public var doghouses: [RouteDoghouses.Doghouse] { RouteDoghouses.of(session.active?.routes ?? []) }

    public var scene: RouteScene {
        RouteScene.of(
            session.active, selectedRouteId: selection.held?.routeId, selectedPointId: selection.held?.pointId,
            draft: sketching.draft.map { $0.points.map { LatLon(lat: $0.lat, lon: $0.lon) } } ?? [])
    }

    /// At sign-out: the open set written and closed, nothing held.
    public func signedOut() async {
        sketching.cancel()
        selection.clear()
        endDrag()
        try? await session.close()
        await moveWrites?.value
        moves = [:]
        repository.release()
        library = []
        restored = false
    }

    private func fail(_ message: String?) { error = message }

    private func run<T>(_ fallback: String, _ block: () async throws -> T) async -> T? {
        if busy {
            error = "Still working on the last thing asked. Try again in a moment."
            return nil
        }
        busy = true
        error = nil
        defer { busy = false }
        do { return try await block() } catch {
            if self.error == nil { self.error = fallback }
            return nil
        }
    }

    private enum Keys {
        static let last = "ezpz.lastRouteSet"
    }
}

/// Counts in words, as the panels say them.
enum RouteWords {
    static func count(_ n: Int, _ one: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(one)s" }
}
