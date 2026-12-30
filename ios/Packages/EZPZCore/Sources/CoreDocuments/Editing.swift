import CoreJS
import CoreModel
import CorePlanning
import Foundation
import Observation

/// What the map's taps are for while the person is drawing (Android's `DrawingMode`). A boundary and a route are drawn by tapping,
/// and a planning tool places where the map is tapped, so only one may have the map at a time.
@MainActor
@Observable
public final class DrawingMode {
    public enum Kind: String, Sendable {
        case boundary, route, placement, backstop, line
        var noun: String { rawValue }
    }

    public private(set) var held: Kind?
    /// Why nothing may be drawn with `kind` at all (a read-only mission pack is open), or nil.
    @ObservationIgnored var lock: @MainActor (_ kind: Kind) -> String? = { _ in nil }

    public init() {}

    /// Nil when `kind` may draw (it holds the mode now); else why not, in words.
    public func begin(_ kind: Kind) -> String? {
        if let refusal = refusal(kind) { return refusal }
        held = kind
        return nil
    }

    public func refusal(_ kind: Kind) -> String? {
        if let locked = lock(kind) { return locked }
        guard let held, held != kind else { return nil }
        return "Finish or cancel the \(held.noun) first."
    }

    public func end(_ kind: Kind) {
        if held == kind { held = nil }
    }
}

/// A boundary being drawn on `diagramId`: the corners put down so far, in order.
public struct BoundaryDraft: Equatable, Sendable {
    public var diagramId: String
    public var points: [LatLon]
    public var canFinish: Bool { points.count >= BoundaryDrawing.minPoints }
}

/// Drawing an LZ/PZ boundary by hand (Android's `BoundaryDrawing`, the web's "Draw LZ/PZ boundary"): the corners one by one, saved as
/// the diagram's `analysis.customLZ`, which the next analysis takes as the boundary. The corners are a draft held here until *Finish*,
/// so abandoning one leaves no trace. Starting clears what is there (an earlier drawn boundary, and the analysis of an analysed
/// diagram), as one step of the diagram's undo, so it can be taken back.
@MainActor
@Observable
public final class BoundaryDrawing {
    /// The web finishes a boundary only with more than two points.
    public nonisolated static let minPoints = 3

    public private(set) var draft: BoundaryDraft?
    @ObservationIgnored private let session: DiagramSession
    @ObservationIgnored private let mode: DrawingMode

    public init(session: DiagramSession, mode: DrawingMode) {
        self.session = session
        self.mode = mode
    }

    /// Starts a draft on the open diagram. Nil when drawing has started, or why not in words.
    public func start() -> String? {
        guard let open = session.active else { return "Open an LZ/PZ first." }
        if open.target == nil { return "Set a target before drawing a boundary." }
        if draft?.diagramId == open.id { return nil }  // already drawing here: the corners so far stay
        if let refusal = mode.begin(.boundary) { return refusal }
        session.edit("Draw boundary") { d in
            let cleared = d.status == .analyzed ? DiagramOps.resetAnalysis(d) : d
            return DiagramOps.setAnalysisDraft(cleared, .object(["customLZ": .null]))
        }
        draft = BoundaryDraft(diagramId: open.id, points: [])
        return nil
    }

    /// Whether starting would clear an analysis, so the screen can ask first.
    public var startWouldClearAnalysis: Bool { session.active?.status == .analyzed && draft?.diagramId != session.activeId }

    /// Puts a corner down. False when nothing is being drawn on the open diagram, or `at` is not a position.
    @discardableResult
    public func add(_ at: LatLon) -> Bool {
        guard var current = draft, session.activeId == current.diagramId else { return false }
        guard (-90.0...90.0).contains(at.lat), (-180.0...180.0).contains(at.lon) else { return false }
        current.points.append(at)
        draft = current
        return true
    }

    public func removeLast() {
        guard var current = draft, !current.points.isEmpty else { return }
        current.points.removeLast()
        draft = current
    }

    /// Stops drawing and forgets the corners. The diagram is as `start` left it.
    public func cancel() {
        draft = nil
        mode.end(.boundary)
    }

    /// Saves the draft as the diagram's drawn boundary. Nil when saved; else why not, and drawing goes on.
    public func finish() -> String? {
        guard let current = draft else { return "Nothing is being drawn." }
        guard current.canFinish else { return "A boundary needs at least \(Self.minPoints) points." }
        guard session.activeId == current.diagramId else {
            cancel()
            return "The LZ/PZ this was drawn on is no longer open."
        }
        let ring = JSONTree.array(current.points.map { .array([.number($0.lat), .number($0.lon)]) })
        session.edit("Draw boundary") { DiagramOps.setAnalysisDraft($0, .object(["customLZ": ring])) }
        cancel()
        return nil
    }

    /// Drops a draft that belongs to an LZ/PZ no longer open.
    public func dropIfNotOn(_ diagramId: String?) {
        if let draft, draft.diagramId != diagramId { cancel() }
    }
}

/// A backstop being drawn on `diagramId`: the line's points so far, in order.
public struct BackstopDraft: Equatable, Sendable {
    public var diagramId: String
    public var points: [LatLon]
    public var canFinish: Bool { points.count >= 2 }
}

/// Drawing a backstop (the web's `useBackstops`): a dashed line laid out with taps beyond the LZ/PZ, held as a draft here until
/// *Finish*, so abandoning it leaves nothing on the diagram. It needs two points, and is made as `{id: "bs-<time>", points}` in the
/// diagram's `graphics.backstops`, one step to undo. Its arrow runs from the line's middle to the target until it is moved.
@MainActor
@Observable
public final class BackstopDrawing {
    public private(set) var draft: BackstopDraft?
    @ObservationIgnored private let session: DiagramSession
    @ObservationIgnored private let mode: DrawingMode
    @ObservationIgnored private let clock: () -> Int64

    public init(
        session: DiagramSession, mode: DrawingMode, clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.session = session
        self.mode = mode
        self.clock = clock
    }

    /// Starts a line on the open LZ/PZ. Nil when drawing has started, or why not in words.
    @discardableResult
    public func start() -> String? {
        guard let open = session.active else { return "Open an LZ/PZ first." }
        guard open.canEditGraphics else { return "Analyze the LZ/PZ first: a backstop points back to it." }
        if draft?.diagramId == open.id { return nil }
        if let refusal = mode.begin(.backstop) { return refusal }
        draft = BackstopDraft(diagramId: open.id, points: [])
        return nil
    }

    /// The tool's button (the web's `toggleBackstopDrawing`): starts a line, or ends the one under way, kept when it has two points.
    @discardableResult
    public func toggle() -> String? {
        guard let current = draft else { return start() }
        if current.canFinish { return finish() }
        cancel()
        return nil
    }

    @discardableResult
    public func add(_ at: LatLon) -> Bool {
        guard var current = draft, session.activeId == current.diagramId else { return false }
        guard (-90.0...90.0).contains(at.lat), (-180.0...180.0).contains(at.lon) else { return false }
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
        mode.end(.backstop)
    }

    /// Makes the backstop. Nil when made; else why not, and drawing goes on.
    @discardableResult
    public func finish() -> String? {
        guard let current = draft else { return "Nothing is being drawn." }
        guard current.canFinish else { return "A backstop needs at least 2 points." }
        guard let open = session.active, open.id == current.diagramId, open.canEditGraphics else {
            cancel()
            return "The LZ/PZ this was drawn on is no longer open."
        }
        let id = GraphicPlacement.newTextId("bs", GraphicPlacement.existingIds(open, "backstops"), clock())
        session.edit("Draw backstop") { DiagramOps.upsertGraphic($0, "backstops", Backstops.create(points: current.points, id: id)) }
        cancel()
        return nil
    }

    /// Drops a draft that belongs to an LZ/PZ no longer open.
    public func dropIfNotOn(_ diagramId: String?) {
        if let draft, draft.diagramId != diagramId { cancel() }
    }
}

/// A planning tool that puts a graphic down: which of the diagram's lists it goes in and what it is called.
public enum PlaceTool: String, CaseIterable, Sendable {
    case helicopter, pzMarker, sectorOfFire, goAroundLeft, goAroundRight

    public var collection: String {
        switch self {
        case .helicopter: "helicopters"
        case .pzMarker: "pzMarkers"
        case .sectorOfFire: "sectorsOfFire"
        case .goAroundLeft, .goAroundRight: "goArounds"
        }
    }

    public var noun: String {
        switch self {
        case .helicopter: "helicopter"
        case .pzMarker: "PZ marker"
        case .sectorOfFire: "sector of fire"
        case .goAroundLeft: "left go-around"
        case .goAroundRight: "right go-around"
        }
    }

    public var plural: String {
        switch self {
        case .helicopter: "helicopters"
        case .pzMarker: "PZ markers"
        case .sectorOfFire: "sectors of fire"
        case .goAroundLeft: "left go-arounds"
        case .goAroundRight: "right go-arounds"
        }
    }

    var direction: String? {
        switch self {
        case .goAroundLeft: "left"
        case .goAroundRight: "right"
        default: nil
        }
    }
}

/// The planning tools as modes (Android's `GraphicPlacement`): while one is on, a tap on the map puts its graphic there, and so does
/// *Add at the crosshair*. What a mode places in a row is one step to undo, *Cancel* takes back everything it placed (as if never
/// placed: `DocumentSession.retract`), and *Done* keeps it. It belongs to the LZ/PZ it was begun on and ends when another opens.
@MainActor
@Observable
public final class GraphicPlacement {
    public struct Placing: Equatable, Sendable {
        public var diagramId: String
        public var tool: PlaceTool
        public var placed: [String] = []
    }

    public private(set) var placing: Placing?
    public private(set) var error: String?

    @ObservationIgnored private let session: DiagramSession
    @ObservationIgnored private let aircraft: AircraftProfiles
    @ObservationIgnored private let drawing: DrawingMode
    @ObservationIgnored private let clock: () -> Int64
    @ObservationIgnored private var key: UUID?

    public init(
        session: DiagramSession, aircraft: AircraftProfiles, drawing: DrawingMode,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.session = session
        self.aircraft = aircraft
        self.drawing = drawing
        self.clock = clock
    }

    /// Turns `tool`'s mode on. Nil when it is on; else why not. Another tool's mode is finished first (what it placed stays).
    @discardableResult
    public func begin(_ tool: PlaceTool) -> String? {
        guard let diagram = session.active else { return refuse("Open an LZ/PZ first.") }
        guard diagram.canEditGraphics else { return refuse("Analyze the LZ/PZ first: its graphics are placed in its landing zone.") }
        if let current = placing, current.diagramId == diagram.id, current.tool == tool { return nil }
        if placing != nil { end() }
        if let refusal = drawing.begin(.placement) { return refuse(refusal) }
        key = UUID()
        error = nil
        placing = Placing(diagramId: diagram.id, tool: tool)
        return nil
    }

    /// Puts the mode's graphic at `at`. Nil when placed (or no mode is on); else why not.
    @discardableResult
    public func place(at: LatLon?) -> String? {
        guard let mode = placing else { return nil }
        guard let at else { return refuse("Move the map to where it should go first.") }
        guard let diagram = session.active, diagram.id == mode.diagramId, diagram.canEditGraphics else {
            end()
            return nil
        }
        guard let made = make(mode.tool, diagram, at) else { return refuse("That is not a position.") }
        error = nil
        session.edit("Place \(mode.tool.plural)", coalesce: key) { DiagramOps.upsertGraphic($0, mode.tool.collection, .object(made)) }
        placing?.placed.append(DiagramOps.idText(made["id"]))
        return nil
    }

    /// *Done*: the mode ends and what it placed stays.
    public func finish() { end() }

    /// *Cancel*: everything the mode placed is taken back as if it had never been, then it ends.
    public func cancel() {
        guard let mode = placing else { return }
        if session.activeId == mode.diagramId, let key {
            session.retract(key) { diagram in
                mode.placed.reduce(diagram) { d, id in
                    let saved = DiagramOps.graphic(d, mode.tool.collection, id)?["id"]
                    return saved.map { DiagramOps.removeGraphic(d, mode.tool.collection, $0) } ?? d
                }
            }
        }
        end()
    }

    /// Ends the mode without touching what it placed: another LZ/PZ opened, or the open one closed.
    public func end() {
        guard placing != nil || key != nil else { return }
        placing = nil
        key = nil
        error = nil
        drawing.end(.placement)
    }

    public func dismissError() { error = nil }

    private func refuse(_ message: String) -> String {
        error = message
        return message
    }

    /// The graphic `tool` makes at `at`, with an id none of its kind has; nil when `at` is not a position. An aircraft is placed as the
    /// mission aircraft and nudged clear of those already down.
    public func make(_ tool: PlaceTool, _ diagram: Diagram, _ at: LatLon) -> JSONObject? {
        let taken = Self.existingIds(diagram, tool.collection)
        switch tool {
        case .helicopter:
            let profiles = aircraft.profiles
            let active = aircraft.active
            let down = diagram.graphics.helicopters.compactMap(PlanningGraphics.Aircraft.of)
            return PlanningGraphics.placeHelicopter(
                at, down, active, { AircraftLookup.profileForAsset($0.profileRef, profiles, active) },
                id: .number(Double(Self.newNumericId(taken, clock()))))
        case .pzMarker: return PlanningGraphics.createPzMarker(at.lat, at.lon, id: Self.newTextId("pz", taken, clock()))
        case .sectorOfFire: return PlanningGraphics.createSectorOfFire(at.lat, at.lon, id: Self.newTextId("sec", taken, clock()))
        case .goAroundLeft, .goAroundRight:
            return PlanningGraphics.createGoAround(at.lat, at.lon, tool.direction, id: Self.newTextId("ga", taken, clock()))
        }
    }

    /// The web makes a helicopter's id from the clock; the same here, nudged past any taken.
    public static func newNumericId(_ taken: Set<String>, _ now: Int64) -> Int64 {
        var id = now
        while taken.contains(String(id)) { id += 1 }
        return id
    }

    public static func newTextId(_ prefix: String, _ taken: Set<String>, _ now: Int64) -> String {
        var id = now
        while taken.contains("\(prefix)-\(id)") { id += 1 }
        return "\(prefix)-\(id)"
    }

    public static func existingIds(_ diagram: Diagram, _ collection: String) -> Set<String> {
        let list: [JSONTree] =
            switch collection {
            case "helicopters": diagram.graphics.helicopters
            case "pzMarkers": diagram.graphics.pzMarkers
            case "sectorsOfFire": diagram.graphics.sectorsOfFire
            case "goArounds": diagram.graphics.goArounds
            case "doghouses": diagram.graphics.doghouses
            case "units": diagram.graphics.units
            case "backstops": diagram.graphics.backstops ?? []
            default: []
            }
        return Set(list.compactMap { $0["id"] }.map { DiagramOps.idText($0) })
    }
}
