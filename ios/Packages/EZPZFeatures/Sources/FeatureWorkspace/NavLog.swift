import CoreDocuments
import CoreModel
import CorePlanning
import DesignSystem
import SwiftUI

/// The held route's nav log as a table, the iPad inspector's (the design's IT-Routes, which Android's tablet lacks): a row for each
/// named point, its altitude, speed and wind *to* it and the time from the start, the leg that arrives there and its clock under them.
/// A row holds its point (the map rings it) and opens its values to edit, as the phone's card has them. At the largest text sizes the
/// phone's cards stand in for it, since five columns no longer fit the inspector.
struct NavLogTable: View {
    @Bindable var workspace: RouteWorkspace
    let route: SketchRoute
    let result: PlanResult
    @Environment(\.palette) private var palette

    // The inspector's 320 points: what is left after the four is the point's name (about 54 points, a name of five or six letters).
    static let altWidth = 48.0
    static let speedWidth = 50.0
    static let windWidth = 54.0
    static let timeWidth = 38.0

    var body: some View {
        let points = RouteCalc.planPoints(route.points)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel("Nav log")
                Spacer()
                Text(RouteWords.count(points.count, "point")).font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
            header
            VStack(spacing: 4) {
                ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                    if let id = point.id {
                        NavLogRow(
                            workspace: workspace, route: route, point: point, pointId: id, first: index == 0,
                            planned: result.points.first { $0.id == id })
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Points of \(route.name)")
            if let totals = result.totals {
                Text(
                    "Total \(RouteWords.oneDecimal(totals.distNm)) nm · \(RouteCalc.formatDuration(totals.timeSec))"
                        + (totals.fuelLb.map { " · \(Int64(RouteCalc.jsRound($0))) lb" } ?? "")
                )
                .font(.caption.weight(.semibold).monospacedDigit())
                .padding(.top, 2)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text("Point").frame(maxWidth: .infinity, alignment: .leading)
            Text("Alt").frame(width: Self.altWidth, alignment: .leading)
            Text("Speed").frame(width: Self.speedWidth, alignment: .leading)
            Text("Wind").frame(width: Self.windWidth, alignment: .leading)
            Text("Time").frame(width: Self.timeWidth, alignment: .trailing)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(palette.onSurfaceVariant)
        .padding(.horizontal, 6)
        .accessibilityHidden(true)
    }
}

/// One named point of the nav log: its line, and while it is held, its values to edit.
struct NavLogRow: View {
    @Bindable var workspace: RouteWorkspace
    let route: SketchRoute
    let point: RoutePoint
    let pointId: String
    let first: Bool
    let planned: PlanPoint?
    @Environment(\.palette) private var palette

    var body: some View {
        let held = workspace.selection.held?.routeId == route.id && workspace.selection.held?.pointId == pointId
        let shown = PointDraft.of(route.plan, pointId)
        VStack(alignment: .leading, spacing: 8) {
            Button {
                workspace.selection.select(route.id, pointId: held ? nil : pointId)
            } label: {
                line(shown)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spoken(shown))
            .accessibilityHint(held ? "Closes its values." : "Holds it and opens its values to edit.")
            .accessibilityAddTraits(held ? .isSelected : [])
            if held { editor(shown) }
        }
        .padding(6)
        .background(palette.surfaceContainerHigh.opacity(held ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(held ? palette.accent : .clear, lineWidth: 1.5))
    }

    private var name: String { point.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Point" }

    private func line(_ shown: PointDraft) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(name).font(.caption.weight(.bold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text("\(shown.altitudeValue) \(NavLogWords.altitudeRef(shown.altitudeRef))")
                    .frame(width: NavLogTable.altWidth, alignment: .leading)
                Text(first ? "—" : "\(shown.speedValue) \(NavLogWords.speedType(shown.speedType))")
                    .frame(width: NavLogTable.speedWidth, alignment: .leading)
                Text(first ? "—" : "\(shown.windDir)°/\(shown.windSpeed) kt").frame(width: NavLogTable.windWidth, alignment: .leading)
                Text(RouteCalc.formatDuration(planned?.elapsedSec)).frame(width: NavLogTable.timeWidth, alignment: .trailing)
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            HStack {
                Text(first ? "Start" : NavLogWords.leg(planned)).lineLimit(1)
                Spacer(minLength: 4)
                Text(planned?.clock.flatMap { $0.isEmpty ? nil : $0 } ?? "--:--:--")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(palette.onSurfaceVariant)
        }
        .contentShape(Rectangle())
        .frame(minHeight: 36)
    }

    private func spoken(_ shown: PointDraft) -> String {
        var parts = [name + (first ? ", start" : "")]
        parts.append("altitude \(shown.altitudeValue) feet \(NavLogWords.altitudeRef(shown.altitudeRef))")
        if !first {
            parts.append("speed \(shown.speedValue) knots \(NavLogWords.speedType(shown.speedType))")
            parts.append("wind \(shown.windDir) degrees true at \(shown.windSpeed) knots")
            parts.append("leg \(NavLogWords.leg(planned))")
        }
        parts.append("time \(RouteCalc.formatDuration(planned?.elapsedSec))")
        parts.append(planned?.clock.flatMap { $0.isEmpty ? nil : "clock \($0)" } ?? "clock not set")
        return parts.joined(separator: ", ")
    }

    private func apply(_ change: (inout PointDraft) -> Void, _ shown: PointDraft, _ key: AnyHashable?) -> String? {
        var draft = shown
        change(&draft)
        return workspace.applyPoint(route.id, pointId, typed: draft, before: shown, first: first, coalesce: key)
    }

    @ViewBuilder private func editor(_ shown: PointDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PlanTextField(label: "Name", shown: point.name ?? "", caps: true) { typed, _ in
                workspace.renamePoint(route.id, pointId, typed)
                return nil
            }
            HStack(alignment: .bottom, spacing: 6) {
                PlanTextField(label: "Alt to", shown: shown.altitudeValue) { typed, key in apply({ $0.altitudeValue = typed }, shown, key) }
                ReferenceMenu(
                    label: "Altitude reference for \(name)", value: shown.altitudeRef,
                    choices: [AltitudeSetting.refAgl, AltitudeSetting.refMsl], words: NavLogWords.altitudeRef
                ) { ref in _ = apply({ $0.altitudeRef = ref }, shown, nil) }
            }
            if !first {
                HStack(alignment: .bottom, spacing: 6) {
                    PlanTextField(label: "Speed to", shown: shown.speedValue) { typed, key in apply({ $0.speedValue = typed }, shown, key) }
                    ReferenceMenu(
                        label: "Speed reference for \(name)", value: shown.speedType,
                        choices: [Airspeed.typeGround, Airspeed.typeIndicated, Airspeed.typeTrue], words: NavLogWords.speedType
                    ) { type in _ = apply({ $0.speedType = type }, shown, nil) }
                }
                HStack(alignment: .top, spacing: 6) {
                    PlanTextField(label: "Wind °T", shown: shown.windDir) { typed, key in apply({ $0.windDir = typed }, shown, key) }
                    PlanTextField(label: "KT", shown: shown.windSpeed) { typed, key in apply({ $0.windSpeed = typed }, shown, key) }
                }
            }
            PlanTextField(label: "Clock (TOT)", placeholder: "HH:MM", shown: shown.clock) { typed, key in
                apply({ $0.clock = typed }, shown, key)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Edit \(name)")
    }
}

/// A reference beside its value (AGL or MSL, GS, IAS or TAS), chosen from a menu.
private struct ReferenceMenu: View {
    let label: String
    let value: String
    let choices: [String]
    let words: (String) -> String
    let choose: (String) -> Void

    var body: some View {
        Menu {
            ForEach(choices, id: \.self) { choice in
                Button {
                    choose(choice)
                } label: {
                    if choice.lowercased() == value.lowercased() {
                        Label(words(choice), systemImage: "checkmark")
                    } else {
                        Text(words(choice))
                    }
                }
            }
        } label: {
            Text(words(value)).font(.callout.weight(.semibold)).frame(minWidth: 44, minHeight: 34)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("\(label), \(words(value))")
        .accessibilityHint("Changes it.")
    }
}

enum NavLogWords {
    static func altitudeRef(_ ref: String) -> String { ref.lowercased() == AltitudeSetting.refMsl ? "MSL" : "AGL" }

    static func speedType(_ type: String) -> String {
        switch type.lowercased() {
        case Airspeed.typeIndicated, "ias": return "IAS"
        case Airspeed.typeTrue, "tas": return "TAS"
        default: return "GS"
        }
    }

    /// "0.8 nm · 096°T · 100 kt": the leg that arrives at a point.
    static func leg(_ p: PlanPoint?) -> String {
        guard let p else { return "" }
        var parts: [String] = []
        if let d = p.legDistNm { parts.append("\(RouteWords.oneDecimal(d)) nm") }
        if let c = p.legCourseTrueDeg { parts.append("\(RouteDoghouses.courseText(c))°T") }
        if let gs = p.legGsKts { parts.append("\(Int64(RouteCalc.jsRound(gs))) kt") }
        return parts.joined(separator: " · ")
    }
}
