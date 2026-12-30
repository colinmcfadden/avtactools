import CoreDocuments
import CoreFormats
import CoreGeo
import CoreModel
import CoreSymbols
import DesignSystem
import SwiftUI

/// The Threats panel (Android's `ThreatsPanel`, S5): where threats are kept, said first; the sets open with their threats, each with its
/// reach and its terrain mask; a new one at the crosshair; and the files: a `.ths` built on this device, a KMZ or KML made by the server,
/// and only when its button is pressed.
public struct ThreatsPanel: View {
    @Bindable var threats: ThreatsWorkspace
    let crosshair: () -> LatLon?
    let pick: () -> Void
    let browse: () -> Void
    let show: (LatLon) -> Void
    @State private var renaming: ThreatSetView?
    @State private var typedName = ""
    @State private var askRemoveAll = false
    @State private var askRemove: ThreatEntry?
    @State private var sharing: SharedURL?
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack

    public init(
        threats: ThreatsWorkspace, crosshair: @escaping () -> LatLon?, pick: @escaping () -> Void, browse: @escaping () -> Void,
        show: @escaping (LatLon) -> Void
    ) {
        self.threats = threats
        self.crosshair = crosshair
        self.pick = pick
        self.browse = browse
        self.show = show
    }

    private var store: ThreatStore { threats.store }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Threats", systemImage: "exclamationmark.triangle").font(.title3.weight(.semibold))
                Spacer()
                if !threats.entries.isEmpty {
                    Text(ThreatWords.count(threats.entries.count)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                }
            }
            kept
            if let words = threats.error { Banner(words, tone: .error) { threats.error = nil } }
            BarRow {
                BarButton(title: "Add threat", symbol: "plus", prominent: true, role: nil) { threats.beginAdd(at: crosshair()) }
                BarButton(title: "Import .ths", symbol: "square.and.arrow.down", prominent: false, role: nil, action: pick)
            }
            .disabled(locked || pack?.loaded == false)
            if store.saves || pack != nil {
                ForEach(store.sets) { set in setCard(set) }
                if store.sets.isEmpty { nothing }
            } else if threats.entries.isEmpty {
                nothing
            } else {
                VStack(spacing: 4) { ForEach(threats.entries) { row($0) } }
            }
            if !threats.entries.isEmpty { files }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .sheet(item: $sharing) { shared in ShareSheet(url: shared.url).presentationDetents([.medium, .large]) }
        .alert(
            "Rename the set", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming
        ) { set in
            TextField("Name", text: $typedName).textInputAutocapitalization(.characters)
            Button("Rename") { if !store.rename(set.id, to: typedName) { threats.error = "A set needs a name." } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove all threats?", isPresented: $askRemoveAll, titleVisibility: .visible) {
            Button("Remove all", role: .destructive) { threats.removeAll() }
            Button("Keep them", role: .cancel) {}
        } message: {
            Text(
                store.saves
                    ? "Every threat in the sets open here is removed, on your other devices too. This cannot be undone."
                    : "Every threat is removed from this device. This cannot be undone.")
        }
        .confirmationDialog(
            askRemove.map { "Remove \($0.threat.name)?" } ?? "",
            isPresented: Binding(get: { askRemove != nil }, set: { if !$0 { askRemove = nil } }), titleVisibility: .visible,
            presenting: askRemove
        ) { entry in
            Button("Remove", role: .destructive) { threats.remove(entry.id) }
            Button("Keep it", role: .cancel) {}
        }
    }

    // MARK: Where they are kept

    private var locked: Bool { pack?.lock != nil }

    @ViewBuilder private var kept: some View {
        if let pack {
            PackListHead(count: store.sets.count)
            if let words = pack.lockedLine {
                Label(words, systemImage: "lock.fill").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            } else if pack.loaded {
                Text(
                    "\(pack.savedLine) Which are hidden, and their terrain masks, stay yours. Your own threats come back when you leave the pack."
                )
                .font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            } else {
                PackNote(empty: nil)
            }
        } else if store.saves {
            HStack(alignment: .firstTextBaseline) {
                Text("Saved to your Library as you work, and here again when you sign back in.")
                    .font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Browse all", action: browse).font(.caption.weight(.semibold)).fixedSize()
            }
        } else {
            Banner(
                "Threats stay on this device only, in an encrypted file that is cleared when you sign out. They are not saved to your account.",
                tone: .info)
        }
    }

    private var nothing: some View {
        Text(
            locked
                ? "No threats in this pack." : "No threats yet. Add threat puts one at the crosshair\(grid.map { ", \($0)" } ?? "")."
        )
        .font(.callout).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
    }

    private var grid: String? { crosshair().map(ThreatWords.grid) }

    // MARK: A set

    private func setCard(_ set: ThreatSetView) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(set.name) · \(set.entries.count)").font(.callout.weight(.semibold)).lineLimit(2)
                    if store.sets.count > 1, set.id == store.activeSet {
                        Text("New threats go here").font(.caption).foregroundStyle(palette.accent)
                    }
                }
                Spacer(minLength: 4)
                switch set.standing {
                case .saved: EmptyView()
                case .saving: chip("Saving", palette.onSurfaceVariant)
                case .notSaved: chip("Not saved", palette.error)
                }
                Menu {
                    if set.id != store.activeSet, !locked {
                        Button("Put new threats here", systemImage: "plus.circle") { store.setActive(set.id) }
                    }
                    if !locked {
                        Button("Rename…", systemImage: "pencil") {
                            typedName = set.name
                            renaming = set
                        }
                    }
                    if !set.entries.isEmpty {
                        Menu("Share this set", systemImage: "square.and.arrow.up") {
                            Button(".ths for AMPS") { share { await threats.ths(set.id) } }
                            Button("KMZ") { share { await threats.kmz(set.id, format: .kmz) } }
                            Button("KML") { share { await threats.kmz(set.id, format: .kml) } }
                        }
                    }
                    Divider()
                    if pack != nil {
                        PackItemItems(id: set.id) { Task { await threats.closeSet(set.id) } }
                    } else {
                        AddToPackItems(kind: .threatSet, record: set.id, name: set.name)
                        Button("Close", systemImage: "xmark") { Task { await threats.closeSet(set.id) } }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("More for \(set.name)")
            }
            if set.standing == .notSaved {
                Text("This set could not be saved. It stays here and is tried again with your next change.").font(.caption)
                    .foregroundStyle(palette.error).fixedSize(horizontal: false, vertical: true)
            }
            if set.entries.isEmpty {
                Text("No threats in this set.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
            ForEach(set.entries) { row($0) }
        }
        .padding(12)
        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: Metrics.radiusLG))
    }

    private func chip(_ words: String, _ color: Color) -> some View {
        Text(words).font(.caption2.weight(.bold)).foregroundStyle(color).padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule()).fixedSize()
    }

    // MARK: A threat

    private func row(_ entry: ThreatEntry) -> some View {
        let held = threats.held == entry.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    threats.hold(entry.id)
                    if threats.held == entry.id { show(LatLon(lat: entry.threat.lat, lon: entry.threat.lon)) }
                } label: {
                    HStack(spacing: 10) {
                        ThreatSymbol(sidc: entry.threat.milstdId)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.threat.name).font(.body.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                            Text(ThreatWords.reach(entry.threat.radars) + (entry.visible ? "" : " · hidden")).font(.caption)
                                .foregroundStyle(palette.onSurfaceVariant).multilineTextAlignment(.leading)
                            if let words = Self.mask(threats.masks.state(entry.id), entry) {
                                Text(words).font(.caption2.weight(.semibold)).foregroundStyle(maskColor(entry.id))
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!entry.visible)
                .opacity(entry.visible ? 1 : 0.55)
                .accessibilityAddTraits(held ? .isSelected : [])
                .accessibilityHint(entry.visible ? "Holds it and shows it on the map" : "")
                icon(entry.visible ? "eye" : "eye.slash", entry.visible ? "Hide \(entry.threat.name)" : "Show \(entry.threat.name)") {
                    threats.toggleVisible(entry.id)
                }
                if !locked {
                    Menu {
                        Button("Edit…", systemImage: "pencil") { threats.beginEdit(entry.id) }
                        Button("Remove…", systemImage: "trash", role: .destructive) { askRemove = entry }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 40, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("More for \(entry.threat.name)")
                }
            }
            .padding(.vertical, 4)
        }
        .padding(.horizontal, 6)
        .background(held ? palette.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 12))
    }

    private func icon(_ symbol: String, _ words: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 40, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(words)
    }

    private func maskColor(_ id: String) -> Color {
        switch threats.masks.state(id) {
        case .ready: palette.success
        case .failed, .outOfDate: palette.warning
        default: palette.onSurfaceVariant
        }
    }

    /// Where a threat's mask is, in a few words, or nil for a hidden threat's, which is not asked for.
    static func mask(_ state: MaskState, _ entry: ThreatEntry) -> String? {
        guard ThreatMasks.wantsMask(entry.threat) else { return "Rings only" }
        switch state {
        case .none: return nil
        case .working: return "Working out the mask…"
        case .ready(let mask): return mask.images.isEmpty ? "Mask: nothing in sight" : "Terrain mask on"
        case .outOfDate: return "Mask out of date"
        case .failed: return "Mask failed"
        case .off: return "Mask off"
        }
    }

    // MARK: Files

    private var files: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Share")
            Button {
                share { await threats.ths() }
            } label: {
                Label(".ths for AMPS", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            Text("Built on this device. AMPS keeps no folders: the .ths is one list.")
                .font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                server("KMZ", .kmz)
                server("KML", .kml)
            }
            Text(
                "For ForeFlight, ATAK or Aero App, with the rings and terrain masks; KML is the same file unzipped. The server makes it: these threats go to it once, when you press the button, and nothing is kept."
            )
            .font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            Button("Remove all threats", systemImage: "trash", role: .destructive) { askRemoveAll = true }
                .buttonStyle(.borderless).frame(minHeight: 44)
        }
        .disabled(threats.making != nil)
    }

    private func server(_ words: String, _ format: ThreatSend.Format) -> some View {
        Button {
            share { await threats.kmz(format: format) }
        } label: {
            Group {
                if threats.making == format.rawValue {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Making the \(words)…").lineLimit(1).minimumScaleFactor(0.8)
                    }
                } else {
                    Text("Make a \(words)").lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
    }

    private func share(_ make: @escaping () async -> ExportFile?) {
        Task {
            guard let file = await make() else { return }
            if let url = SharedFiles.write(file) {
                sharing = SharedURL(url: url)
            } else {
                threats.error = "The file could not be made ready to share."
            }
        }
    }
}

/// A threat's MIL-STD symbol in a circle of the hostile tint, for the panel and the form.
struct ThreatSymbol: View {
    let sidc: String
    @State private var drawn: RenderedSymbol?
    @Environment(\.displayScale) private var scale
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack

    var body: some View {
        ZStack {
            Circle().fill(palette.error.opacity(0.16))
            if let drawn {
                Image(decorative: drawn.image, scale: drawn.scale).resizable().scaledToFit().padding(6)
            } else {
                Image(systemName: "diamond.fill").foregroundStyle(palette.error)
            }
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
        .task(id: sidc) {
            drawn = nil
            if case .drawn(let symbol) = await SymbolRenderer.shared.render(SymbolSpec(sidc: sidc), scale: scale) { drawn = symbol }
        }
    }
}

/// The threat held, over the map (Android's `HeldObjectBar` for one): what it is and where, whether this device draws its rings and its
/// terrain mask, and the way to its form. Kept low: a threat just made stands at the crosshair, which a taller bar would cover.
public struct ThreatMapBar: View {
    @Bindable var threats: ThreatsWorkspace
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack

    public init(threats: ThreatsWorkspace) { self.threats = threats }

    public var body: some View {
        if let entry = threats.heldEntry {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.threat.name).font(.callout.weight(.semibold)).lineLimit(1)
                        Text(ThreatWords.grid(LatLon(lat: entry.threat.lat, lon: entry.threat.lon))).font(.caption.monospaced())
                            .foregroundStyle(palette.onSurfaceVariant)
                    }
                    Spacer()
                    if pack?.lock == nil {
                        Button {
                            threats.beginEdit(entry.id)
                        } label: {
                            Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit it")
                    }
                    Button {
                        threats.putDown()
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Put it down")
                }
                layers(entry)
                if let words = words(entry) {
                    Text(words).font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
                }
                if case .failed = threats.masks.state(entry.id) {
                    BarButton(title: "Try the mask again", symbol: "arrow.clockwise", prominent: false, role: nil) {
                        threats.masks.show(entry.id)
                    }
                }
            }
            .barCard()
            .padding(12)
            .frame(maxWidth: 520)
        }
    }

    private func layers(_ entry: ThreatEntry) -> some View {
        let rings = Toggle(
            "Range rings",
            isOn: Binding(get: { threats.display.ringsOn(entry.id) }, set: { threats.display.setRings(entry.id, $0) }))
        let mask = Toggle(
            "Terrain mask",
            isOn: Binding(
                get: { threats.display.maskOn(entry.id) },
                set: { if $0 { threats.masks.show(entry.id) } else { threats.masks.hide(entry.id) } }))
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                rings.fixedSize()
                mask.fixedSize()
            }
            VStack(spacing: 4) {
                rings
                mask
            }
        }
        .font(.callout)
    }

    private func words(_ entry: ThreatEntry) -> String? {
        if threats.display.ringsOn(entry.id), !entry.threat.radars.contains(where: \.showRangeRings) {
            return "None of its radars shows a range ring. Turn one on in its settings."
        }
        if !threats.display.maskOn(entry.id) { return nil }
        if !ThreatMasks.wantsMask(entry.threat) { return ThreatMasks.nothingToShow }
        switch threats.masks.state(entry.id) {
        case .working: return "Working out the terrain mask…"
        case .failed(let words): return words
        case .outOfDate: return "The terrain mask is for where it was. A new one is worked out once it is still."
        case .ready(let mask) where mask.images.isEmpty: return "Nothing is in sight of it at those altitudes."
        default: return nil
        }
    }
}
