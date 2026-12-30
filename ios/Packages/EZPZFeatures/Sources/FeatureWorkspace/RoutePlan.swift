import CoreDocuments
import CoreGeo
import CoreModel
import CorePlanning
import DesignSystem
import SwiftUI

/// The held route's plan (Android's `RoutePlanPage`, the web's redesigned `RoutePlanSection`): the route's date, temperature and fuel
/// flow, a card for each named point (its name, the altitude, speed and wind flown *to* it, its clock, the leg that arrives there), the
/// totals, the winds and ground fetched, and the held point moved by the pad, to the crosshair or to a typed grid.
///
/// What is typed is applied as it is typed when it is good; a refusal is words under the field, never the panel's banner. Only what
/// changed is applied, and every keystroke of one visit to a field is one step to undo.
public struct RoutePlanView: View {
    @Bindable var workspace: RouteWorkspace
    let route: SketchRoute
    let crosshair: () -> LatLon?
    /// The iPad inspector's nav-log table in place of a card for each point.
    let table: Bool
    @State private var step = 50.0
    @State private var typedPlace = ""
    @State private var placeRefusal: String?
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack
    @Environment(\.dynamicTypeSize) private var textSize

    public init(workspace: RouteWorkspace, route: SketchRoute, table: Bool = false, crosshair: @escaping () -> LatLon?) {
        self.workspace = workspace
        self.route = route
        self.table = table
        self.crosshair = crosshair
    }

    /// The set is a read-only pack's: its plan is read, and nothing in it is typed.
    private var locked: Bool { pack?.locks(workspace.session.activeId) != nil }

    public var body: some View {
        let result = RouteCalc.computeRoutePlan(route.points, route.plan, elevationsFt: route.elevations)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(Color(hexRGB: route.color) ?? .gray).frame(width: 12, height: 12)
                Text("\(route.name) · plan").font(.headline)
                Spacer()
            }
            if locked, let words = pack?.lock?.pane {
                Label(words, systemImage: "lock.fill").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
            if let totals = result.totals {
                Text(
                    "\(RouteWords.oneDecimal(totals.distNm)) nm · \(RouteCalc.formatDuration(totals.timeSec))"
                        + (totals.fuelLb.map { " · \(Int64(RouteCalc.jsRound($0))) lb" } ?? "")
                )
                .font(.callout.weight(.semibold).monospacedDigit())
            }
            ForEach(result.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(palette.warning) }
            routeWide
            fetchRow.disabled(locked)
            if let held = workspace.selection.held?.pointId, let point = route.points.first(where: { $0.id == held }) {
                move(point, held).disabled(locked)
            }
            Button {
                workspace.addShapingPoint(route.id, at: crosshair())
            } label: {
                Label(
                    workspace.session.active?.mission != nil ? "Add a point at the crosshair" : "Add a shaping point at the crosshair",
                    systemImage: "plus.circle")
            }
            .buttonStyle(.bordered)
            .disabled(locked)
            if table && !textSize.isAccessibilitySize {
                NavLogTable(workspace: workspace, route: route, result: result)
            } else {
                ForEach(Array(RouteCalc.planPoints(route.points).enumerated()), id: \.element.id) { index, point in
                    if let id = point.id {
                        PointCard(
                            workspace: workspace, route: route, point: point, pointId: id, first: index == 0,
                            planned: result.points.first { $0.id == id })
                    }
                }
            }
        }
        .environment(\.planLocked, locked)
        .padding(table ? 8 : 14)
        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 16))
    }

    private var routeWide: some View {
        let shown = PlanDraft.of(route.plan)
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel("The whole route")
            PlanTextField(label: "Date", placeholder: "YYYY-MM-DD, blank for today", shown: shown.date) { typed, key in
                var draft = shown
                draft.date = typed
                return workspace.applyPlan(route.id, typed: draft, before: shown, coalesce: key)
            }
            HStack(alignment: .top, spacing: 8) {
                PlanTextField(label: "Temperature °C", shown: shown.tempC) { typed, key in
                    var draft = shown
                    draft.tempC = typed
                    return workspace.applyPlan(route.id, typed: draft, before: shown, coalesce: key)
                }
                PlanTextField(label: "Fuel flow lb/hr", shown: shown.fuelFlowLbHr) { typed, key in
                    var draft = shown
                    draft.fuelFlowLbHr = typed
                    return workspace.applyPlan(route.id, typed: draft, before: shown, coalesce: key)
                }
            }
        }
    }

    private var fetchRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    workspace.selection.select(route.id, pointId: workspace.selection.held?.pointId)
                    workspace.fetchWinds()
                } label: {
                    Label(workspace.fetching == .winds ? "Fetching winds…" : "Fetch winds", systemImage: "wind")
                }
                Button {
                    workspace.selection.select(route.id, pointId: workspace.selection.held?.pointId)
                    workspace.fetchElevations()
                } label: {
                    Label(workspace.fetching == .elevations ? "Fetching ground…" : "Fetch ground", systemImage: "mountain.2")
                }
            }
            .buttonStyle(.bordered)
            .disabled(workspace.fetching != nil)
            if let note = workspace.fetchNote {
                Text(note.text).font(.caption).foregroundStyle(note.failed ? palette.error : palette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func move(_ point: RoutePoint, _ pointId: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Move \(point.name.flatMap { $0.isEmpty ? nil : $0 } ?? "the held point")")
            Text(MgrsConverter.toMgrs(point.lat, point.lon)?.format() ?? "").font(.callout.monospacedDigit())
            NudgePad(step: $step) { north, east in workspace.nudgePoint(route.id, pointId, northFt: north, eastFt: east) }
            Text("Crosshair: " + (crosshair().flatMap { MgrsConverter.toMgrs($0.lat, $0.lon)?.format() } ?? "—"))
                .font(.caption).foregroundStyle(palette.onSurfaceVariant)
            Button("Put at the crosshair") { workspace.pointToCrosshair(route.id, pointId, at: crosshair()) }.buttonStyle(.bordered)
            HStack {
                TextField("Grid or coordinate", text: $typedPlace).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .onSubmit { placeRefusal = workspace.pointToText(route.id, pointId, typedPlace) }
                Button("Go") { placeRefusal = workspace.pointToText(route.id, pointId, typedPlace) }.buttonStyle(.bordered)
                    .disabled(typedPlace.isEmpty)
            }
            if let placeRefusal { Text(placeRefusal).font(.caption).foregroundStyle(palette.error) }
        }
    }
}

/// One named point of the route: its name (a local point's snaps it there), the altitude, speed and wind to it, and its clock.
struct PointCard: View {
    @Bindable var workspace: RouteWorkspace
    let route: SketchRoute
    let point: RoutePoint
    let pointId: String
    let first: Bool
    let planned: PlanPoint?
    @Environment(\.palette) private var palette

    var body: some View {
        let shown = PointDraft.of(route.plan, pointId)
        let held = workspace.selection.held?.pointId == pointId
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(point.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Point").font(.callout.weight(.bold))
                Text(PointRoles.roleOf(kind: point.kind, ptType: point.ptType, name: point.name)?.label ?? "IP").font(.caption)
                    .foregroundStyle(palette.onSurfaceVariant)
                Spacer()
                Button(held ? "Held" : "Hold") { workspace.selection.select(route.id, pointId: held ? nil : pointId) }
                    .buttonStyle(.bordered).font(.caption)
            }
            if let p = planned { Text(facts(p)).font(.caption.monospacedDigit()).foregroundStyle(palette.onSurfaceVariant) }
            PlanTextField(label: "Name", shown: point.name ?? "", caps: true) { typed, _ in
                workspace.renamePoint(route.id, pointId, typed)
                return nil
            }
            HStack(alignment: .top, spacing: 8) {
                PlanTextField(label: "Altitude ft \(shown.altitudeRef.uppercased())", shown: shown.altitudeValue) { typed, key in
                    var d = shown
                    d.altitudeValue = typed
                    return workspace.applyPoint(route.id, pointId, typed: d, before: shown, first: first, coalesce: key)
                }
                PlanTextField(label: "Clock (TOT)", placeholder: "HH:MM", shown: shown.clock) { typed, key in
                    var d = shown
                    d.clock = typed
                    return workspace.applyPoint(route.id, pointId, typed: d, before: shown, first: first, coalesce: key)
                }
            }
            if !first {
                HStack(alignment: .top, spacing: 8) {
                    PlanTextField(label: "Speed kt", shown: shown.speedValue) { typed, key in
                        var d = shown
                        d.speedValue = typed
                        return workspace.applyPoint(route.id, pointId, typed: d, before: shown, first: first, coalesce: key)
                    }
                    PlanTextField(label: "Wind from °T", shown: shown.windDir) { typed, key in
                        var d = shown
                        d.windDir = typed
                        return workspace.applyPoint(route.id, pointId, typed: d, before: shown, first: first, coalesce: key)
                    }
                    PlanTextField(label: "Wind kt", shown: shown.windSpeed) { typed, key in
                        var d = shown
                        d.windSpeed = typed
                        return workspace.applyPoint(route.id, pointId, typed: d, before: shown, first: first, coalesce: key)
                    }
                }
            }
        }
        .padding(10)
        .background(palette.surfaceContainerHigh.opacity(held ? 1 : 0.6), in: RoundedRectangle(cornerRadius: 12))
    }

    private func facts(_ p: PlanPoint) -> String {
        var parts: [String] = []
        if let d = p.legDistNm { parts.append("\(RouteWords.oneDecimal(d)) nm") }
        if let c = p.legCourseTrueDeg { parts.append("\(Int64(RouteCalc.jsRound(c)))°T") }
        if let gs = p.legGsKts { parts.append("GS \(Int64(RouteCalc.jsRound(gs)))") }
        if let t = p.legTimeSec { parts.append(RouteCalc.formatDuration(t)) }
        if let msl = p.mslFt { parts.append("\(Int64(RouteCalc.jsRound(msl))) MSL") }
        if let clock = p.clock, !clock.isEmpty { parts.append(clock) }
        return parts.isEmpty ? "Start" : parts.joined(separator: " · ")
    }
}

/// A field of the plan: shows the value in force, follows one changed under it unless something is typed, applies what is typed as it
/// is typed (`apply` answers why not, said under it), and is one undo step for each visit.
struct PlanTextField: View {
    let label: String
    var placeholder = ""
    let shown: String
    var caps = false
    let apply: (String, AnyHashable) -> String?
    @State private var text = ""
    @State private var refusal: String?
    @State private var visit = UUID()
    @FocusState private var focused: Bool
    @Environment(\.palette) private var palette
    @Environment(\.planLocked) private var locked

    init(label: String, placeholder: String = "", shown: String, caps: Bool = false, apply: @escaping (String, AnyHashable) -> String?) {
        self.label = label
        self.placeholder = placeholder
        self.shown = shown
        self.caps = caps
        self.apply = apply
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(palette.onSurfaceVariant)
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospacedDigit())
                .autocorrectionDisabled()
                .textInputAutocapitalization(caps ? .characters : .never)
                .focused($focused)
                .onSubmit { focused = false }
                .disabled(locked)
                .onChange(of: text) { _, typed in
                    guard focused, typed != shown else { return }
                    // A name is applied when the field is left: each keystroke would snap the point to a local point part-way.
                    if caps { return }
                    refusal = apply(typed, visit)
                }
                .onChange(of: focused) { _, now in
                    if now {
                        visit = UUID()
                    } else {
                        if caps, text != shown { refusal = apply(text, visit) }
                        if refusal == nil || text.isEmpty { text = shown }
                    }
                }
                .onChange(of: shown, initial: true) { _, value in if !focused { text = value } }
            if let refusal { Text(refusal).font(.caption2).foregroundStyle(palette.error).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension EnvironmentValues {
    /// The route shown is a read-only pack's, so the plan's fields take no typing.
    @Entry var planLocked = false
}
