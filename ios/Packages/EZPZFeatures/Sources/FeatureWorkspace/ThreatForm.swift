import CoreDocuments
import CoreGeo
import CoreModel
import DesignSystem
import SwiftUI

/// The form for a threat being made or changed (Android's `ThreatFormDialog`): what it is, where it is, each radar, its terrain mask.
/// Nothing is kept until *Add* or *Save*, the place included, so closing it leaves the threat as it was; it asks first when anything was
/// typed or moved. A refusal is words under the bar, in sight however far the form is scrolled.
public struct ThreatForm: View {
    @Bindable var threats: ThreatsWorkspace
    let crosshair: () -> LatLon?
    @State private var askDiscard = false
    @State private var askRemove = false
    @State private var moving = false
    @State private var step = 50.0
    @State private var typedGrid = ""
    @State private var gridRefusal: String?
    @Environment(\.palette) private var palette

    public init(threats: ThreatsWorkspace, crosshair: @escaping () -> LatLon?) {
        self.threats = threats
        self.crosshair = crosshair
    }

    public var body: some View {
        NavigationStack {
            Form {
                if let edit = threats.editing {
                    what(edit)
                    place(edit)
                    ForEach(Array(edit.draft.radars.indices), id: \.self) { radar(edit.draft.radars[$0], $0) }
                    if let id = edit.threat { mask(id) }
                    if edit.threat != nil {
                        Section {
                            Button("Remove this threat", systemImage: "trash", role: .destructive) { askRemove = true }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let words = threats.editing?.error {
                    Banner(words, tone: .error) { threats.editing?.error = nil }
                        .padding(.horizontal, 16).padding(.vertical, 6).background(palette.surface)
                }
            }
            .navigationTitle(threats.editing?.isNew == false ? "Edit threat" : "Add threat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { if threats.editing?.changed == true { askDiscard = true } else { threats.cancelEdit() } }
                        .confirmationDialog(
                            threats.editing?.isNew == true ? "Discard this threat?" : "Discard your changes?", isPresented: $askDiscard,
                            titleVisibility: .visible
                        ) {
                            Button("Discard", role: .destructive) { threats.cancelEdit() }
                            Button("Keep editing", role: .cancel) {}
                        }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(threats.editing?.isNew == false ? "Save" : "Add") { threats.saveEdit() }
                }
            }
        }
        .interactiveDismissDisabled(threats.editing?.changed == true)
        .confirmationDialog("Remove this threat?", isPresented: $askRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let id = threats.editing?.threat { threats.remove(id) } }
            Button("Keep it", role: .cancel) {}
        }
    }

    /// A field of the draft. What is typed puts away the last refusal. Read through `editing`, which is nil while the sheet goes down.
    private func bind<Value>(_ path: WritableKeyPath<ThreatDraft, Value>, _ empty: Value) -> Binding<Value> {
        Binding {
            threats.editing?.draft[keyPath: path] ?? empty
        } set: { value in
            threats.editing?.draft[keyPath: path] = value
            threats.editing?.error = nil
        }
    }

    private func bind<Value>(_ index: Int, _ path: WritableKeyPath<RadarDraft, Value>, _ empty: Value) -> Binding<Value> {
        Binding {
            guard let radars = threats.editing?.draft.radars, radars.indices.contains(index) else { return empty }
            return radars[index][keyPath: path]
        } set: { value in
            guard threats.editing?.draft.radars.indices.contains(index) == true else { return }
            threats.editing?.draft.radars[index][keyPath: path] = value
            threats.editing?.error = nil
        }
    }

    // MARK: What it is

    private func what(_ edit: ThreatEdit) -> some View {
        Section("What it is") {
            HStack(spacing: 12) {
                ThreatSymbol(sidc: edit.draft.milstdId)
                Picker("Symbol", selection: bind(\.milstdId, "")) {
                    let preset = ThreatWords.preset(edit.draft.milstdId)
                    ForEach(SymbolPresets.threats, id: \.sidc) {
                        Text($0.label).tag($0.sidc == preset?.sidc ? edit.draft.milstdId : $0.sidc)
                    }
                    if preset == nil {
                        Text("Custom symbol").tag(edit.draft.milstdId)
                    }
                }
            }
            field("Name", bind(\.name, "")).textInputAutocapitalization(.characters)
            field("MIL-STD symbol ID", bind(\.milstdId, "")).textInputAutocapitalization(.characters).font(.body.monospaced())
            field("Source", bind(\.source, ""))
            LabeledContent("Information") {
                TextField("Information", text: bind(\.information, ""), axis: .vertical).multilineTextAlignment(.trailing)
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        LabeledContent(title) { TextField(title, text: text).multilineTextAlignment(.trailing).autocorrectionDisabled() }
    }

    // MARK: Where it is

    private func place(_ edit: ThreatEdit) -> some View {
        Section("Where it is") {
            VStack(alignment: .leading, spacing: 2) {
                Text(edit.grid).font(.body.monospaced())
                Text(PlaceSearch.formatLatLong(edit.at.lat, edit.at.lon)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
            DisclosureGroup("Move", isExpanded: $moving) {
                NudgePad(step: $step) { threats.formNudge($0, $1) }
                if let at = crosshair() {
                    Text("Crosshair: \(ThreatWords.grid(at))").font(.caption.monospaced()).foregroundStyle(palette.onSurfaceVariant)
                }
                Button("Put at the crosshair", systemImage: "scope") { threats.formToCrosshair(crosshair()) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        TextField("Move to a grid or lat/long", text: $typedGrid)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled().onSubmit(moveToTyped)
                        Button("Go", action: moveToTyped).buttonStyle(.borderless)
                            .disabled(typedGrid.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let gridRefusal { Text(gridRefusal).font(.caption).foregroundStyle(palette.error) }
                }
            }
        }
    }

    private func moveToTyped() {
        gridRefusal = threats.formToText(typedGrid)
        if gridRefusal == nil { typedGrid = "" }
    }

    // MARK: A radar

    private func radar(_ draft: RadarDraft, _ index: Int) -> some View {
        Section("\(draft.label) radar") {
            number("Range (nmi)", bind(index, \.rangeNmi, ""))
            number("Antenna (ft)", bind(index, \.antennaHeightFt, ""))
            Toggle("Antenna height is AGL", isOn: bind(index, \.aglNotMsl, true))
            Toggle("Show the range ring", isOn: bind(index, \.showRangeRings, true))
            Toggle("Show the terrain mask", isOn: bind(index, \.showMask, true))
            ForEach(Array(draft.bandAltitudesFt.indices), id: \.self) { band in
                HStack(spacing: 10) {
                    Toggle("Band \(band + 1)", isOn: bandShown(index, band)).labelsHidden().fixedSize()
                        .accessibilityLabel("Show band \(band + 1)")
                    if draft.base.bands.indices.contains(band) {
                        Circle().fill(Color(hexRGB: draft.base.bands[band].color) ?? .gray).frame(width: 12, height: 12)
                    }
                    number("Band \(band + 1) altitude (ft)", bandAltitude(index, band))
                }
            }
        }
    }

    private func bandShown(_ radar: Int, _ band: Int) -> Binding<Bool> {
        let all = bind(radar, \.bandsViewable, [])
        return Binding {
            all.wrappedValue.indices.contains(band) ? all.wrappedValue[band] : false
        } set: { value in
            if all.wrappedValue.indices.contains(band) { all.wrappedValue[band] = value }
        }
    }

    private func bandAltitude(_ radar: Int, _ band: Int) -> Binding<String> {
        let all = bind(radar, \.bandAltitudesFt, [])
        return Binding {
            all.wrappedValue.indices.contains(band) ? all.wrappedValue[band] : ""
        } set: { value in
            if all.wrappedValue.indices.contains(band) { all.wrappedValue[band] = value }
        }
    }

    private func number(_ title: String, _ text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(title, text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(minWidth: 70)
        }
    }

    // MARK: Its terrain mask

    private func mask(_ id: String) -> some View {
        Section("Terrain mask") {
            let wants = threats.store.entry(id).map { ThreatMasks.wantsMask($0.threat) } ?? false
            let state = threats.masks.state(id)
            Text(maskWords(state, wants: wants)).font(.callout).foregroundStyle(palette.onSurfaceVariant)
            if wants {
                switch state {
                case .off: Button("Show the terrain mask") { threats.masks.show(id) }
                case .ready: Button("Hide the terrain mask") { threats.masks.hide(id) }
                case .failed: Button("Try again") { threats.masks.show(id) }
                case .none, .outOfDate: Button("Work it out now") { threats.masks.show(id) }
                case .working:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Working out the mask…")
                    }
                }
            }
        }
    }

    private func maskWords(_ state: MaskState, wants: Bool) -> String {
        guard wants else { return ThreatMasks.nothingToShow }
        switch state {
        case .failed(let words): return words
        case .off: return "Turned off on this device. It is kept with the threat."
        case .outOfDate: return "The threat has changed since its mask was worked out, so it is not drawn."
        default:
            return
                "What its radars can see over the terrain, worked out by the server from the threat's place and radars, and kept with it."
        }
    }
}
