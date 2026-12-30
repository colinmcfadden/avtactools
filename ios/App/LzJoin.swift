import CoreDocuments
import CoreJS
import CoreMap
import CoreModel
import CoreNetwork
import CoreSync
import FeatureMap
import Foundation

/// The LZ/PZ workspace joined to the app: its stores on the device, the map's taps and presses, and the scene the map draws.

/// The open LZ/PZs' ids, kept in a plain preference (they name no place).
final class DefaultsIdList: IdListStore {
    private let key: String
    init(_ key: String) { self.key = key }
    func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    func save(_ ids: [String]) { UserDefaults.standard.set(ids, forKey: key) }
}

/// The mission aircraft, by slug (as the web keeps it in `localStorage`).
final class DefaultsAircraftChoice: AircraftChoiceStore {
    func slug() -> String? { UserDefaults.standard.string(forKey: "ezpz.missionAircraft") }
    func choose(_ slug: String) { UserDefaults.standard.set(slug, forKey: "ezpz.missionAircraft") }
}

/// The admin's airframes, kept in a file in Application Support so they are there with no signal (Android's `FileMasterProfileStore`).
final class FileMasterProfiles: MasterProfileStore {
    private let url: URL?
    init() {
        url = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "aircraft-master.json")
    }

    func read() -> [AircraftProfile] {
        guard let url, let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8),
            let tree = try? JSONTree.parse(text),
            let list = try? ModelJSON(ignoreUnknownKeys: true).decodeList(AircraftProfile.self, from: tree)
        else { return [] }
        return list
    }

    func write(_ profiles: [AircraftProfile]) throws {
        guard let url else { return }
        let tree = JSONTree.array(profiles.map { ModelJSON().encode($0) })
        try Data(tree.serialized.utf8).write(to: url, options: .atomic)
    }
}

/// The last weather for each LZ/PZ, kept in a file so a launch with no signal shows the last report with its age (Android's
/// `WeatherFileCache`): written whole, kept out of backups, and removed when there is nothing to keep (a sign-out), so where a landing
/// zone is does not stay on the device for the next person. An unreadable file is no weather.
final class WeatherFileCache: WeatherCache, Sendable {
    private let url: URL?
    init() {
        url = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "weather.json")
    }

    func load() -> [String: WeatherSnapshot] {
        guard let url, let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { return [:] }
        return WeatherCodec.decode(text)
    }

    func save(_ snapshots: [String: WeatherSnapshot]) {
        guard var url else { return }
        if snapshots.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        do {
            try Data(WeatherCodec.encode(snapshots).utf8).write(
                to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        } catch {
            // A file that cannot be written costs the next launch its weather, never this one.
        }
    }
}

/// A sync asked for by the documents (a save, a delete), run by the services when they may.
struct ServicesSync: SyncRequests {
    let ask: @Sendable () -> Void
    func requestSync() { ask() }
}

/// What the map asks of the open LZ/PZ and the open set of routes, in Android's order (`HomeViewModel.mapTapped`): a boundary's corner, a
/// backstop's point or a tool's graphic while one is drawn; a route's point while one is drawn; a planning graphic; a threat; a route or its point;
/// a corner of the boundary; else what is held is put down, and a tap with nothing to put down is the frame's. A press picks up a
/// graphic, a backstop's arrow or the measurement line, else a threat, else a route's point; Apple Pencil draws a boundary's corners and a backstop's line.
@MainActor
final class MapHandler: MapInteraction {
    let lz: LzWorkspace
    let routes: RouteWorkspace
    let points: PointsWorkspace
    let measures: MeasuresWorkspace
    let threats: ThreatsWorkspace
    let map: MapStore
    private var draggingRoute = false
    /// Where the finger is while it moves something, for the others in a mission pack; nil as it lifts.
    var pointing: ((LatLon?) -> Void)?

    init(
        lz: LzWorkspace, routes: RouteWorkspace, points: PointsWorkspace, measures: MeasuresWorkspace, threats: ThreatsWorkspace,
        map: MapStore
    ) {
        self.lz = lz
        self.routes = routes
        self.points = points
        self.measures = measures
        self.threats = threats
        self.map = map
    }

    /// A finger's reach on the screen, as a planning graphic is hit.
    private let reach = 24.0

    func mapTapped(_ tap: MapTap) -> Bool {
        if lzTakesTaps { return lz.tapped(at: tap.at, graphic: nil, corner: nil) }
        if routes.sketching.draft != nil { return routes.tapped(at: tap.at, hit: nil) }
        if measures.draft != nil { return measures.add(tap.at) }
        let scene = map.lz.scene
        if let graphic = LzHitTest.graphic(scene, at: tap.point, zoom: tap.zoom, project: tap.project) {
            routes.selection.releasePoint()
            threats.putDown()
            return lz.tapped(at: tap.at, graphic: graphic, corner: nil)
        }
        // A threat beats a route or a local point under the finger: it is the thing a crew least wants to miss. The one held is put down.
        if let pin = ThreatHitTest.pick(map.threats, at: tap.point, reach: reach, project: tap.project) {
            releaseAllButThreats()
            threats.hold(pin.id)
            return true
        }
        let threatDown = threats.held != nil
        threats.putDown()
        if let hit = RouteHitTest.pick(map.routes, at: tap.point, reach: reach, project: tap.project) {
            lz.editor.deselect()
            lz.releaseCorner()
            return routes.tapped(at: tap.at, hit: hit)
        }
        // A FLOT or phase line: tapped again, it is put down.
        if let line = MeasuresHitTest.pick(map.measures, at: tap.point, reach: reach, project: tap.project) {
            lz.editor.deselect()
            lz.releaseCorner()
            routes.selection.clear()
            points.held = nil
            let kind: LineKind = line.kind == .flot ? .flot : .phaseLine
            let held = HeldLine(setId: line.setId, kind: kind, lineId: line.lineId)
            measures.held = measures.held == held ? nil : held
            return true
        }
        if let corner = LzHitTest.corner(scene, at: tap.point, project: tap.project) {
            return lz.tapped(at: tap.at, graphic: nil, corner: corner)
        }
        // A local point: a route point snapped onto one is the route's, which had its turn.
        if let pin = PointHitTest.pick(map.points, at: tap.point, reach: reach, project: tap.project) {
            lz.editor.deselect()
            lz.releaseCorner()
            routes.selection.releasePoint()
            let held = HeldPoint(setId: pin.setId, pointId: pin.pointId)
            points.held = points.held == held ? nil : held
            return true
        }
        let putDown = lz.tapped(at: tap.at, graphic: nil, corner: nil)
        let pointDown = threatDown || points.held != nil || measures.held != nil
        points.held = nil
        measures.held = nil
        return routes.tapped(at: tap.at, hit: nil) || putDown || pointDown
    }

    private func releaseAllButThreats() {
        lz.editor.deselect()
        lz.releaseCorner()
        routes.selection.releasePoint()
        points.held = nil
        measures.held = nil
    }

    func mapPressed(_ tap: MapTap) -> Bool {
        // A point of the held FLOT or phase line is picked up first: it is drawn over everything else.
        if let index = measures.vertex(near: tap.point, reach: reach, project: tap.project), measures.pickUp(index) {
            return true
        }
        if lz.pressed(at: tap.at, target: LzHitTest.press(map.lz.scene, at: tap.point, zoom: tap.zoom, project: tap.project)) {
            threats.putDown()
            return true
        }
        if let pin = ThreatHitTest.pick(map.threats, at: tap.point, reach: reach, project: tap.project),
            threats.pickUp(pin.id, at: tap.at)
        {
            releaseAllButThreats()
            return true
        }
        let hit = RouteHitTest.pick(map.routes, at: tap.point, reach: reach, project: tap.project)
        guard routes.pressed(at: tap.at, hit: hit) else { return false }
        lz.editor.deselect()
        threats.putDown()
        draggingRoute = true
        return true
    }

    func mapDragged(_ tap: MapTap) {
        pointing?(tap.at)
        if measures.dragging {
            measures.dragged(to: tap.at)
            return
        }
        if threats.isDragging {
            threats.dragged(to: tap.at)
            return
        }
        if draggingRoute {
            routes.dragged(to: tap.at)
            return
        }
        lz.dragged(to: tap.at) { place in
            guard let p = tap.project(place) else { return .infinity }
            return hypot(p.x - tap.point.x, p.y - tap.point.y)
        }
    }

    func mapDragEnded() {
        // Back to the crosshair, where a phone's pointer rests.
        pointing?(map.camera?.center)
        if measures.dragging {
            Task { await measures.dragEnded() }
            return
        }
        if threats.isDragging {
            threats.dragEnded()
            return
        }
        if draggingRoute {
            draggingRoute = false
            routes.dragEnded()
        } else {
            lz.dragEnded()
        }
    }

    var takesPencil: Bool { lz.boundary.draft != nil || lz.backstop.draft != nil }
    private var lzTakesTaps: Bool { takesPencil || lz.placement.placing != nil }
    var takesTaps: Bool { lzTakesTaps || routes.sketching.draft != nil || measures.draft != nil }
    func mapPencil(_ tap: MapTap) {
        if lz.boundary.draft != nil { lz.boundary.add(tap.at) } else { lz.backstop.add(tap.at) }
    }
}

extension MeasuresWorkspace {
    /// What the map draws of the FLOTs and phase lines open, and of one being drawn.
    func mapScene() -> MeasuresScene {
        MeasuresScene(
            lines: lines.map { line in
                MeasuresScene.Line(
                    setId: line.setId, lineId: line.lineId, kind: line.kind == .flot ? .flot : .phaseLine, points: line.points,
                    flipped: line.flipped, label: line.label,
                    held: held == HeldLine(setId: line.setId, kind: line.kind, lineId: line.lineId))
            },
            draft: draft?.points ?? [], draftKind: draft.map { $0.kind == .flot ? .flot : .phaseLine })
    }
}

extension ThreatsWorkspace {
    /// What the map draws of the threats: the shown ones, their rings but where this device leaves them off, and the masks still theirs.
    func mapScene() -> ThreatScene {
        var pictures: [String: [ThreatScene.Mask]] = [:]
        if offered {
            for (id, mask) in masks.drawn {
                pictures[id] = mask.images.map {
                    ThreatScene.Mask(
                        id: "\(id)-\($0.type)", south: mask.south, west: mask.west, north: mask.north, east: mask.east, dataUri: $0.dataUri)
                }
            }
        }
        return ThreatScene.of(entries, held: held, masks: pictures, ringsOff: Set(display.ringsOff))
    }
}

extension PointsWorkspace {
    /// What the map draws of the local points: every shown set's, the held one marked.
    func mapScene() -> PointScene {
        PointScene(
            pins: sets.filter(\.shown).flatMap { shown in
                shown.set.points.map { p in
                    PointScene.Pin(
                        setId: shown.id, pointId: p.id, name: p.name, color: shown.color, at: p.at,
                        held: held == HeldPoint(setId: shown.id, pointId: p.id))
                }
            })
    }
}

extension OverlayWorkspace {
    func mapScene() -> OverlayScene { OverlayScene(overlays.filter(\.shown).map { ($0.id, $0.overlay) }) }
}

extension LzWorkspace {
    /// An LZ/PZ as its card draws it, whichever is open: its slope while it is measured, nothing held.
    func cardContent(of diagram: Diagram) -> LzMapContent {
        let scene = LzScene.of(
            flown(diagram), slope: slopeImage(of: diagram), profiles: aircraft.profiles, active: aircraft.active)
        return LzMapContent(scene: scene, slopeShown: slopeShown, slopeOpacity: slopeOpacity)
    }

    private func slopeImage(of diagram: Diagram) -> SlopeImage? {
        analysis.slope(for: diagram).map { a in
            SlopeImage(
                south: a.bounds.first?.first ?? 0, west: a.bounds.first?.last ?? 0, north: a.bounds.last?.first ?? 0,
                east: a.bounds.last?.last ?? 0, dataUri: a.overlay, contours: Self.pieces(a.contours))
        }
    }

    /// What the map draws now: the open LZ/PZ, its slope raster and contours, the graphic or corner held, a boundary being drawn.
    func mapContent() -> LzMapContent {
        let open = session.active
        let slope = open.flatMap { slopeImage(of: $0) }
        let draft = boundary.draft.flatMap { $0.diagramId == open?.id ? $0.points : nil } ?? []
        let line = backstop.draft.flatMap { $0.diagramId == open?.id ? $0.points : nil } ?? []
        let scene = LzScene.of(
            open.map(flown), slope: slope, profiles: aircraft.profiles, active: aircraft.active, selected: editor.selected, draft: draft,
            heldCorner: heldCorner, backstopDraft: line)
        return LzMapContent(scene: scene, slopeShown: slopeShown, slopeOpacity: slopeOpacity)
    }

    /// The server's contour lines (Leaflet's `[lat, lon]` points) as the map draws them; a point that is not two numbers is skipped.
    private static func pieces(_ contours: SlopeContours?) -> [ContourPiece] {
        func at(_ p: [Double]) -> LatLon? { p.count >= 2 ? LatLon(lat: p[0], lon: p[1]) : nil }
        return (contours?.lines ?? []).map { line in
            ContourPiece(
                elevationFt: line.elevationFt, major: line.major, inside: line.inside, points: line.points.compactMap(at),
                label: line.label.flatMap(at))
        }
    }
}
