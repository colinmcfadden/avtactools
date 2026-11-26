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

/// A sync asked for by the documents (a save, a delete), run by the services when they may.
struct ServicesSync: SyncRequests {
    let ask: @Sendable () -> Void
    func requestSync() { ask() }
}

/// What the map asks of the open LZ/PZ: a tap holds a graphic or a corner, or puts a boundary's corner or a tool's graphic down; a
/// press on a graphic picks it up; Apple Pencil draws corners.
@MainActor
final class LzMapHandler: MapInteraction {
    let workspace: LzWorkspace
    let map: MapStore

    init(workspace: LzWorkspace, map: MapStore) {
        self.workspace = workspace
        self.map = map
    }

    func mapTapped(_ tap: MapTap) -> Bool {
        let scene = map.lz.scene
        let graphic = LzHitTest.graphic(scene, at: tap.point, zoom: tap.zoom, project: tap.project)
        let corner = graphic == nil ? LzHitTest.corner(scene, at: tap.point, project: tap.project) : nil
        return workspace.tapped(at: tap.at, graphic: graphic, corner: corner)
    }

    func mapPressed(_ tap: MapTap) -> Bool {
        let scene = map.lz.scene
        let onTip = scene.pzMarkers.first { p in
            guard let s = tap.project(p.tip) else { return false }
            return hypot(s.x - tap.point.x, s.y - tap.point.y) <= LzHitTest.reach
        }
        if let tip = onTip, workspace.pressed(at: tap.at, graphic: tip.ref, tip: true) { return true }
        let graphic = LzHitTest.graphic(scene, at: tap.point, zoom: tap.zoom, project: tap.project)
        return workspace.pressed(at: tap.at, graphic: graphic, tip: false)
    }

    func mapDragged(_ tap: MapTap) { workspace.dragged(to: tap.at) }
    func mapDragEnded() { workspace.dragEnded() }
    var takesPencil: Bool { workspace.boundary.draft != nil }
    func mapPencil(_ tap: MapTap) { workspace.boundary.add(tap.at) }
}

extension LzWorkspace {
    /// What the map draws now: the open LZ/PZ, its slope raster and contours, the graphic or corner held, a boundary being drawn.
    func mapContent() -> LzMapContent {
        let open = session.active
        let slope = open.flatMap { analysis.slope(for: $0) }.map { a in
            SlopeImage(
                south: a.bounds.first?.first ?? 0, west: a.bounds.first?.last ?? 0, north: a.bounds.last?.first ?? 0,
                east: a.bounds.last?.last ?? 0, dataUri: a.overlay, contours: Self.pieces(a.contours))
        }
        let draft = boundary.draft.flatMap { $0.diagramId == open?.id ? $0.points : nil } ?? []
        let scene = LzScene.of(
            open, slope: slope, profiles: aircraft.profiles, active: aircraft.active, selected: editor.selected, draft: draft,
            heldCorner: heldCorner)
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
