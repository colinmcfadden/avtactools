import CoreDocuments
import CoreGeo
import CoreModel
import CorePlanning
import CoreSymbols
import DesignSystem
import SwiftUI

/// The open LZ/PZ's plan (Android's plan page; on an iPad the inspector's): the tools, the mission aircraft, undo and redo, the
/// separation alerts, the graphics placed, and the held one's inspector.
public struct LzPlan: View {
    @Bindable var workspace: LzWorkspace
    let crosshair: () -> LatLon?
    @State private var building: UnitDraft?
    @State private var askClear = false
    @State private var aircraftOpen = false
    @Environment(\.palette) private var palette
    @Environment(\.undoAcross) private var undoAcross
    @Environment(\.pack) private var pack

    public init(workspace: LzWorkspace, crosshair: @escaping () -> LatLon?) {
        self.workspace = workspace
        self.crosshair = crosshair
    }

    private var editor: GraphicsEditor { workspace.editor }

    public var body: some View {
        let locked = pack?.locks(workspace.session.activeId)
        VStack(alignment: .leading, spacing: 14) {
            if locked != nil, let words = pack?.lock?.pane {
                Label(words, systemImage: "lock.fill").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
            if let words = editor.error ?? workspace.placement.error {
                Banner(words, tone: .error) {
                    editor.dismissError()
                    workspace.placement.dismissError()
                }
            }
            aircraftRow
            SectionLabel("Tools")
            tools.disabled(locked != nil)
            if let building, locked == nil, editor.inspector?.kind != .unit {
                UnitBuilder(draft: building, applying: false) { draft in
                    editor.addUnit(draft, at: crosshair())
                    self.building = nil
                } cancel: {
                    self.building = nil
                }
            }
            undoRow.disabled(locked != nil)
            ForEach(editor.alerts, id: \.self) { Banner($0, tone: .warning) }
            if let inspector = editor.inspector {
                SectionLabel("Held")
                InspectorView(workspace: workspace, inspector: inspector, crosshair: crosshair)
                    .id(inspector.ref)
                    .disabled(locked != nil)
            }
            if !editor.rows.isEmpty {
                SectionLabel("Placed")
                ForEach(editor.rows) { row in
                    Button {
                        editor.toggle(row.ref)
                    } label: {
                        HStack {
                            Image(systemName: ToolGlyph.symbol(row.kind)).frame(width: 24)
                                .foregroundStyle(row.warning ? palette.error : palette.onSurfaceVariant)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title).font(.callout.weight(.semibold))
                                if let detail = [row.grid, row.detail].compactMap({ $0 }).first {
                                    Text(detail).font(.caption.monospaced()).foregroundStyle(palette.onSurfaceVariant)
                                }
                            }
                            Spacer()
                            if row.selected { Image(systemName: "checkmark").foregroundStyle(palette.accent) }
                        }
                        .frame(minHeight: Metrics.touchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(row.selected ? .isSelected : [])
                }
            }
        }
        .sheet(isPresented: $aircraftOpen) { AircraftPage(profiles: workspace.aircraft) }
        .confirmationDialog("Draw a new boundary?", isPresented: $askClear, titleVisibility: .visible) {
            Button("Draw boundary", role: .destructive) { startBoundary() }
            Button("Keep the analysis", role: .cancel) {}
        } message: {
            Text(
                "Drawing a boundary clears this LZ/PZ's analysis. Its graphics stay, but need an analysis again before they can be changed."
            )
        }
    }

    private var aircraftRow: some View {
        HStack {
            Image(systemName: "airplane").foregroundStyle(palette.onSurfaceVariant)
            Menu {
                ForEach(workspace.aircraft.entries.filter(\.usable)) { entry in
                    Button {
                        _ = workspace.aircraft.select(entry.profile.slug)
                    } label: {
                        if entry.profile.slug == workspace.aircraft.active.slug {
                            Label(entry.profile.designation, systemImage: "checkmark")
                        } else {
                            Text(entry.profile.designation)
                        }
                    }
                }
                Divider()
                Button("Aircraft profiles…", systemImage: "list.bullet") { aircraftOpen = true }
            } label: {
                HStack(spacing: 4) {
                    Text("Mission aircraft: \(workspace.aircraft.active.designation)").font(.callout.weight(.semibold))
                    Image(systemName: "chevron.down").font(.caption.weight(.bold))
                }
                .frame(minHeight: Metrics.touchTarget)
            }
            Spacer()
        }
    }

    private var tools: some View {
        let analysed = workspace.session.active?.canEditGraphics == true
        let placing = workspace.placement.placing?.tool
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
            ToolTile(title: "Draw LZ", symbol: "pencil.and.outline", on: workspace.boundary.draft != nil, enabled: true) {
                if workspace.boundary.startWouldClearAnalysis { askClear = true } else { startBoundary() }
            }
            ForEach(PlaceTool.allCases, id: \.self) { tool in
                ToolTile(title: ToolGlyph.title(tool), symbol: ToolGlyph.symbol(tool), on: placing == tool, enabled: analysed) {
                    if placing == tool { workspace.placement.finish() } else { workspace.placement.begin(tool) }
                }
            }
            ToolTile(title: "Unit", symbol: "shield.lefthalf.filled", on: building != nil, enabled: analysed) {
                building = building == nil ? UnitDraft() : nil
            }
            ToolTile(title: "Backstop", symbol: ToolGlyph.backstopSymbol, on: workspace.backstop.draft != nil, enabled: analysed) {
                if let why = workspace.toggleBackstop() { workspace.error = why }
            }
        }
    }

    private func startBoundary() {
        if let why = workspace.boundary.start() { workspace.error = why }
    }

    @ViewBuilder private var undoRow: some View {
        if let undoAcross {
            UndoRow(undo: undoAcross)
        } else {
            HStack {
                Button {
                    editor.undo()
                } label: {
                    Label(UndoRow.words("Undo", workspace.session.undoLabel), systemImage: "arrow.uturn.backward")
                }
                .disabled(workspace.session.undoDepth == 0)
                Spacer()
                Button {
                    editor.redo()
                } label: {
                    Label("Redo", systemImage: "arrow.uturn.forward")
                }
                .disabled(workspace.session.redoDepth == 0)
            }
            .buttonStyle(.bordered)
            .font(.callout)
        }
    }
}

/// A tool's tile: its symbol and name, marked while its mode is on.
struct ToolTile: View {
    let title: String
    let symbol: String
    let on: Bool
    let enabled: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                Text(title).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .foregroundStyle(on ? palette.onPrimary : palette.onSurface)
            .background(on ? palette.primary : palette.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(enabled ? (on ? "On: tap the map to place. Tap again to finish." : "") : "Analyze the LZ/PZ first")
    }
}

enum ToolGlyph {
    static func title(_ tool: PlaceTool) -> String {
        switch tool {
        case .helicopter: "Helicopter"
        case .pzMarker: "PZ marker"
        case .sectorOfFire: "Sector of fire"
        case .goAroundLeft: "Go-around left"
        case .goAroundRight: "Go-around right"
        }
    }

    static func symbol(_ tool: PlaceTool) -> String {
        switch tool {
        case .helicopter: "fan.ceiling"
        case .pzMarker: "arrow.up.circle"
        case .sectorOfFire: "triangle.lefthalf.filled"
        case .goAroundLeft: "arrow.uturn.left"
        case .goAroundRight: "arrow.uturn.right"
        }
    }

    static func symbol(_ kind: GraphicKind) -> String {
        switch kind {
        case .helicopter: "fan.ceiling"
        case .pzMarker: "arrow.up.circle"
        case .sectorOfFire: "triangle.lefthalf.filled"
        case .goAround: "arrow.uturn.left"
        case .doghouse: "house"
        case .unit: "shield.lefthalf.filled"
        case .backstop: backstopSymbol
        }
    }

    /// A line with an arrow back from it, as the web's `BackstopGlyph` draws one.
    static let backstopSymbol = "arrow.down.to.line"
}

/// The held graphic's inspector: where it is (a nudge in feet, the crosshair, a grid typed), how it faces, and what its kind has.
struct InspectorView: View {
    let workspace: LzWorkspace
    let inspector: Inspector
    let crosshair: () -> LatLon?
    @State private var step = 50.0
    @State private var typedGrid = ""
    @State private var heading = ""
    @State private var name = ""
    @State private var nameRefusal: String?
    @State private var unit: UnitDraft?
    @Environment(\.palette) private var palette

    private var editor: GraphicsEditor { workspace.editor }
    private var named: Bool { !(inspector.name ?? "").isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(inspector.title).font(.headline)
            if let grid = inspector.grid {
                Text(grid).font(.callout.monospaced()).textSelection(.enabled)
            }
            if inspector.kind == .helicopter {
                HStack {
                    TextField("Name, such as CHALK 1", text: $name)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder).submitLabel(.done)
                        .onSubmit {
                            nameRefusal = editor.setAircraftName(name, on: GraphicOf(diagramId: inspector.diagramId, ref: inspector.ref))
                        }
                    Button(named ? "Rename" : "Set name") {
                        nameRefusal = editor.setAircraftName(name, on: GraphicOf(diagramId: inspector.diagramId, ref: inspector.ref))
                    }
                    .buttonStyle(.bordered)
                }
                if named {
                    Button("Remove name") {
                        _ = editor.setAircraftName("", on: GraphicOf(diagramId: inspector.diagramId, ref: inspector.ref))
                    }
                    .font(.callout)
                }
                if let nameRefusal { Text(nameRefusal).font(.caption).foregroundStyle(palette.error) }
            }
            NudgePad(step: $step) { north, east in editor.nudge(northFt: north, eastFt: east) }
            HStack {
                Button("Put at the crosshair") { editor.moveToCrosshair(crosshair()) }.buttonStyle(.bordered)
            }
            HStack {
                TextField("Grid or coordinate", text: $typedGrid)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder).submitLabel(.go)
                    .onSubmit { editor.moveTo(text: typedGrid) }
                Button("Go") { editor.moveTo(text: typedGrid) }.buttonStyle(.bordered).disabled(typedGrid.isEmpty)
            }
            if let rotation = inspector.rotation {
                TurnRow(rotation: rotation) { editor.rotate(by: $0) }
                HStack {
                    TextField("Heading", text: $heading).keyboardType(.numbersAndPunctuation).textFieldStyle(.roundedBorder)
                        .onSubmit(setHeading)
                    Button("Set heading", action: setHeading).buttonStyle(.bordered)
                }
            }
            if let reach = inspector.reachFt {
                HStack {
                    Text("Reach \(reach) ft").font(.callout)
                    Spacer()
                    Button("−\(Int(step))") { editor.changeReach(byFt: -step) }.buttonStyle(.bordered)
                    Button("+\(Int(step))") { editor.changeReach(byFt: step) }.buttonStyle(.bordered)
                }
                Button("Tip to the crosshair") { editor.tipToCrosshair(crosshair()) }.buttonStyle(.bordered)
            }
            if let direction = inspector.direction {
                Picker("Side", selection: Binding(get: { direction }, set: { editor.setDirection($0) })) {
                    Text("Left").tag("left")
                    Text("Right").tag("right")
                }
                .pickerStyle(.segmented)
            }
            if let fields = inspector.doghouse {
                DoghouseForm(editor: editor, fields: fields, on: GraphicOf(diagramId: inspector.diagramId, ref: inspector.ref))
            }
            if let current = inspector.unit {
                UnitBuilder(draft: unit ?? current, applying: true) { draft in
                    editor.updateUnit(draft, from: current)
                    unit = nil
                } cancel: {
                    unit = nil
                }
            }
            Button(role: .destructive) {
                editor.delete()
            } label: {
                Label("Delete", systemImage: "trash").frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.bordered)
        }
        .padding(14)
        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: Metrics.radiusLG))
        .onAppear {
            name = inspector.name ?? ""
            heading =
                inspector.rotation.map { String(Int(($0.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360))) }
                ?? ""
        }
    }

    private func setHeading() {
        guard let degrees = Double(heading.trimmingCharacters(in: .whitespaces)), degrees.isFinite else {
            workspace.error = "Enter a heading in degrees, such as 270."
            return
        }
        editor.setRotation(degrees, on: GraphicOf(diagramId: inspector.diagramId, ref: inspector.ref))
    }
}

/// Four arrows that move the held thing north, south, east or west by the step chosen (10, 50 or 200 ft): gloves cannot drag it to
/// the foot.
struct NudgePad: View {
    @Binding var step: Double
    let move: (Double, Double) -> Void

    var body: some View {
        // The step beside the arrows where they leave it room, else under them: the iPad's 320-point inspector, with its padding and
        // a card's, cannot hold the bordered arrows and the wheel side by side (the wheel was cut off on the iPad mini).
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                arrows
                Picker("Step", selection: $step) { steps }.pickerStyle(.inline).labelsHidden().frame(width: 110)
            }
            VStack(alignment: .leading, spacing: 8) {
                arrows
                Picker("Step", selection: $step) { steps }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 240)
            }
        }
    }

    private var arrows: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow {
                Color.clear.frame(width: 48, height: 48)
                arrow("arrow.up", "North") { move(step, 0) }
                Color.clear.frame(width: 48, height: 48)
            }
            GridRow {
                arrow("arrow.left", "West") { move(0, -step) }
                Color.clear.frame(width: 48, height: 48)
                arrow("arrow.right", "East") { move(0, step) }
            }
            GridRow {
                Color.clear.frame(width: 48, height: 48)
                arrow("arrow.down", "South") { move(-step, 0) }
                Color.clear.frame(width: 48, height: 48)
            }
        }
    }

    @ViewBuilder private var steps: some View {
        Text("10 ft").tag(10.0)
        Text("50 ft").tag(50.0)
        Text("200 ft").tag(200.0)
    }

    private func arrow(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .bold)).frame(width: 48, height: 48)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("Move \(Int(step)) feet \(name.lowercased())")
    }
}

/// Turning by a degree or fifteen either way.
struct TurnRow: View {
    let rotation: Double
    let turn: (Double) -> Void

    var body: some View {
        // The heading beside the buttons where they fit, else above them: a button's words are never broken (in the iPad's narrow
        // inspector "−15°" stood one character to a line).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                heading
                Spacer(minLength: 0)
                buttons
            }
            VStack(alignment: .leading, spacing: 6) {
                heading
                HStack(spacing: 6) { buttons }
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 6) {
            Image(systemName: "safari").accessibilityHidden(true)
            Text("\(Int(((rotation.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)))°").font(
                .callout.monospacedDigit()
            )
            .frame(minWidth: 44, alignment: .leading)
        }
    }

    @ViewBuilder private var buttons: some View {
        ForEach([-15.0, -1, 1, 15], id: \.self) { d in
            Button(d > 0 ? "+\(Int(d))°" : "−\(Int(-d))°") { turn(d) }
                .buttonStyle(.bordered)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(d > 0 ? "Turn right \(Int(d)) degrees" : "Turn left \(Int(-d)) degrees")
        }
    }
}

/// A doghouse's fields, each taken on Return or as it is left, refused in its own words.
struct DoghouseForm: View {
    let editor: GraphicsEditor
    let fields: DoghouseFields
    let on: GraphicOf
    @State private var label = ""
    @State private var time = ""
    @State private var distance = ""
    @State private var airspeed = ""
    @State private var refusal: String?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let feeds = fields.feeds { Text(feeds).font(.caption).foregroundStyle(palette.onSurfaceVariant) }
            field("Label", $label) { editor.setDoghouseLabel($0, on: on) }
            field("Time (mm+ss)", $time) { editor.setDoghouseTime($0, on: on) }
            field("Distance (km)", $distance) { editor.setDoghouseDistance($0, on: on) }
            field("Airspeed (kt)", $airspeed) { editor.setDoghouseAirspeed($0, on: on) }
            if let refusal { Text(refusal).font(.caption).foregroundStyle(palette.error) }
        }
        .onAppear(perform: fill)
        .onChange(of: fields) { fill() }
    }

    private func fill() {
        label = fields.label
        time = fields.time
        distance = fields.distanceKm
        airspeed = fields.airspeedKts
    }

    private func field(_ title: String, _ text: Binding<String>, _ apply: @escaping (String) -> String?) -> some View {
        LabeledContent(title) {
            TextField(title, text: text)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
                .submitLabel(.done)
                .onSubmit { refusal = apply(text.wrappedValue) }
        }
        .font(.callout)
    }
}

/// The unit builder: affiliation, function, echelon and the two labels, with milsymbol's picture of what they make.
struct UnitBuilder: View {
    @State var draft: UnitDraft
    let applying: Bool
    let done: (UnitDraft) -> Void
    let cancel: () -> Void
    @State private var preview: RenderedSymbol?
    @State private var previewWords: String?
    @Environment(\.displayScale) private var scale
    @Environment(\.palette) private var palette

    init(draft: UnitDraft, applying: Bool, done: @escaping (UnitDraft) -> Void, cancel: @escaping () -> Void) {
        _draft = State(initialValue: draft)
        self.applying = applying
        self.done = done
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Text(applying ? "Its symbol" : "New unit").font(.callout.weight(.semibold))
                Spacer()
                Group {
                    if let preview {
                        Image(decorative: preview.image, scale: preview.scale)
                    } else {
                        Text(previewWords ?? "…").font(.caption).foregroundStyle(palette.onSurfaceVariant)
                    }
                }
                .frame(minWidth: 60, minHeight: 50)
                .accessibilityHidden(true)
            }
            Picker("Affiliation", selection: $draft.affiliation) {
                ForEach(SymbolPresets.affiliations, id: \.id) { Text($0.label).tag($0.id) }
            }
            Picker("Function", selection: $draft.functionId) {
                ForEach(SymbolPresets.unitFunctions, id: \.functionId) { Text($0.label).tag($0.functionId) }
                if !SymbolPresets.unitFunctions.contains(where: { $0.functionId == draft.functionId }) {
                    Text("Other (\(draft.functionId))").tag(draft.functionId)
                }
            }
            Picker("Echelon", selection: $draft.echelon) {
                ForEach(SymbolPresets.echelons, id: \.code) { Text($0.label).tag($0.code) }
            }
            TextField("Unique designation", text: $draft.uniqueDesignation)
                .textInputAutocapitalization(.characters).autocorrectionDisabled().textFieldStyle(.roundedBorder)
            TextField("Higher formation", text: $draft.higherFormation)
                .textInputAutocapitalization(.characters).autocorrectionDisabled().textFieldStyle(.roundedBorder)
            HStack {
                Button(applying ? "Apply" : "Add at the crosshair") { done(draft) }.buttonStyle(.borderedProminent)
                Button("Cancel", action: cancel).buttonStyle(.bordered)
            }
        }
        .font(.callout)
        .padding(12)
        .background(palette.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 12))
        .task(id: draft) {
            let spec = SymbolSpec(sidc: draft.sidc, uniqueDesignation: draft.uniqueDesignation, higherFormation: draft.higherFormation)
            switch await SymbolRenderer.shared.render(spec, scale: scale) {
            case .drawn(let symbol):
                preview = symbol
                previewWords = nil
            case .invalid:
                preview = nil
                previewWords = "No symbol for that code"
            case .unavailable:
                preview = nil
                previewWords = "Symbol not drawn"
            }
        }
    }
}
