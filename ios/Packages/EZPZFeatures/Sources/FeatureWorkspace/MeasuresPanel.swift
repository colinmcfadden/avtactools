import CoreDocuments
import CoreGeo
import CoreModel
import DesignSystem
import SwiftUI

/// The Routes panel's *Control measures* (the web's `MeasuresCard`, `FlotRow`, `PhaseLineRow`): FLOTs and phase lines are no route
/// set's, so they are drawn from here and listed apart, each set of them with its lines (a FLOT flipped or removed, a phase line
/// renamed or removed), closed or deleted, and the saved ones not open offered from the Library.
public struct MeasuresSection: View {
    @Bindable var workspace: MeasuresWorkspace
    @State private var renamingLine: MeasureLine?
    @State private var renamingSet: MeasuresSet?
    @State private var typed = ""
    @State private var confirmDelete: MeasuresSet?
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack

    public init(workspace: MeasuresWorkspace) { self.workspace = workspace }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel("Control measures")
                Spacer()
                Menu {
                    Button("Draw a FLOT", systemImage: "scribble") { start(.flot) }
                    Button("Draw a phase line", systemImage: "line.diagonal") { start(.phaseLine) }
                } label: {
                    Label("Draw", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .disabled(workspace.draft != nil || pack?.lock != nil || pack?.loaded == false)
            }
            if let words = workspace.error {
                Banner(words, tone: .error) { workspace.error = nil }
            }
            ForEach(workspace.sets) { set in card(set) }
            let saved = pack != nil ? [] : workspace.library.filter { s in !workspace.sets.contains { $0.id == s.uuid } }
            ForEach(saved) { s in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name).font(.body.weight(.medium))
                        Text("Control measures · in the Library").font(.caption).foregroundStyle(palette.onSurfaceVariant)
                    }
                    Spacer()
                    Button("Open") { Task { await workspace.open(s.uuid) } }.buttonStyle(.bordered)
                }
            }
            if workspace.sets.isEmpty && saved.isEmpty {
                Text("A FLOT or a phase line belongs to no route set: the first one drawn makes a set of control measures of its own.")
                    .font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert(
            "Rename the phase line", isPresented: Binding(get: { renamingLine != nil }, set: { if !$0 { renamingLine = nil } }),
            presenting: renamingLine
        ) { line in
            TextField("Name", text: $typed).textInputAutocapitalization(.characters)
            Button("Rename") { Task { await workspace.renameLine(held(line), to: typed) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("What follows PL, at most 24 characters.")
        }
        .alert(
            "Rename", isPresented: Binding(get: { renamingSet != nil }, set: { if !$0 { renamingSet = nil } }), presenting: renamingSet
        ) { set in
            TextField("Name", text: $typed).textInputAutocapitalization(.characters)
            Button("Rename") { Task { workspace.error = await workspace.rename(set.id, to: typed) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            confirmDelete.map { pack == nil ? "Delete \($0.name)?" : "Remove \($0.name) from the pack?" } ?? "",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible,
            presenting: confirmDelete
        ) { set in
            Button(pack == nil ? "Delete" : "Remove from pack", role: .destructive) { Task { await workspace.delete(set.id) } }
            Button("Keep them", role: .cancel) {}
        } message: { _ in
            Text(
                pack == nil
                    ? "Every FLOT and phase line in it is deleted from the Library on every device. This cannot be undone."
                    : "Every FLOT and phase line in it goes for everyone in the pack.")
        }
    }

    private func start(_ kind: LineKind) {
        if let refusal = workspace.start(kind) { workspace.error = refusal }
    }

    private func held(_ line: MeasureLine) -> HeldLine { HeldLine(setId: line.setId, kind: line.kind, lineId: line.lineId) }

    private func card(_ set: MeasuresSet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(set.name).font(.headline).lineLimit(2)
                Spacer()
                Menu {
                    if pack?.item(of: set.id) != nil {
                        PackItemItems(id: set.id) { workspace.close(set.id) }
                        if pack?.lock == nil {
                            Button("Remove from pack…", systemImage: "trash", role: .destructive) { confirmDelete = set }
                        }
                    } else {
                        Button("Rename…", systemImage: "pencil") {
                            typed = set.name
                            renamingSet = set
                        }
                        AddToPackItems(kind: .route, record: set.id, name: set.name)
                        Button("Close", systemImage: "xmark") { workspace.close(set.id) }
                        Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = set }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("More for \(set.name)")
            }
            if set.lines.isEmpty {
                Text("No lines in it.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
            ForEach(set.lines) { line in lineRow(line) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(palette.surfaceContainer))
    }

    private func lineRow(_ line: MeasureLine) -> some View {
        let isHeld = workspace.held == held(line)
        return HStack(spacing: 10) {
            Capsule()
                .fill(line.kind == .flot ? MeasuresOverlayColors.blue : MeasuresOverlayColors.black)
                .overlay { if line.kind == .phaseLine { Capsule().stroke(.white, lineWidth: 1.5) } }
                .frame(width: 22, height: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(line.label).font(.body.weight(isHeld ? .semibold : .medium))
                Text((line.kind == .flot ? "" : "Phase line · ") + "\(RouteWords.oneDecimal(line.lengthKm)) km")
                    .font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
            Spacer(minLength: 4)
            if pack?.locks(line.setId) != nil {
                EmptyView()
            } else if line.kind == .flot {
                Button("Flip", systemImage: "arrow.left.arrow.right") { Task { await workspace.flip(held(line)) } }
                    .buttonStyle(.bordered).accessibilityLabel("Flip the scallops of this FLOT to the other side")
            } else {
                Button {
                    typed = PhaseLineWords.name(line)
                    renamingLine = line
                } label: {
                    Image(systemName: "pencil").frame(width: 28, height: 28)
                }
                .buttonStyle(.bordered).accessibilityLabel("Rename \(line.label)")
            }
            if pack?.locks(line.setId) == nil {
                Button(role: .destructive) {
                    Task { await workspace.deleteLine(held(line)) }
                } label: {
                    Image(systemName: "trash").frame(width: 28, height: 28)
                }
                .buttonStyle(.bordered).accessibilityLabel("Remove \(line.label)")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { workspace.held = isHeld ? nil : held(line) }
    }
}

enum MeasuresOverlayColors {
    static let blue = Color(red: 0x2F / 255, green: 0x8F / 255, blue: 1)
    static let black = Color(red: 0x0B / 255, green: 0x0F / 255, blue: 0x14 / 255)
}

enum PhaseLineWords {
    /// What follows PL in a phase line's label.
    static func name(_ line: MeasureLine) -> String {
        line.label.hasPrefix("PL ") ? String(line.label.dropFirst(3)) : ""
    }
}

/// Over the map while a FLOT or a phase line is drawn (*Add here*, *Undo*, *Cancel*, *Finish*, a phase line asked its name as it is
/// finished, an unused phonetic one offered), and while one is held (*Flip* or *Rename*, *Delete*, and *Done*; a long press on one of its
/// points moves it).
public struct MeasureMapBar: View {
    @Bindable var workspace: MeasuresWorkspace
    let crosshair: () -> LatLon?
    @State private var naming = false
    @State private var typed = ""
    @State private var refusal: String?
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack

    public init(workspace: MeasuresWorkspace, crosshair: @escaping () -> LatLon?) {
        self.workspace = workspace
        self.crosshair = crosshair
    }

    public var body: some View {
        Group {
            if let draft = workspace.draft {
                drawing(draft)
            } else if let line = workspace.heldLine {
                held(line)
            }
        }
        .padding(12)
        .frame(maxWidth: 520)
        .alert("Name the phase line", isPresented: $naming) {
            TextField("Name", text: $typed).textInputAutocapitalization(.characters)
            Button("Finish") { Task { refusal = await workspace.finish(name: typed) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It is labelled PL and this name at each end.")
        }
    }

    private func drawing(_ draft: LineDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drawing a \(draft.kind.noun) · \(RouteWords.count(draft.points.count, "point"))").font(.callout.weight(.semibold))
            Text(refusal ?? "Tap the map for each point, or put one at the crosshair.").font(.caption)
                .foregroundStyle(refusal == nil ? palette.onSurfaceVariant : palette.error)
            BarRow {
                BarButton(title: "Add here", symbol: "plus.viewfinder", prominent: false, role: nil) {
                    if let at = crosshair() { workspace.add(at) }
                }
                BarButton(title: "Undo", symbol: "arrow.uturn.backward", prominent: false, role: nil) { workspace.removeLast() }
                    .disabled(draft.points.isEmpty)
                BarButton(title: "Cancel", symbol: "xmark", prominent: false, role: nil) {
                    refusal = nil
                    workspace.cancel()
                }
                BarButton(title: "Finish", symbol: "checkmark", prominent: true, role: nil) {
                    refusal = nil
                    if draft.kind == .phaseLine {
                        typed = workspace.nextPhaseLineName
                        naming = true
                    } else {
                        Task { refusal = await workspace.finish() }
                    }
                }
                .disabled(!draft.canFinish)
            }
        }
        .barCard()
    }

    private func held(_ line: MeasureLine) -> some View {
        let held = HeldLine(setId: line.setId, kind: line.kind, lineId: line.lineId)
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(line.label).font(.callout.weight(.semibold))
                Text(
                    "\(line.kind == .flot ? "FLOT" : "Phase line") · \(RouteWords.oneDecimal(line.lengthKm)) km · \(pack?.locks(line.setId) == nil ? "press and drag a point to move it" : pack?.lock?.short ?? "")"
                )
                .font(.caption).foregroundStyle(palette.onSurfaceVariant).lineLimit(2)
            }
            BarRow {
                if pack?.locks(line.setId) != nil {
                    EmptyView()
                } else if line.kind == .flot {
                    BarButton(title: "Flip", symbol: "arrow.left.arrow.right", prominent: false, role: nil) {
                        Task { await workspace.flip(held) }
                    }
                } else {
                    BarButton(title: "Rename", symbol: "pencil", prominent: false, role: nil) {
                        typed = PhaseLineWords.name(line)
                        renaming = true
                    }
                }
                if pack?.locks(line.setId) == nil {
                    BarButton(title: "Delete", symbol: "trash", prominent: false, role: .destructive) {
                        Task { await workspace.deleteLine(held) }
                    }
                }
                BarButton(title: "Done", symbol: "checkmark", prominent: true, role: nil) { workspace.held = nil }
            }
        }
        .barCard()
        .alert("Rename the phase line", isPresented: $renaming) {
            TextField("Name", text: $typed).textInputAutocapitalization(.characters)
            Button("Rename") { Task { await workspace.renameLine(held, to: typed) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    @State private var renaming = false
}
