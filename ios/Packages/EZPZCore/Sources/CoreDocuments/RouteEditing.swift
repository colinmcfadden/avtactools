import CoreJS
import CoreModel
import CorePlanning
import Foundation
import Observation

/// The route sets the person has open now (Android's `OpenRouteSets`): the Routes half of "this session", as `OpenDiagrams` is the
/// LZ/PZ half, under its rules. One is on the map (the open set); the rest are "also open", in the order they were opened.
@MainActor
@Observable
public final class OpenRouteSets {
    public static let max = OpenDiagrams.max

    public private(set) var ids: [String]
    @ObservationIgnored private let store: IdListStore

    public init(store: IdListStore) {
        self.store = store
        ids = OpenDiagrams.clean(store.load())
    }

    /// `id` has been opened: it joins the end, unless it is there already (its place is kept).
    public func add(_ id: String) {
        guard OpenDiagrams.keepable(id), !ids.contains(id) else { return }
        set(Array((ids + [id]).suffix(Self.max)))
    }

    /// `id` is closed (or deleted). The set itself is untouched.
    public func remove(_ id: String) {
        if ids.contains(id) { set(ids.filter { $0 != id }) }
    }

    private func set(_ new: [String]) {
        store.save(new)
        ids = new
    }
}

/// The route the person is working on in the open set, and the point of it they hold, if any.
public struct RouteHeld: Equatable, Sendable {
    public var routeId: String
    public var pointId: String?

    public init(routeId: String, pointId: String? = nil) {
        self.routeId = routeId
        self.pointId = pointId
    }
}

/// Which route of the open set, and which of its points, is being worked on (Android's `RouteSelection`): the map draws that route
/// heavier and marks the point, and the route's plan edits them. Whoever opens or closes a set clears it.
@MainActor
@Observable
public final class RouteSelection {
    public private(set) var held: RouteHeld?

    public init() {}

    public func select(_ routeId: String, pointId: String? = nil) { held = RouteHeld(routeId: routeId, pointId: pointId) }

    /// Holds `pointId` of the route already being worked on; nothing happens when no route is.
    public func holdPoint(_ pointId: String?) {
        guard var current = held else { return }
        current.pointId = pointId
        held = current
    }

    /// Puts the point down and keeps the route.
    public func releasePoint() { holdPoint(nil) }

    public func clear() { held = nil }
}

/// A route being drawn on the open set `setId`: the points so far, each with what the person said it is, if anything.
public struct RouteDraft: Equatable, Sendable {
    public var setId: String
    public var points: [DraftPoint]
    public var canFinish: Bool { points.count >= RouteSketching.minPoints }
}

/// What finishing a drawn route came to.
public enum SketchFinish: Equatable, Sendable {
    case done(routeId: String)
    case refused(String)
}

/// Drawing a route by hand (Android's `RouteSketching`, the web's sketch mode): the points one by one, and the finished line a route
/// of the open set, planned for the mission aircraft, with the colour and the standard attack-profile designations the web gives it
/// (`SketchOps.build`). The points are a draft held here until the person finishes, so abandoning one leaves no trace; finishing is
/// one step of the set's undo.
@MainActor
@Observable
public final class RouteSketching {
    /// A route is a line: the web makes one from two points.
    public nonisolated static let minPoints = 2

    public private(set) var draft: RouteDraft?
    @ObservationIgnored private let session: RouteSession
    @ObservationIgnored private let aircraft: () -> AircraftProfile
    @ObservationIgnored private let mode: DrawingMode
    @ObservationIgnored var routeId: () -> String = {
        "sketch-\(Int64(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))"
    }
    @ObservationIgnored var pointId: () -> String = { UUID().uuidString.lowercased() }

    public init(session: RouteSession, mode: DrawingMode, aircraft: @escaping () -> AircraftProfile = { .fallback }) {
        self.session = session
        self.mode = mode
        self.aircraft = aircraft
    }

    /// Starts a draft on the open set. Nil when drawing has started, or why not in words.
    public func start() -> String? {
        guard let open = session.active else { return "Open a set of routes first." }
        if draft?.setId == open.id { return nil }
        if let refusal = mode.begin(.route) { return refusal }
        draft = RouteDraft(setId: open.id, points: [])
        return nil
    }

    /// Why a route could not be drawn now (something else has the map's taps), or nil: asked before a set is made to draw it in.
    public func refusal() -> String? { mode.refusal(.route) }

    /// Puts a point down at `at`. False when nothing is drawn on the open set, or `at` is not a position.
    @discardableResult
    public func addPoint(_ at: LatLon, designation: Designation? = nil) -> Bool {
        guard var current = draft, session.active?.id == current.setId,
            (-90...90).contains(at.lat), (-180...180).contains(at.lon)
        else { return false }
        current.points.append(DraftPoint(at.lat, at.lon, designation))
        draft = current
        return true
    }

    public func removeLastPoint() {
        guard var current = draft, !current.points.isEmpty else { return }
        current.points.removeLast()
        draft = current
    }

    /// Drops a draft on a set other than `setId` (nil for none), as when another set is opened or the open one closed.
    public func dropDraftNotOn(_ setId: String?) {
        if let current = draft, current.setId != setId { cancel() }
    }

    public func cancel() {
        draft = nil
        mode.end(.route)
    }

    /// Makes the draft a route of the open set and stops drawing. A refusal says why and drawing goes on. `name` is what the person
    /// called it, or blank for `ROUTE n`, upper-cased as the web does.
    public func finish(name: String = "") -> SketchFinish {
        guard let current = draft else { return .refused("Nothing is being drawn.") }
        guard current.canFinish else { return .refused("A route needs at least \(Self.minPoints) points.") }
        guard let open = session.active, open.id == current.setId else {
            cancel()
            return .refused("The set this was drawn on is no longer open.")
        }
        let typed = Js.trim(name).uppercased()
        guard
            let route = SketchOps.build(
                current.points, name: typed.isEmpty ? "ROUTE \(open.routes.count + 1)" : typed, id: routeId(),
                color: RouteColors.next(open.routes.map(\.color)), plan: RoutePlan.forAircraft(aircraft()), newPointId: pointId)
        else { return .refused("A route needs at least \(Self.minPoints) points.") }
        session.edit("Draw route") { $0.plus(route) }
        cancel()
        return .done(routeId: route.id)
    }
}
