import CoreDocuments
import CoreModel
import CorePlanning
import DesignSystem
import SwiftUI

/// The two things asked about a route from the Routes panel (the web's `RouteSetDialogs`): which set to move it to (one open now, or a
/// new one named here), and which route of its set to join onto its end.
struct MoveRouteSheet: View {
    let route: SketchRoute
    let fromName: String
    let destinations: [OpenRouteSet]
    let suggestedName: String
    let onMove: (RouteWorkspace.MoveDestination) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var chosen: String?
    @State private var name = ""
    @State private var refusal: String?
    @FocusState private var naming: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("It leaves \(fromName) and keeps its points, its plan and its colour.")
                        .font(.callout).foregroundStyle(palette.onSurfaceVariant)
                    ForEach(destinations, id: \.id) { set in
                        ChoiceRow(
                            title: set.name, text: RouteWords.count(set.routeCount, "route"), chosen: chosen == set.id
                        ) { chosen = set.id }
                    }
                    ChoiceRow(title: "A new route set", text: "Made now, with this route in it.", chosen: chosen == nil) {
                        chosen = nil
                        naming = true
                    }
                    if chosen == nil {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Name of the new set").font(.caption.weight(.semibold))
                            TextField("Name", text: $name)
                                .textFieldStyle(.roundedBorder)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .focused($naming)
                                .submitLabel(.done)
                                .onSubmit(submit)
                                .onChange(of: name) { refusal = nil }
                            if let refusal { Text(refusal).font(.caption).foregroundStyle(palette.error) }
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(16)
            }
            .navigationTitle("Move \(route.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Move", action: submit) }
            }
        }
        .onAppear {
            chosen = destinations.first?.id
            name = suggestedName
        }
    }

    private func submit() {
        if let chosen {
            onMove(.set(chosen))
            return dismiss()
        }
        let typed = RouteSetNames.clean(name)
        if typed.isEmpty {
            refusal = "Give the new set a name."
            naming = true
            return
        }
        onMove(.newSet(typed))
        dismiss()
    }
}

struct CombineRoutesSheet: View {
    let route: SketchRoute
    let others: [SketchRoute]
    let onCombine: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var chosen: String?

    var body: some View {
        let other = others.first { $0.id == chosen }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(
                        "The route you choose is added after \(route.name)'s last point. The one route keeps \(route.name)'s name and colour."
                    )
                    .font(.callout).foregroundStyle(palette.onSurfaceVariant)
                    ForEach(others, id: \.id) { candidate in
                        ChoiceRow(
                            title: candidate.name,
                            text: RouteWords.meta(candidate)
                                + (RouteSetOps.meet(route, candidate) ? " · begins where \(route.name) ends" : ""),
                            chosen: chosen == candidate.id, swatch: Color(hexRGB: candidate.color) ?? .gray
                        ) { chosen = candidate.id }
                    }
                    if let other {
                        let total = route.points.count + other.points.count - (RouteSetOps.meet(route, other) ? 1 : 0)
                        Text("\(RouteWords.count(total, "point")) in all. Undo takes it back.")
                            .font(.caption).foregroundStyle(palette.onSurfaceVariant)
                    }
                }
                .padding(16)
            }
            .navigationTitle("Combine routes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Combine") {
                        if let chosen { onCombine(chosen) }
                        dismiss()
                    }
                    .disabled(other == nil)
                }
            }
        }
        .onAppear {
            // The route that begins where this one ends is the likely one.
            chosen = (others.first { RouteSetOps.meet(route, $0) } ?? others.first)?.id
        }
    }
}

/// One choice of several: a radio's mark, its title and a line under it.
private struct ChoiceRow: View {
    let title: String
    let text: String
    let chosen: Bool
    var swatch: Color?
    let choose: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(chosen ? palette.accent : palette.onSurfaceVariant)
                if let swatch { Circle().fill(swatch).frame(width: 12, height: 12).padding(.top, 4) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold))
                    Text(text).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(minHeight: Metrics.touchTarget)
            .background(
                RoundedRectangle(cornerRadius: 12).strokeBorder(chosen ? palette.accent : palette.outlineVariant, lineWidth: chosen ? 2 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
    }
}

extension SketchRoute: @retroactive Identifiable {}
