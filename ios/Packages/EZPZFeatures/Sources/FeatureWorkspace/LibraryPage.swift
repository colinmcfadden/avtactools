import CoreDocuments
import CoreGeo
import CoreModel
import CoreSync
import DesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// The Library (Android's `LibraryPage`, S7): everything saved, by tab (LZ/PZ, Routes, Local points, and Threats for an account that
/// can save them) with their counts, searched by name
/// (an LZ/PZ by its grid too, spaces ignored), newest first or A to Z, each with when it last changed and whether it is open now, *Open*,
/// and under *More* Rename, Duplicate and Delete (asked first). Each opening starts fresh: no search, the newest first.
public struct LibraryPage: View {
    public enum Tab: String, CaseIterable, Identifiable, Sendable {
        case lz, routes, points, threats, documents
        public var id: String { rawValue }
        var title: String {
            switch self {
            case .lz: "LZ/PZ"
            case .routes: "Routes"
            case .points: "Points"
            case .threats: "Threats"
            case .documents: "Documents"
            }
        }
    }

    /// The documents, and what the app does with them: reads one, and puts a file chosen in the import review.
    public struct Documents {
        let workspace: DocumentsWorkspace
        let read: (DocumentKey) -> Void
        let upload: () -> Void

        public init(_ workspace: DocumentsWorkspace, read: @escaping (DocumentKey) -> Void, upload: @escaping () -> Void) {
            self.workspace = workspace
            self.read = read
            self.upload = upload
        }
    }

    enum Sort: String, CaseIterable { case recent, name }

    let lz: LzWorkspace
    let routes: RouteWorkspace
    let points: PointsWorkspace
    /// Sets of FLOTs and phase lines, listed with the routes (they are kept as route records with no routes).
    let measures: MeasuresWorkspace?
    /// The saved sets of threats; nil where the account cannot save them.
    let threats: ThreatsWorkspace?
    /// Nil for an account without documents.
    let documents: Documents?
    /// The item opened: the frame shuts the Library and shows its panel (and the map goes to a set of threats).
    let opened: (Tab, String) -> Void
    @State private var tab: Tab
    @State private var search = ""
    @State private var sort = Sort.recent
    @State private var renaming: Item?
    @State private var typedName = ""
    @State private var confirmDelete: Item?
    @State private var refusal: String?
    /// The document a new version is being chosen for.
    @State private var versionOf: Item?
    @State private var choosing = false
    @State private var note: String?
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dismiss) private var dismiss
    @Environment(\.packLinks) private var links
    @Environment(\.palette) private var palette

    public init(
        lz: LzWorkspace, routes: RouteWorkspace, points: PointsWorkspace, measures: MeasuresWorkspace? = nil,
        threats: ThreatsWorkspace? = nil, documents: Documents? = nil, tab: Tab, opened: @escaping (Tab, String) -> Void
    ) {
        self.lz = lz
        self.routes = routes
        self.points = points
        self.measures = measures
        self.threats = threats
        self.documents = documents
        self.opened = opened
        _tab = State(initialValue: (tab == .threats && threats == nil) || (tab == .documents && documents == nil) ? .lz : tab)
    }

    /// One saved thing as the page lists it.
    struct Item: Identifiable, Equatable {
        var id: String
        var name: String
        var detail: String
        var grid: String
        var updatedAt: String?
        var open: Bool
        var conflict: Bool
        var pending: Bool
        var lines = false
        /// An imported mission: its file is its own, so it goes in no pack.
        var mission = false
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    kinds
                    Picker("Order", selection: $sort) {
                        Text("Recently updated").tag(Sort.recent)
                        Text("Name A to Z").tag(Sort.name)
                    }
                }
                if let refusal { Section { Text(refusal).foregroundStyle(palette.error) } }
                if let note { Section { Text(note).foregroundStyle(palette.onSurface) } }
                if tab == .documents, let documents {
                    Button("Upload document…", systemImage: "arrow.up.doc", action: documents.upload)
                        .disabled(!documents.workspace.saves)
                    if !documents.workspace.saves {
                        Text("Cloud save is off for this account, so the Library takes no documents.").font(.caption)
                            .foregroundStyle(palette.onSurfaceVariant)
                    }
                }
                let shown = items(tab)
                if shown.isEmpty {
                    Text(search.isEmpty ? empty : "Nothing here matches \u{201C}\(search)\u{201D}.")
                        .foregroundStyle(palette.onSurfaceVariant)
                }
                ForEach(shown) { item in row(item) }
            }
            .searchable(text: $search, prompt: tab == .lz ? "Name or grid" : "Name")
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert(
                "Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming
            ) { item in
                TextField("Name", text: $typedName).textInputAutocapitalization(tab == .documents ? .sentences : .characters)
                Button("Rename") { Task { await rename(item) } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                confirmDelete.map { "Delete \($0.name)?" } ?? "",
                isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible,
                presenting: confirmDelete
            ) { item in
                Button("Delete", role: .destructive) { Task { await delete(item) } }
                Button("Keep it", role: .cancel) {}
            } message: { _ in
                Text(
                    tab == .documents
                        ? "It is deleted from the Library on every device, and its file from this one. A copy in a Mission Pack stays. This cannot be undone."
                        : "It is deleted from the Library on every device. This cannot be undone.")
            }
            .fileImporter(
                isPresented: $choosing, allowedContentTypes: DocumentTypes.offered(converts: documents?.workspace.converts == true)
            ) { result in
                guard let item = versionOf, case .success(let url) = result else { return }
                Task { await newVersion(item, url) }
            }
        }
        .onChange(of: tab) { (refusal, note) = (nil, nil) }
        .task {
            await lz.reload()
            await routes.reload()
            await measures?.reload()
            await points.reload()
            await threats?.reload()
            await documents?.workspace.reload()
        }
    }

    private var tabs: [Tab] { Tab.allCases.filter { ($0 != .threats || threats != nil) && ($0 != .documents || documents != nil) } }

    /// The kinds with their counts: a segmented control where they fit side by side, else a row that scrolls (five do not on a phone).
    @ViewBuilder private var kinds: some View {
        if width == .regular || tabs.count < 5 {
            Picker("Kind", selection: $tab) { ForEach(tabs) { t in Text("\(t.title) \(count(t))").tag(t) } }.pickerStyle(.segmented)
        } else {
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tabs) { t in
                            Button("\(t.title) \(count(t))") { tab = t }
                                .font(.subheadline.weight(tab == t ? .semibold : .regular))
                                .padding(.horizontal, 14).frame(minHeight: Metrics.touchTarget)
                                .foregroundStyle(tab == t ? palette.onPrimary : palette.onSurface)
                                .background(tab == t ? palette.primary : palette.surfaceContainerHigh, in: Capsule())
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(tab == t ? .isSelected : [])
                                .id(t)
                        }
                    }
                }
                .onChange(of: tab, initial: true) { scroll.scrollTo(tab) }
            }
        }
    }

    private var empty: String {
        switch tab {
        case .lz: "No LZ/PZs saved yet. An LZ/PZ is saved once it is analysed and named."
        case .routes: "No routes saved yet."
        case .points: "No local points saved yet."
        case .threats: "No threats saved yet. A set is saved as you work."
        case .documents: "No documents yet. Upload the OPORD or another paper of the mission, to read beside the plan."
        }
    }

    private func count(_ t: Tab) -> Int {
        switch t {
        case .lz: lz.library.count
        case .routes: routes.library.count
        case .points: points.library.count
        case .threats: threats?.library.count ?? 0
        case .documents: documents?.workspace.library.count ?? 0
        }
    }

    func items(_ t: Tab) -> [Item] {
        var list: [Item]
        switch t {
        case .lz:
            list = lz.library.map { d in
                Item(
                    id: d.uuid, name: d.name, detail: Self.lzStatus(d.status),
                    grid: d.target.flatMap { $0.mgrs.isEmpty ? MgrsConverter.toMgrs($0.lat, $0.lon)?.format() : $0.mgrs } ?? "",
                    updatedAt: d.updatedAt, open: lz.open.ids.contains(d.uuid), conflict: d.conflictOf != nil, pending: d.sync == .pending)
            }
        case .routes:
            let lineSets = measures?.ids ?? []
            list = routes.library.map { s in
                let lines = lineSets.contains(s.uuid)
                let open = lines ? measures?.set(s.uuid) != nil : routes.open.ids.contains(s.uuid)
                return Item(
                    id: s.uuid, name: s.name,
                    detail: lines
                        ? "Control measures"
                        : s.isMission
                            ? "Mission · \(RouteWords.count(s.routeCount, "route"))" : RouteWords.count(s.routeCount, "route"),
                    grid: "", updatedAt: s.updatedAt, open: open, conflict: s.conflictOf != nil,
                    pending: s.sync == .pending, lines: lines, mission: s.isMission)
            }
        case .points:
            list = points.sets.filter { !$0.session }.map { s in
                Item(
                    id: s.id, name: s.set.name, detail: RouteWords.count(s.set.pointCount, "point"), grid: "", updatedAt: s.updatedAt,
                    open: s.shown, conflict: s.conflictOf != nil, pending: s.sync == .pending)
            }
        case .threats:
            let open = Set(threats?.store.sets.map(\.id) ?? [])
            list = (threats?.library ?? []).map { s in
                Item(
                    id: s.uuid, name: s.name, detail: ThreatWords.count(s.threatCount), grid: "", updatedAt: s.updatedAt,
                    open: open.contains(s.uuid), conflict: s.conflictOf != nil, pending: s.sync == .pending)
            }
        case .documents:
            list = (documents?.workspace.library ?? []).map { r in
                Item(
                    id: r.uuid, name: r.name, detail: DocumentInfo(.object(r.data))?.detail ?? "", grid: "", updatedAt: r.updatedAt,
                    open: false, conflict: false, pending: false)
            }
        }
        let typed = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !typed.isEmpty {
            let bare = typed.replacingOccurrences(of: " ", with: "")
            list = list.filter {
                $0.name.lowercased().contains(typed)
                    || (!bare.isEmpty && $0.grid.lowercased().replacingOccurrences(of: " ", with: "").contains(bare))
            }
        }
        switch sort {
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .recent:
            // Newest first by instant; one that says no time goes last.
            list.sort { (Self.instant($0.updatedAt) ?? .distantPast) > (Self.instant($1.updatedAt) ?? .distantPast) }
        }
        return list
    }

    private func row(_ item: Item) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).foregroundStyle(palette.onSurface).font(.body.weight(.medium)).lineLimit(2)
                Text([item.detail, item.grid].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption)
                    .foregroundStyle(palette.onSurfaceVariant)
                HStack(spacing: 6) {
                    if item.open { tag(tab == .points || tab == .threats ? "On the map" : "Open", palette.accent) }
                    if item.conflict { tag("Conflict copy", palette.warning) }
                    if links?.adding == item.id { tag("Adding to the pack…", palette.accent) }
                    if item.pending { tag("Waiting to sync", palette.onSurfaceVariant) }
                    if let when = Self.when(item.updatedAt) {
                        Text(when).font(.caption2).foregroundStyle(palette.onSurfaceVariant)
                    }
                }
            }
            Spacer(minLength: 4)
            if tab == .documents {
                // Read from the Library whether a pack is open or not; a copy into the pack is in its menu.
                if documents?.workspace.working.contains(item.id) == true {
                    ProgressView().accessibilityLabel("Working on \(item.name)")
                } else {
                    Button("Read") { documents?.read(.library(uuid: item.id)) }.buttonStyle(.bordered)
                }
            } else if let open = links?.openPack, let add = links?.addToOpen, !item.mission, !item.conflict {
                // A pack is open: what the Library is open for is most likely a copy of one of these in it.
                Button("Add") { add(kind, item.id, item.name) }.buttonStyle(.borderedProminent).disabled(links?.adding != nil)
                    .accessibilityLabel("Add \(item.name) to \(open)")
            } else if tab != .points {
                Button("Open") { Task { await open(item) } }.buttonStyle(.bordered)
            }
            Menu {
                Button("Rename…", systemImage: "pencil") {
                    typedName = item.name
                    renaming = item
                }
                if tab == .documents {
                    Button("New version…", systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard") {
                        versionOf = item
                        choosing = true
                    }
                } else {
                    Button("Duplicate", systemImage: "plus.square.on.square") { Task { await duplicate(item) } }
                }
                // A conflict is settled first.
                if !item.mission, !item.conflict { AddToPackItems(kind: kind, record: item.id, name: item.name) }
                Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = item }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
            }
            .accessibilityLabel("More for \(item.name)")
        }
    }

    private var kind: RecordKind {
        switch tab {
        case .lz: .lz
        case .routes: .route
        case .points: .pointSet
        case .threats: .threatSet
        case .documents: .document
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(color)
    }

    private func open(_ item: Item) async {
        refusal = nil
        switch tab {
        case .lz:
            if await lz.openLz(item.id) { opened(.lz, item.id) } else { refusal = lz.error }
        case .routes:
            if item.lines, let measures {
                if await measures.open(item.id) { opened(.routes, item.id) } else { refusal = measures.error }
            } else if await routes.openSet(item.id) {
                opened(.routes, item.id)
            } else {
                refusal = routes.error
            }
        case .points: break
        case .documents: documents?.read(.library(uuid: item.id))
        case .threats:
            guard let threats else { return }
            _ = await threats.openSaved(item.id)
            if threats.store.sets.contains(where: { $0.id == item.id }) {
                opened(.threats, item.id)
            } else {
                refusal = "That set could not be opened."
            }
        }
    }

    private func rename(_ item: Item) async {
        refusal = nil
        switch tab {
        case .lz: refusal = await lz.renameSaved(item.id, typedName)
        case .routes:
            if item.lines, let measures {
                refusal = await measures.rename(item.id, to: typedName)
            } else {
                refusal = await routes.renameSet(item.id, to: typedName)
            }
        case .points: await points.rename(item.id, to: typedName)
        case .threats: await threats?.renameSaved(item.id, to: typedName)
        case .documents: refusal = await documents?.workspace.rename(item.id, to: typedName).refusal
        }
    }

    private func duplicate(_ item: Item) async {
        switch tab {
        case .lz: await lz.duplicate(item.id)
        case .routes: await routes.duplicate(item.id)
        case .points: _ = await points.duplicate(item.id)
        case .threats: await threats?.duplicateSaved(item.id)
        case .documents: break
        }
    }

    private func newVersion(_ item: Item, _ url: URL) async {
        (refusal, note) = (nil, nil)
        do {
            let file = try await PickedDocument.read(url)
            refusal = await documents?.workspace.newVersion(item.id, file).refusal
            if refusal == nil { note = "\u{201C}\(item.name)\u{201D} is now the version from \(file.name)." }
        } catch { refusal = error.words }
    }

    private func delete(_ item: Item) async {
        switch tab {
        case .lz: await lz.delete(item.id)
        case .routes:
            if item.lines, let measures { await measures.delete(item.id) } else { await routes.delete(item.id) }
        case .points: await points.delete(item.id)
        case .threats: await threats?.deleteSaved(item.id)
        case .documents: refusal = await documents?.workspace.delete(item.id).refusal
        }
    }

    static func lzStatus(_ status: DiagramStatus) -> String {
        switch status {
        case .draft: "Draft"
        case .targeted: "Targeted"
        case .analyzed: "Analysed"
        }
    }

    /// The server writes UTC with no offset (Python's `isoformat()` of `utcnow()`): read with or without one, none meaning UTC.
    static func instant(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let withZone = ISO8601DateFormatter()
        withZone.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withZone.date(from: text) { return d }
        withZone.formatOptions = [.withInternetDateTime]
        if let d = withZone.date(from: text) { return d }
        let bare = DateFormatter()
        bare.locale = Locale(identifier: "en_US_POSIX")
        bare.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss"] {
            bare.dateFormat = format
            if let d = bare.date(from: text) { return d }
        }
        return nil
    }

    static func when(_ text: String?) -> String? {
        guard let date = instant(text) else { return nil }
        return date.formatted(.relative(presentation: .named))
    }
}
