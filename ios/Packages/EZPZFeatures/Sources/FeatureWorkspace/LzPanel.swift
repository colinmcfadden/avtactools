import CoreDocuments
import CoreGeo
import CoreModel
import CorePlanning
import CoreSync
import DesignSystem
import SwiftUI

/// The LZ/PZ panel (Android's `LzPanel`, S3 of docs/ANDROID_SCREENS_PLAN.md): the open LZ/PZs, making one at the crosshair, the open
/// one's card (its name, analysis, summary tiles, slope map, weather), its tools, graphics and inspector, the mission aircraft, and the
/// Library's other LZ/PZs to open. The map is the frame's: `crosshair` says where its middle is, `show` takes it to a place.
public struct LzPanel: View {
    @Bindable var workspace: LzWorkspace
    let crosshair: () -> LatLon?
    let show: (LatLon) -> Void
    let makeCard: (() -> Void)?
    let shareGrid: (LatLon, String?) -> Void
    /// On an iPad the plan (tools, graphics, inspector) is the inspector's, beside the map.
    let planElsewhere: Bool
    @State private var confirmDelete: OpenLz?
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack
    @Environment(\.packLinks) private var links

    public init(
        workspace: LzWorkspace, planElsewhere: Bool = false, crosshair: @escaping () -> LatLon?, makeCard: (() -> Void)? = nil,
        shareGrid: @escaping (LatLon, String?) -> Void, show: @escaping (LatLon) -> Void
    ) {
        self.workspace = workspace
        self.planElsewhere = planElsewhere
        self.crosshair = crosshair
        self.show = show
        self.makeCard = makeCard
        self.shareGrid = shareGrid
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if let words = workspace.error {
                Banner(words, tone: .error) { workspace.error = nil }
            }
            if let open = workspace.session.active {
                LzCard(workspace: workspace, diagram: open, show: show, makeCard: makeCard, shareGrid: shareGrid)
                if !planElsewhere { LzPlan(workspace: workspace, crosshair: crosshair) }
            }
            let others = workspace.openList.filter { $0.id != workspace.session.activeId }
            let library = pack != nil ? [] : workspace.library.filter { s in !workspace.open.ids.contains(s.uuid) }
            if pack != nil {
                PackListHead(count: workspace.openList.count)
                ForEach(others) { lz in row(lz, open: true) }
                PackNote(empty: workspace.openList.isEmpty ? "No LZ/PZs in this pack yet. One made here goes into it." : nil)
            } else if !others.isEmpty {
                SectionLabel("Also open")
                ForEach(others) { lz in row(lz, open: true) }
            }
            if pack != nil {
                // The person's own are set aside while a pack is open.
            } else if !library.isEmpty {
                SectionLabel("In the Library")
                ForEach(library, id: \.uuid) { s in
                    row(
                        OpenLz(id: s.uuid, name: s.name, grid: s.target?.mgrs, status: s.status, sync: s.sync, conflictOf: s.conflictOf),
                        open: false)
                }
            } else if workspace.session.active == nil && others.isEmpty {
                Text("No LZ/PZs yet. Move the map to a target and make one at the crosshair, or press and hold on the map.")
                    .font(.callout).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .confirmationDialog(
            confirmDelete.map { pack == nil ? "Delete \($0.name)?" : "Remove \($0.name) from the pack?" } ?? "",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            titleVisibility: .visible, presenting: confirmDelete
        ) { lz in
            Button(pack == nil ? "Delete" : "Remove from pack", role: .destructive) { Task { await workspace.delete(lz.id) } }
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text(
                pack == nil
                    ? "It is deleted from the Library on every device. This cannot be undone."
                    : "It goes for everyone in the pack.")
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Label("LZ/PZ", systemImage: "scope").font(.title3.weight(.semibold))
            Spacer()
            Button {
                Task {
                    if let made = await workspace.newAt(crosshair()), let t = made.target { show(LatLon(lat: t.lat, lon: t.lon)) }
                }
            } label: {
                Label("New at the crosshair", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(workspace.busy || pack?.lock != nil || pack?.loaded == false)
        }
    }

    private func row(_ lz: OpenLz, open: Bool) -> some View {
        Button {
            Task {
                if await workspace.openLz(lz.id), let d = workspace.session.active, let t = d.target {
                    show(LatLon(lat: t.lat, lon: t.lon))
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: lz.status == .analyzed ? "checkmark.seal" : "scope")
                    .foregroundStyle(lz.status == .analyzed ? palette.success : palette.onSurfaceVariant)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lz.name).font(.body.weight(.semibold)).lineLimit(1)
                    Text(
                        [lz.grid, LzWords.status(lz.status), LzWords.sync(lz.sync, conflict: lz.conflictOf != nil)].compactMap { $0 }
                            .joined(separator: " · ")
                    )
                    .font(.caption).foregroundStyle(palette.onSurfaceVariant).lineLimit(2)
                    PackRowNotes(facts: lz.pack)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: Metrics.touchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let item = pack?.item(of: lz.id) {
                Button("Save a copy to Library…", systemImage: "books.vertical") { links?.saveCopy(item.uuid) }
                if pack?.lock == nil {
                    Button("Remove from pack…", systemImage: "trash", role: .destructive) { confirmDelete = lz }
                }
            } else {
                if open { Button("Close", systemImage: "xmark") { Task { await workspace.close(lz.id) } } }
                AddToPackItems(kind: .lz, record: lz.id, name: lz.name)
                Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = lz }
            }
        }
        .accessibilityHint(open ? "Opens it on the map. More in its menu." : "Opens it on the map.")
    }
}

/// The panel's words for an LZ/PZ's state.
enum LzWords {
    static func status(_ status: DiagramStatus) -> String {
        switch status {
        case .draft: "Draft"
        case .targeted: "Not analysed"
        case .analyzed: "Analysed"
        }
    }

    static func sync(_ sync: SyncStatus?, conflict: Bool) -> String? {
        if conflict { return "Kept from this device: choose a version" }
        switch sync {
        case .pending: return "Waiting to sync"
        case .conflict: return "Changed on another device"
        default: return nil
        }
    }
}

/// A heading over a group of rows.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    @Environment(\.palette) private var palette
    var body: some View {
        Text(text.uppercased()).font(.caption.weight(.bold)).foregroundStyle(palette.onSurfaceVariant)
            .padding(.top, 4).accessibilityAddTraits(.isHeader)
    }
}

/// A notice in the panel, tinted with its tone, that can be put away.
struct Banner: View {
    enum Tone { case error, warning, info }
    let text: String
    let tone: Tone
    let dismiss: (() -> Void)?
    @Environment(\.palette) private var palette

    init(_ text: String, tone: Tone, dismiss: (() -> Void)? = nil) {
        self.text = text
        self.tone = tone
        self.dismiss = dismiss
    }

    private var color: Color {
        switch tone {
        case .error: palette.error
        case .warning: palette.warning
        case .info: palette.accent
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: tone == .info ? "info.circle" : "exclamationmark.triangle").foregroundStyle(color)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark").frame(width: 32, height: 32) }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
        }
        .padding(12)
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(color.opacity(0.5)))
    }
}
