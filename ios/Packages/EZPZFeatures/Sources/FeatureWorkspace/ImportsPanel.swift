import CoreDocuments
import CoreFormats
import CoreGeo
import CoreModel
import CorePlanning
import DesignSystem
import SwiftUI

/// The Imports panel (Android's `ImportsPanel`, S6): the held local point's card, the sets of local points with where each is kept, the
/// missions kept with their files, the overlays brought in for this session, and points made by hand.
public struct ImportsPanel: View {
    @Bindable var points: PointsWorkspace
    @Bindable var overlays: OverlayWorkspace
    @Bindable var routes: RouteWorkspace
    let crosshair: () -> LatLon?
    let pick: () -> Void
    let openRoutes: () -> Void
    @State private var form: PointFormState?
    @State private var renaming: ShownPointSet?
    @State private var typedName = ""
    @State private var confirmDelete: ShownPointSet?
    @State private var sharing: SharedURL?
    @Environment(\.palette) private var palette

    public init(
        points: PointsWorkspace, overlays: OverlayWorkspace, routes: RouteWorkspace, crosshair: @escaping () -> LatLon?,
        pick: @escaping () -> Void, openRoutes: @escaping () -> Void
    ) {
        self.points = points
        self.overlays = overlays
        self.routes = routes
        self.crosshair = crosshair
        self.pick = pick
        self.openRoutes = openRoutes
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Imports", systemImage: "tray.and.arrow.down").font(.title3.weight(.semibold))
                Spacer()
                Button(action: pick) { Label("Import", systemImage: "square.and.arrow.down") }.buttonStyle(.borderedProminent)
            }
            if let words = points.error { Banner(words, tone: .error) { points.error = nil } }
            if let held = points.heldPoint { heldCard(held.set, held.point) }
            pointSets
            missions
            overlayList
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .sheet(item: $form) { state in
            PointFormSheet(points: points, state: state).presentationDetents([.large])
        }
        .sheet(item: $sharing) { shared in ShareSheet(url: shared.url).presentationDetents([.medium, .large]) }
        .alert(
            "Rename the set", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming
        ) { set in
            TextField("Name", text: $typedName).textInputAutocapitalization(.characters)
            Button("Rename") { Task { await points.rename(set.id, to: typedName) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            confirmDelete.map { "Delete \($0.set.name)?" } ?? "",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible,
            presenting: confirmDelete
        ) { set in
            Button("Delete", role: .destructive) { Task { await points.delete(set.id) } }
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text("Its points are deleted from the Library on every device. This cannot be undone.")
        }
    }

    // MARK: The held point

    private func heldCard(_ set: ShownPointSet, _ point: SetPoint) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(Color(hexRGB: set.color) ?? .gray).frame(width: 10, height: 10)
                Text(point.name.isEmpty ? "Unnamed point" : point.name).font(.headline)
                Spacer()
                Button("Put down", systemImage: "xmark") { points.held = nil }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            Text(MgrsConverter.toMgrs(point.lat, point.lon)?.format() ?? "").font(.callout.monospacedDigit())
            Text(PlaceSearch.formatLatLong(point.lat, point.lon)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
            if let ft = point.elevationFt { Text("Elevation \(RouteWords.feet(ft))").font(.caption) }
            if !point.group.isEmpty { Text("Group: \(point.group)").font(.caption).foregroundStyle(palette.onSurfaceVariant) }
            if !point.description.isEmpty {
                Text(point.description).font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(
                    horizontal: false, vertical: true)
            }
            Text("In \(set.set.name)").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            if let route = routes.routeForLocalPoint {
                Button("Add to \(route.name)", systemImage: "plus.circle") { routes.addLocalPoint(point) }.buttonStyle(.bordered)
            }
            if let target = routes.pointForLocalPoint {
                Button("Use for \(target.label)", systemImage: "scope") { routes.useLocalPoint(point) }.buttonStyle(.bordered)
            }
            HStack {
                Button("Edit", systemImage: "pencil") {
                    form = PointFormState(editing: HeldPoint(setId: set.id, pointId: point.id), setId: set.id, draft: Self.draft(point))
                }
                Spacer()
                Button("Delete point", systemImage: "trash", role: .destructive) {
                    Task { await points.deletePoint(HeldPoint(setId: set.id, pointId: point.id)) }
                }
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 16))
    }

    static func draft(_ p: SetPoint) -> LocalPointDraft {
        LocalPointDraft(
            name: p.name, position: MgrsConverter.toMgrs(p.lat, p.lon)?.format() ?? "",
            elevation: p.elevationFt.map { RouteWords.plain($0) } ?? "", group: p.group, description: p.description)
    }

    // MARK: Sets of points

    private var pointSets: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel("Local points")
                Spacer()
                Button("New point", systemImage: "plus") {
                    let grid = crosshair().flatMap { MgrsConverter.toMgrs($0.lat, $0.lon)?.format() } ?? ""
                    form = PointFormState(editing: nil, setId: points.held?.setId, draft: LocalPointDraft(position: grid))
                }
                .font(.callout)
            }
            if points.sets.isEmpty {
                Text("No local points yet. Import an AMPS .LPS or a GPX of waypoints, or make one at the crosshair with New point.")
                    .font(.callout).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(points.sets) { set in setRow(set) }
        }
    }

    private func setRow(_ set: ShownPointSet) -> some View {
        HStack(spacing: 10) {
            Button {
                points.toggleShown(set.id)
            } label: {
                Image(systemName: set.shown ? "eye" : "eye.slash").frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(set.shown ? "Hide \(set.set.name)" : "Show \(set.set.name)")
            Circle().fill(Color(hexRGB: set.color) ?? .gray).frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(set.set.name).font(.body.weight(.medium)).lineLimit(2)
                Text("\(RouteWords.count(set.set.pointCount, "point")) · \(set.session ? "This session" : "Library")")
                    .font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
            Spacer(minLength: 4)
            Menu {
                Button("Rename…", systemImage: "pencil") {
                    typedName = set.set.name
                    renaming = set
                }
                Menu("Colour", systemImage: "paintpalette") {
                    ForEach(RouteColors.palette, id: \.self) { color in
                        Button(color == set.color ? "\(Self.colorName(color)) ✓" : Self.colorName(color)) { points.setColor(set.id, color) }
                    }
                }
                Button("Share as GPX", systemImage: "square.and.arrow.up") {
                    if let file = points.gpx(set.id), let url = SharedFiles.write(file) { sharing = SharedURL(url: url) }
                }
                Divider()
                if !set.session { AddToPackItems(kind: .pointSet, record: set.id, name: set.set.name) }
                if set.session {
                    Button("Save to Library", systemImage: "books.vertical") { Task { await points.saveToLibrary(set.id) } }
                    Button("Remove from this session", systemImage: "xmark", role: .destructive) { points.removeFromSession(set.id) }
                } else {
                    Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = set }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
            }
            .accessibilityLabel("More for \(set.set.name)")
        }
    }

    static func colorName(_ hex: String) -> String {
        [
            "#FF453A": "Red", "#0A84FF": "Blue", "#32D74B": "Green", "#FFD60A": "Yellow", "#BF5AF2": "Purple", "#FF9F0A": "Orange",
            "#64D2FF": "Cyan", "#FF375F": "Pink",
        ][hex] ?? hex
    }

    // MARK: Missions and overlays

    @ViewBuilder private var missions: some View {
        let kept = routes.library.filter(\.isMission)
        if !kept.isEmpty {
            SectionLabel("Missions")
            ForEach(kept) { mission in
                HStack {
                    Image(systemName: "doc.zipper").frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mission.name).font(.body.weight(.medium)).lineLimit(2)
                        Text([mission.fileName, RouteWords.count(mission.routeCount, "route")].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(palette.onSurfaceVariant)
                    }
                    Spacer()
                    Button("Open in Routes") {
                        Task {
                            if await routes.openSet(mission.uuid) { openRoutes() }
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    @ViewBuilder private var overlayList: some View {
        if !overlays.overlays.isEmpty {
            SectionLabel("Map overlays · this session")
            ForEach(overlays.overlays) { item in
                HStack {
                    Button {
                        overlays.toggle(item.id)
                    } label: {
                        Image(systemName: item.shown ? "eye" : "eye.slash").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.shown ? "Hide \(item.name)" : "Show \(item.name)")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.body.weight(.medium)).lineLimit(2)
                        Text(item.overlay.summary).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                    }
                    Spacer()
                    Button("Remove", systemImage: "xmark", role: .destructive) { overlays.remove(item.id) }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
            }
        }
    }
}

/// What the point form was opened for: a new point (into `setId`, else a new set) or one being changed.
struct PointFormState: Identifiable {
    let id = UUID()
    var editing: HeldPoint?
    var setId: String?
    var draft: LocalPointDraft
}

/// A local point made or changed by hand (the web's `PointDialog`): its name, where it is (a grid or a lat/long), its elevation, group and
/// description, each refusal said under its field.
struct PointFormSheet: View {
    let points: PointsWorkspace
    let state: PointFormState
    @State private var draft = LocalPointDraft()
    @State private var setId: String?
    @State private var problems: [LocalPointDraft.Field: String] = [:]
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    field("Name", text: $draft.name, problem: problems[.name]).textInputAutocapitalization(.characters)
                    field("Grid or lat/long", text: $draft.position, problem: problems[.position])
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    field("Elevation (ft, blank if not known)", text: $draft.elevation, problem: problems[.elevation])
                        .keyboardType(.numbersAndPunctuation)
                    TextField("Group", text: $draft.group)
                    TextField("Description", text: $draft.description, axis: .vertical)
                }
                if state.editing == nil {
                    Section("Goes into") {
                        Picker("Set", selection: $setId) {
                            Text("A new set (\(PointsWorkspace.newSetName))").tag(String?.none)
                            ForEach(points.sets) { set in Text(set.set.name).tag(Optional(set.id)) }
                        }
                    }
                }
            }
            .navigationTitle(state.editing == nil ? "New point" : "Edit point")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(state.editing == nil ? "Add" : "Save") {
                        Task {
                            saving = true
                            defer { saving = false }
                            let refused: LocalPointDraft.Problems? =
                                if let editing = state.editing {
                                    await points.editPoint(editing, draft)
                                } else {
                                    await points.addPoint(draft, to: setId)
                                }
                            if let refused { problems = refused.words } else { dismiss() }
                        }
                    }
                    .disabled(saving)
                }
            }
        }
        .onAppear {
            draft = state.draft
            setId = state.setId
        }
    }

    private func field(_ title: String, text: Binding<String>, problem: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(title, text: text)
            if let problem { Text(problem).font(.caption).foregroundStyle(palette.error) }
        }
    }
}

/// The import review (Android's `ImportReview`, the web's `ImportReviewDialog`): every file waiting, what it is and what is in it, the name
/// it comes in under and where it goes; nothing is brought in until *Import*.
public struct ImportReview: View {
    @Bindable var queue: ImportQueue
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    public init(queue: ImportQueue) { self.queue = queue }

    public var body: some View {
        NavigationStack {
            List {
                if let note = queue.refusedNote {
                    Text(note).font(.callout).foregroundStyle(palette.warning)
                }
                ForEach(queue.waiting) { file in
                    Section {
                        row(file)
                    } header: {
                        Text(file.fileName).textCase(nil)
                    }
                }
            }
            .navigationTitle("Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { queue.cancel() }.disabled(queue.importing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if queue.importing {
                        ProgressView().accessibilityLabel("Importing")
                    } else {
                        Button(verb) { Task { await queue.run() } }.disabled(queue.importable == 0)
                    }
                }
            }
        }
        .interactiveDismissDisabled(queue.importing)
    }

    private var verb: String {
        let again = queue.waiting.contains { $0.failure != nil && $0.detected.found != nil } ? "Try again" : "Import"
        return queue.importable > 1 ? "\(again == "Import" ? "Import" : "Try") \(queue.importable)" : again
    }

    @ViewBuilder private func row(_ file: WaitingFile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(file.detected.label).font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(palette.surfaceContainerHigh, in: Capsule())
                Text(ImportWords.size(file.size)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                Spacer()
                Button("Leave out", systemImage: "xmark") { queue.remove(file.id) }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            if let error = file.detected.error {
                Text(error).font(.callout).foregroundStyle(palette.error).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(file.detected.summary).font(.callout)
                ForEach(file.detected.notes, id: \.self) { note in
                    Text("Left out: \(note)").font(.caption).foregroundStyle(palette.onSurfaceVariant)
                }
            }
        }
        if file.detected.found != nil {
            if isMission(file) {
                Text("Kept in the Library with its file: what you change is written back into it.").font(.caption)
                    .foregroundStyle(palette.onSurfaceVariant)
            } else {
                TextField("Name", text: Binding(get: { file.name }, set: { queue.rename(file.id, $0) }))
                    // A document keeps its name as typed; the planning items are named in capitals, as everywhere else.
                    .textInputAutocapitalization(isDocument(file) ? .sentences : .characters)
            }
            if let failure = file.failure {
                Text(failure).font(.callout).foregroundStyle(palette.error).fixedSize(horizontal: false, vertical: true)
            }
            if let kept = file.kept {
                Text(kept).font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            }
            if file.places.count > 1 {
                Picker("Goes to", selection: Binding(get: { file.destination ?? .library }, set: { queue.setDestination(file.id, $0) })) {
                    ForEach(file.places, id: \.self) { place in Text(self.place(place)).tag(place) }
                }
                .pickerStyle(.segmented)
            } else if let place = file.places.first {
                Text(goes(place))
                    .font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
        }
    }

    private var packName: String { queue.documentRules().pack ?? "the pack" }

    private func place(_ place: ImportDestination) -> String {
        switch place {
        case .pack: packName
        case .library: "Library"
        case .session: "This session"
        case .device: "This device"
        }
    }

    private func goes(_ place: ImportDestination) -> String {
        switch place {
        case .pack: "Everyone in \(packName) can read it"
        case .library: "Goes to the Library"
        case .session: "Held for this session: not saved"
        case .device: "Joins the threats on this device only, cleared when you sign out"
        }
    }

    private func isDocument(_ file: WaitingFile) -> Bool {
        if case .document = file.detected.found { true } else { false }
    }

    private func isMission(_ file: WaitingFile) -> Bool {
        if case .mission = file.detected.found { return true }
        return false
    }
}

enum ImportWords {
    static func size(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return "\(Int((Double(bytes) / 1024).rounded())) KB" }
        let tenths = Int((Double(bytes) / (1024 * 1024) * 10).rounded())
        return "\(tenths / 10).\(tenths % 10) MB"
    }
}
