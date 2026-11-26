import CoreGeo
import CoreJS
import CoreModel
import CorePlanning
import Foundation
import Observation

/// The kinds of planning graphic the list and the inspector show, in the order they are listed.
public enum GraphicKind: String, CaseIterable, Sendable {
    case helicopter, pzMarker, sectorOfFire, goAround, doghouse, unit, backstop

    public var collection: String {
        switch self {
        case .helicopter: "helicopters"
        case .pzMarker: "pzMarkers"
        case .sectorOfFire: "sectorsOfFire"
        case .goAround: "goArounds"
        case .doghouse: "doghouses"
        case .unit: "units"
        case .backstop: "backstops"
        }
    }

    public var label: String {
        switch self {
        case .helicopter: "Helicopter"
        case .pzMarker: "PZ marker"
        case .sectorOfFire: "Sector of fire"
        case .goAround: "Go-around"
        case .doghouse: "Doghouse"
        case .unit: "Unit"
        case .backstop: "Backstop"
        }
    }

    public static func of(_ collection: String) -> GraphicKind? { allCases.first { $0.collection == collection } }
}

/// One graphic in the list.
public struct GraphicRow: Equatable, Sendable, Identifiable {
    public var ref: GraphicRef
    public var kind: GraphicKind
    public var title: String
    public var grid: String?
    public var detail: String?
    /// An aircraft closer to another than their separation allows.
    public var warning: Bool
    public var selected: Bool
    public var id: GraphicRef { ref }
}

/// A doghouse's fields as its box shows them, for the inspector and the held bar.
public struct DoghouseFields: Equatable, Sendable {
    public var label: String
    public var time: String
    public var distanceKm: String
    public var airspeedKts: String
    /// What the doghouse sets on the LZ card, for the standard two.
    public var feeds: String?
}

/// What the inspector shows of the held graphic.
public struct Inspector: Equatable, Sendable {
    public var ref: GraphicRef
    public var kind: GraphicKind
    public var title: String
    public var grid: String?
    public var latLon: String?
    public var rotation: Double?
    public var reachFt: Int?
    public var direction: String?
    public var doghouse: DoghouseFields?
    public var unit: UnitDraft?
    public var diagramId: String
    /// A helicopter's name, empty for none; nil for anything else.
    public var name: String?
}

/// A graphic of a given LZ/PZ: what a field of the held bar was typed for, so what it takes lands on that one or on nothing.
public struct GraphicOf: Hashable, Sendable {
    public var diagramId: String
    public var ref: GraphicRef
    public init(diagramId: String, ref: GraphicRef) {
        self.diagramId = diagramId
        self.ref = ref
    }
}

/// Placing and editing the planning graphics of the open LZ/PZ (Android's `GraphicsViewModel`): place one at the crosshair, hold it
/// from the list or the map, nudge it, turn it, put it at the crosshair or at a grid, delete it. Every change is one undo step through
/// the session, and the held graphic is the one the map draws a halo round.
@MainActor
@Observable
public final class GraphicsEditor {
    public private(set) var selected: GraphicRef?
    public private(set) var error: String?

    @ObservationIgnored public let session: DiagramSession
    @ObservationIgnored public let aircraft: AircraftProfiles
    @ObservationIgnored public let placement: GraphicPlacement
    @ObservationIgnored private let clock: () -> Int64

    public init(
        session: DiagramSession, aircraft: AircraftProfiles, placement: GraphicPlacement,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.session = session
        self.aircraft = aircraft
        self.placement = placement
        self.clock = clock
    }

    // MARK: Holding

    /// A tap on a graphic holds it; a second tap puts it down.
    public func toggle(_ ref: GraphicRef) { selected = selected == ref ? nil : ref }
    public func select(_ ref: GraphicRef?) { selected = ref }
    public func deselect() { selected = nil }

    // MARK: Placing

    /// Puts a new graphic of `tool` at `at` (the crosshair, or where the map was pressed) and holds it.
    public func place(_ tool: PlaceTool, at: LatLon?) {
        guard let diagram = session.active, diagram.canEditGraphics else { return }
        guard let at else { return fail("Move the map to where it should go first.") }
        guard let made = placement.make(tool, diagram, at) else { return fail("That is not a position.") }
        error = nil
        session.edit("Place \(tool.noun)") { DiagramOps.upsertGraphic($0, tool.collection, .object(made)) }
        selected = GraphicRef(collection: tool.collection, key: DiagramOps.idText(made["id"]))
    }

    /// Adds a unit made in the unit builder at `at` and holds it.
    public func addUnit(_ draft: UnitDraft, at: LatLon?) {
        guard let diagram = session.active, diagram.canEditGraphics else { return }
        guard let at else { return fail("Move the map to where it should go first.") }
        let id = GraphicPlacement.newTextId("unit", GraphicPlacement.existingIds(diagram, "units"), clock())
        error = nil
        session.edit("Place unit") {
            DiagramOps.upsertGraphic($0, "units", .object(UnitMarkers.create(draft.config, center: at, offset: 0, id: id)))
        }
        selected = GraphicRef(collection: "units", key: id)
    }

    /// Applies the builder to the held unit: of its symbol and labels, only what the person changed (`UnitDraft.patchOver`).
    public func updateUnit(_ draft: UnitDraft, from: UnitDraft) {
        edit("Unit") { c, g in c == "units" ? draft.patchOver(from, hasCode: UnitDraft.hasCode(g)) : nil }
    }

    // MARK: Editing the held one

    private func edit(
        _ label: String, refusal: String = "That cannot be done to this graphic.", on: GraphicOf? = nil, coalesce: AnyHashable? = nil,
        _ patch: (String, JSONObject) -> JSONObject?
    ) {
        guard let diagram = session.active else { return }
        if let on, on.diagramId != diagram.id { return }  // typed for an LZ/PZ no longer open: nothing of it lands on this one
        guard let ref = on?.ref ?? selected, let graphic = DiagramOps.graphic(diagram, ref.collection, ref.key) else { return }
        guard let changes = patch(ref.collection, graphic) else { return fail(refusal) }
        error = nil
        session.edit(label, coalesce: coalesce) { DiagramOps.patchGraphic($0, ref.collection, graphic["id"], .object(changes)) }
    }

    /// Moves the held graphic `northFt` feet north and `eastFt` east.
    public func nudge(northFt: Double, eastFt: Double) {
        edit("Move") { c, g in GraphicEdits.nudge(c, g, northM: northFt / Units.metersToFeet, eastM: eastFt / Units.metersToFeet) }
    }

    public func moveToCrosshair(_ at: LatLon?) {
        guard let at else { return fail("Move the map to where it should go first.") }
        edit("Move") { c, g in GraphicEdits.moveTo(c, g, at) }
    }

    /// Puts the held graphic at a grid or coordinate the person typed.
    public func moveTo(text: String) {
        switch PlaceSearch.resolve(text) {
        case .found(let at, _): edit("Move") { c, g in GraphicEdits.moveTo(c, g, at) }
        case .notUnderstood(let message): fail(message)
        }
    }

    public func rotate(by degrees: Double) { edit("Turn") { c, g in GraphicEdits.rotateBy(c, g, degrees) } }

    public func setRotation(_ degrees: Double, on: GraphicOf? = nil) {
        edit("Turn", on: on) { c, g in GraphicEdits.setRotation(c, g, degrees) }
    }

    public func changeReach(byFt delta: Double) {
        edit("PZ reach") { c, g in
            guard c == "pzMarkers", let reach = GraphicEdits.pzReachM(g) else { return nil }
            return GraphicEdits.setPzReach(g, reach + delta / Units.metersToFeet)
        }
    }

    public func tipToCrosshair(_ at: LatLon?) {
        guard let at else { return fail("Move the map to where it should go first.") }
        edit("PZ tip") { c, g in c == "pzMarkers" ? GraphicEdits.setPzTip(g, at) : nil }
    }

    public func setDirection(_ direction: String) {
        edit("Go-around") { c, g in c == "goArounds" ? GraphicEdits.setGoAroundDirection(g, direction) : nil }
    }

    /// Names the held helicopter (or `on`): a chalk or tail number in capitals, at most `AircraftName.max` characters; blank takes it
    /// away. Nil once taken, else the words for why not.
    @discardableResult
    public func setAircraftName(_ typed: String, on: GraphicOf? = nil) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if name.unicodeScalars.count > AircraftName.max {
            return "Enter a name of up to \(AircraftName.max) characters, such as CHALK 1."
        }
        if let ref = on?.ref ?? selected, ref.collection != "helicopters" { return "Only a helicopter has a name." }
        edit("Aircraft name", on: on) { _, g in
            (AircraftName.of(g) ?? "") == name ? JSONObject() : JSONObject([(AircraftName.field, name.isEmpty ? .null : .string(name))])
        }
        return nil
    }

    private func editDoghouse(_ label: String, _ refusal: String, _ patch: JSONObject?, _ on: GraphicOf?) -> String? {
        guard let patch else { return refusal }
        edit(label, on: on) { c, _ in c == "doghouses" ? patch : nil }
        return nil
    }

    @discardableResult
    public func setDoghouseLabel(_ typed: String, on: GraphicOf? = nil) -> String? {
        editDoghouse(
            "Doghouse label", "Enter a label of up to \(Doghouses.maxLabel) characters, such as [SP1].", Doghouses.labelPatch(typed), on)
    }

    @discardableResult
    public func setDoghouseTime(_ typed: String, on: GraphicOf? = nil) -> String? {
        editDoghouse("Doghouse time", "Enter a time as minutes and seconds, such as 03+20.", Doghouses.timePatch(typed), on)
    }

    @discardableResult
    public func setDoghouseDistance(_ typed: String, on: GraphicOf? = nil) -> String? {
        editDoghouse("Doghouse distance", "Enter a distance in kilometres, such as 3.1.", Doghouses.distancePatch(typed), on)
    }

    @discardableResult
    public func setDoghouseAirspeed(_ typed: String, on: GraphicOf? = nil) -> String? {
        editDoghouse("Doghouse airspeed", "Enter an airspeed in knots, such as 60.", Doghouses.airspeedPatch(typed), on)
    }

    /// Removes the held graphic; undo brings it back.
    public func delete() {
        guard let ref = selected, let diagram = session.active, let graphic = DiagramOps.graphic(diagram, ref.collection, ref.key)
        else { return }
        selected = nil
        let noun = GraphicKind.of(ref.collection)?.label.lowercased() ?? "graphic"
        session.edit("Delete \(noun)") { DiagramOps.removeGraphic($0, ref.collection, graphic["id"]) }
    }

    public func undo() { session.undoLast() }
    public func redo() { session.redoLast() }
    public func dismissError() { error = nil }
    private func fail(_ message: String) { error = message }

    // MARK: What the screens show

    /// The graphics of the open LZ/PZ, in the list's order; empty until it is analysed.
    public var rows: [GraphicRow] { content.rows }
    /// The held graphic's inspector, if one is held and still there.
    public var inspector: Inspector? { content.inspector }
    /// The separation alerts, in the web's words.
    public var alerts: [String] { content.alerts }

    private var content: (rows: [GraphicRow], inspector: Inspector?, alerts: [String]) {
        guard let diagram = session.active, diagram.canEditGraphics else { return ([], nil, []) }
        let profiles = aircraft.profiles
        let active = aircraft.active
        let resolve = { (a: PlanningGraphics.Aircraft) in AircraftLookup.profileForAsset(a.profileRef, profiles, active) }
        let craft = diagram.graphics.helicopters.compactMap(PlanningGraphics.Aircraft.of)
        let alerts = PlanningGraphics.separationAlerts(craft, resolve)
        let violating = Set(alerts.flatMap { [DiagramOps.idText($0.first), DiagramOps.idText($0.second)] })
        var rows: [GraphicRow] = []
        for kind in GraphicKind.allCases where kind != .backstop {
            for saved in Self.items(diagram, kind.collection) {
                guard let o = saved.objectValue else { continue }
                let ref = GraphicRef(collection: kind.collection, key: DiagramOps.idText(o["id"]))
                let at = GraphicEdits.position(kind.collection, o)
                rows.append(
                    GraphicRow(
                        ref: ref, kind: kind, title: title(kind, o, craft, resolve, active), grid: at.flatMap(Self.grid),
                        detail: Self.detail(kind, o), warning: kind == .helicopter && violating.contains(ref.key), selected: ref == selected
                    ))
            }
        }
        var inspector: Inspector?
        if let row = rows.first(where: \.selected), let o = DiagramOps.graphic(diagram, row.ref.collection, row.ref.key) {
            let at = GraphicEdits.position(row.ref.collection, o)
            inspector = Inspector(
                ref: row.ref, kind: row.kind, title: row.title, grid: row.grid,
                latLon: at.map { CoordinateParser.formatDecimal($0.lat, $0.lon) },
                rotation: GraphicEdits.rotation(row.ref.collection, o),
                reachFt: row.kind == .pzMarker ? GraphicEdits.pzReachM(o).map(Self.feet) : nil,
                direction: row.kind == .goAround ? o["direction"]?.stringValue : nil,
                doghouse: row.kind == .doghouse ? Self.doghouseFields(o) : nil,
                unit: row.kind == .unit ? UnitDraft.of(o) : nil, diagramId: diagram.id,
                name: row.kind == .helicopter ? (AircraftName.of(o) ?? "") : nil)
        }
        return (rows, inspector, alerts.map(\.message))
    }

    static func items(_ diagram: Diagram, _ collection: String) -> [JSONTree] {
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
    }

    static func doghouseFields(_ saved: JSONObject) -> DoghouseFields {
        let shown = Doghouses.display(saved, Doghouses.rotation(saved))
        return DoghouseFields(
            label: shown.id ?? "", time: "\(shown.minutes)+\(shown.seconds)", distanceKm: shown.distanceText,
            airspeedKts: shown.airspeedText,
            feeds: Doghouses.isLanding(saved)
                ? "Sets the landing heading on the LZ card" : Doghouses.isTakeoff(saved) ? "Sets the takeoff heading on the LZ card" : nil)
    }

    static func unitTitle(_ saved: JSONObject) -> String {
        if (saved["sidc"]?.stringValue ?? "").isEmpty { return "Unit (image)" }
        let draft = UnitDraft.of(saved)
        let name = draft.uniqueDesignation.isBlank ? (draft.functionLabel ?? draft.functionId) : draft.uniqueDesignation
        return "Unit · \(name)"
    }

    static func unitDetail(_ saved: JSONObject) -> String? {
        if (saved["sidc"]?.stringValue ?? "").isEmpty { return nil }
        let draft = UnitDraft.of(saved)
        let parts = [draft.affiliationLabel, draft.functionLabel, draft.echelonLabel].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func feet(_ meters: Double) -> Int { Int(RouteCalc.jsRound(meters * Units.metersToFeet)) }

    static func grid(_ at: LatLon) -> String? { MgrsConverter.toMgrs(at.lat, at.lon)?.format() }

    private func title(
        _ kind: GraphicKind, _ saved: JSONObject, _ craft: [PlanningGraphics.Aircraft],
        _ resolve: (PlanningGraphics.Aircraft) -> AircraftProfile,
        _ active: AircraftProfile
    ) -> String {
        switch kind {
        case .doghouse:
            if let id = Doghouses.display(saved, 0).id, !id.isBlank { return "Doghouse · \(id)" }
            return kind.label
        case .unit: return Self.unitTitle(saved)
        case .helicopter:
            let key = DiagramOps.idText(saved["id"])
            let own = craft.first { DiagramOps.idText($0.id) == key }
            return "\(AircraftName.of(saved) ?? "Helicopter") · \(own.map { resolve($0).designation } ?? active.designation)"
        default: return kind.label
        }
    }

    static func detail(_ kind: GraphicKind, _ saved: JSONObject) -> String? {
        let text: String?
        switch kind {
        case .helicopter, .goAround: text = GraphicEdits.rotation(kind.collection, saved).map { "heading \(Int64($0))°" }
        case .pzMarker: text = GraphicEdits.pzReachM(saved).map { "reach \(feet($0)) ft" }
        case .unit: text = unitDetail(saved)
        case .doghouse:
            let d = Doghouses.display(saved, Doghouses.rotation(saved))
            text = "\(d.heading)° · \(d.minutes)+\(d.seconds) · \(d.distanceText) km · \(d.airspeedText) kts"
        case .sectorOfFire, .backstop: text = nil
        }
        if kind == .goAround, let text, let direction = saved["direction"]?.stringValue { return "\(direction) · \(text)" }
        return text
    }
}
