import CoreDocuments
import CoreGeo
import CoreMap
import CoreModel
import CorePlanning
import CoreSync
import DesignSystem
import SwiftUI

/// The Routes panel (Android's `RoutesPanel`, S4 of docs/ANDROID_SCREENS_PLAN.md): *Sketch a route*, the set on the map with its routes
/// (shown or hidden, held, renamed, deleted), *Save* to name a set still called by its made-up name, undo and redo, the held route's plan,
/// the other sets open and the Library's. The map is the frame's: `crosshair` says where its middle is.
public struct RoutesPanel: View {
    @Bindable var workspace: RouteWorkspace
    let crosshair: () -> LatLon?
    /// On an iPad the held route's plan is the inspector's, beside the map.
    let planElsewhere: Bool
    /// The FLOTs and phase lines, listed under the routes (they are no route set's).
    let measures: MeasuresWorkspace?
    @State private var naming = false
    @State private var typedName = ""
    @State private var nameRefusal: String?
    @State private var renaming: SketchRoute?
    @State private var confirmDelete: OpenRouteSet?
    @State private var sharing: SharedURL?
    @State private var sharingMany: SharedURLs?
    @State private var exportWarning: String?
    @State private var moving: SketchRoute?
    @State private var combining: SketchRoute?
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @Environment(\.undoAcross) private var undoAcross
    @Environment(\.pack) private var pack
    @Environment(\.packLinks) private var links

    private var locked: Bool { pack?.locks(workspace.session.activeId) != nil }

    public init(
        workspace: RouteWorkspace, measures: MeasuresWorkspace? = nil, planElsewhere: Bool = false,
        crosshair: @escaping () -> LatLon?
    ) {
        self.workspace = workspace
        self.measures = measures
        self.planElsewhere = planElsewhere
        self.crosshair = crosshair
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if let words = workspace.error {
                Banner(words, tone: .error) { workspace.error = nil }
            }
            if let words = exportWarning {
                Banner(words, tone: .warning) { exportWarning = nil }
            }
            if let set = workspace.session.active { card(set) }
            if !planElsewhere, let held = workspace.selection.held, let set = workspace.session.active, let route = set.route(held.routeId)
            {
                RoutePlanView(workspace: workspace, route: route, crosshair: crosshair)
            }
            let others = workspace.openList.filter { $0.id != workspace.session.activeId }
            if pack != nil {
                PackListHead(count: workspace.openList.count)
                ForEach(others) { set in row(set, open: true) }
                PackNote(
                    empty: workspace.openList.isEmpty ? "No route sets in this pack yet. A route sketched here goes into it." : nil)
            } else if !others.isEmpty {
                SectionLabel("Also open")
                ForEach(others) { set in row(set, open: true) }
            }
            let lines = measures?.ids ?? []
            let library = workspace.library.filter { !workspace.open.ids.contains($0.uuid) && !lines.contains($0.uuid) }
            if pack != nil {
                // The person's own are set aside while a pack is open.
            } else if !library.isEmpty {
                SectionLabel("In the Library")
                ForEach(library) { s in
                    row(
                        OpenRouteSet(
                            id: s.uuid, name: s.name, routeCount: s.routeCount, isMission: s.isMission, sync: s.sync,
                            conflictOf: s.conflictOf), open: false)
                }
            } else if workspace.session.active == nil && others.isEmpty {
                Text("No routes yet. Sketch one on the map: tap for each point, then Finish.")
                    .font(.callout).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            }
            if let measures { MeasuresSection(workspace: measures) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .alert("Save the routes", isPresented: $naming) {
            TextField("Name", text: $typedName).textInputAutocapitalization(.characters)
            Button("Save") {
                Task { nameRefusal = await workspace.saveAs(typedName) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They are saved as you work. A name is how the Library finds them.")
        }
        .alert(
            "Rename the route", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming
        ) { route in
            TextField("Name", text: $typedName).textInputAutocapitalization(.characters)
            Button("Rename") { workspace.renameRoute(route.id, typedName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            confirmDelete.map { pack == nil ? "Delete \($0.name)?" : "Remove \($0.name) from the pack?" } ?? "",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            titleVisibility: .visible, presenting: confirmDelete
        ) { set in
            Button(pack == nil ? "Delete" : "Remove from pack", role: .destructive) { Task { await workspace.delete(set.id) } }
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text(
                pack == nil
                    ? "It is deleted from the Library on every device. This cannot be undone."
                    : "It goes for everyone in the pack.")
        }
        .sheet(item: $sharing) { shared in ShareSheet(url: shared.url).presentationDetents([.medium, .large]) }
        .sheet(item: $sharingMany) { shared in ShareSheet(urls: shared.urls).presentationDetents([.medium, .large]) }
        .sheet(item: $moving) { route in
            MoveRouteSheet(
                route: route, fromName: workspace.session.active?.name ?? "", destinations: workspace.moveDestinations,
                suggestedName: RouteSetNames.next(workspace.library.map(\.name))
            ) { destination in Task { await workspace.moveRoute(route.id, to: destination) } }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $combining) { route in
            CombineRoutesSheet(route: route, others: workspace.session.active?.routes.filter { $0.id != route.id } ?? []) { other in
                workspace.combineRoutes(route.id, other)
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: nameRefusal) { _, words in
            if let words {
                workspace.error = words
                nameRefusal = nil
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Label("Routes", systemImage: "point.topleft.down.to.point.bottomright.curvepath").font(.title3.weight(.semibold))
            Spacer()
            Button {
                Task { await workspace.startSketch() }
            } label: {
                Label("Sketch a route", systemImage: "pencil.and.scribble")
            }
            .buttonStyle(.borderedProminent)
            .disabled(workspace.busy || workspace.sketching.draft != nil || pack?.lock != nil || pack?.loaded == false)
        }
    }

    private func card(_ set: RouteSet) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(set.name).font(.headline).lineLimit(2)
                    Text(summary(set)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                }
                Spacer(minLength: 8)
                if workspace.canSave {
                    Button("Save") {
                        typedName = set.routes.count == 1 ? set.routes[0].name : ""
                        naming = true
                    }
                    .buttonStyle(.bordered)
                } else if pack?.item(of: set.id) == nil && set.mission == nil && !RouteSetNames.isMadeUp(set.name) {
                    Label("Saved", systemImage: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(palette.success)
                }
                Menu {
                    if locked {
                        // Nothing of a read-only pack is taken back or put back.
                    } else if let undoAcross {
                        Button(UndoRow.words("Undo", undoAcross.undoLabel), systemImage: "arrow.uturn.backward") { undoAcross.undo() }
                            .disabled(!undoAcross.canUndo)
                        Button(UndoRow.words("Redo", undoAcross.redoLabel), systemImage: "arrow.uturn.forward") { undoAcross.redo() }
                            .disabled(!undoAcross.canRedo)
                    } else {
                        Button("Undo", systemImage: "arrow.uturn.backward") { workspace.undo() }
                            .disabled(workspace.session.undoDepth == 0)
                        Button("Redo", systemImage: "arrow.uturn.forward") { workspace.redo() }
                            .disabled(workspace.session.redoDepth == 0)
                    }
                    Divider()
                    Button(set.mission != nil ? "Share the mission (.msnx)" : "Export for AMPS (.msnx)", systemImage: "square.and.arrow.up")
                    {
                        Task { share(await workspace.exportSet()) }
                    }
                    .disabled(set.routes.isEmpty)
                    Button("Send to ForeFlight: a GPX for each route", systemImage: "airplane") { shareEach() }
                        .disabled(set.routes.isEmpty)
                    Button("Share every route as one GPX (other apps)", systemImage: "point.3.connected.trianglepath.dotted") {
                        share(workspace.shareSet())
                    }
                    .disabled(set.routes.isEmpty)
                    Divider()
                    if pack?.item(of: set.id) != nil {
                        PackItemItems(id: set.id) { Task { await workspace.close(set.id) } }
                    } else {
                        if set.mission == nil { AddToPackItems(kind: .route, record: set.id, name: set.name) }
                        Button("Close", systemImage: "xmark") { Task { await workspace.close(set.id) } }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("More for \(set.name)")
            }
            PackSavedLine(id: set.id)
            if set.mission != nil {
                Text("An AMPS mission: its routes are its file's. Points can be moved and their values changed.")
                    .font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(set.routes, id: \.id) { route in routeRow(route) }
            if set.routes.isEmpty {
                Text("No routes in this set yet.").font(.callout).foregroundStyle(palette.onSurfaceVariant)
            }
        }
        .padding(14)
        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 16))
    }

    private func routeRow(_ route: SketchRoute) -> some View {
        let held = workspace.selection.held?.routeId == route.id
        return HStack(spacing: 10) {
            Button {
                workspace.toggleVisible(route.id)
            } label: {
                Image(systemName: route.visible ? "eye" : "eye.slash").frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(route.visible ? "Hide \(route.name)" : "Show \(route.name)")
            Button {
                workspace.selectRoute(route.id)
            } label: {
                HStack(spacing: 10) {
                    Circle().fill(Color(hexRGB: route.color) ?? .gray).frame(width: 12, height: 12)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(route.name).font(.body.weight(held ? .bold : .semibold)).lineLimit(1)
                        Text(RouteWords.meta(route)).font(.caption).foregroundStyle(palette.onSurfaceVariant).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if held { Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.accent) }
                }
                .frame(minHeight: Metrics.touchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(held ? .isSelected : [])
            .onDrag { dragged(route) }
            .contextMenu {
                Button("Open in ForeFlight", systemImage: "airplane") {
                    // Without ForeFlight on this device the route goes to the share sheet, to AirDrop to the iPad that runs it.
                    if let url = workspace.foreFlightLink(route.id) {
                        openURL(url) { opened in if !opened { share(workspace.shareRoute(route.id, .gpx)) } }
                    }
                }
                Button("Share as GPX", systemImage: "square.and.arrow.up") { share(workspace.shareRoute(route.id, .gpx)) }
                Button("Share as Garmin flight plan (.fpl)", systemImage: "square.and.arrow.up") {
                    share(workspace.shareRoute(route.id, .fpl))
                }
                if workspace.session.active?.mission == nil {
                    Button("Export this route for AMPS", systemImage: "doc.badge.arrow.up") { share(workspace.exportRoute(route.id)) }
                }
                if workspace.session.active?.mission == nil, !locked {
                    Button("Rename…", systemImage: "pencil") {
                        typedName = route.name
                        renaming = route
                    }
                    Button("Move to another set…", systemImage: "arrow.right.square") { moving = route }
                    if (workspace.session.active?.routes.count ?? 0) > 1 {
                        Button("Combine with another route…", systemImage: "arrow.triangle.merge") { combining = route }
                    }
                    Button("Delete route", systemImage: "trash", role: .destructive) { workspace.deleteRoute(route.id) }
                }
            }
        }
    }

    /// A route dragged out of the app (onto ForeFlight beside it on an iPad): its GPX, as the share sheet would hand it on.
    private func dragged(_ route: SketchRoute) -> NSItemProvider {
        guard let file = workspace.shareRoute(route.id, .gpx), let url = SharedFiles.write(file),
            let provider = NSItemProvider(contentsOf: url)
        else { return NSItemProvider() }
        provider.suggestedName = file.fileName
        return provider
    }

    /// The set's routes to the share sheet, a GPX file for each, as ForeFlight is to have them.
    private func shareEach() {
        let files = workspace.shareSetEach()
        if files.isEmpty {
            workspace.error = "No route in this set has two points to share."
            return
        }
        let urls = files.compactMap(SharedFiles.write)
        if urls.count == files.count {
            sharingMany = SharedURLs(urls: urls)
        } else {
            workspace.error = "The files could not be made ready to share."
        }
    }

    /// Hands a file to the share sheet, saying first what the person should know of it.
    private func share(_ file: ExportFile?) {
        guard let file else { return }
        exportWarning = file.warning
        if let url = SharedFiles.write(file) {
            sharing = SharedURL(url: url)
        } else {
            workspace.error = "The file could not be made ready to share."
        }
    }

    private func summary(_ set: RouteSet) -> String {
        let points = set.routes.reduce(0) { $0 + $1.points.count }
        return "\(RouteWords.count(set.routes.count, "route")) · \(RouteWords.count(points, "point"))"
    }

    private func row(_ set: OpenRouteSet, open: Bool) -> some View {
        Button {
            Task { await workspace.openSet(set.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: set.isMission ? "doc.badge.gearshape" : "point.topleft.down.to.point.bottomright.curvepath")
                    .foregroundStyle(palette.onSurfaceVariant).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(set.name).font(.body.weight(.semibold)).lineLimit(1)
                    Text(
                        [
                            RouteWords.count(set.routeCount, "route"), set.isMission ? "AMPS mission" : nil,
                            LzWords.sync(set.sync, conflict: set.conflictOf != nil),
                        ].compactMap { $0 }.joined(separator: " · ")
                    )
                    .font(.caption).foregroundStyle(palette.onSurfaceVariant).lineLimit(2)
                    PackRowNotes(facts: set.pack)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: Metrics.touchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let item = pack?.item(of: set.id) {
                Button("Save a copy to Library…", systemImage: "books.vertical") { links?.saveCopy(item.uuid) }
                if pack?.lock == nil {
                    Button("Remove from pack…", systemImage: "trash", role: .destructive) { confirmDelete = set }
                }
            } else {
                if open { Button("Close", systemImage: "xmark") { Task { await workspace.close(set.id) } } }
                if !set.isMission { AddToPackItems(kind: .route, record: set.id, name: set.name) }
                Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = set }
            }
        }
        .accessibilityHint("Opens it on the map.")
    }
}

/// The panel's words for routes.
enum RouteWords {
    static func count(_ n: Int, _ one: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(one)s" }

    /// Whole feet with a comma, as a point's elevation is shown (`1,730 ft`).
    static func feet(_ ft: Double) -> String { "\(ImportDetectWords.withCommas(Int(RouteCalc.jsRound(ft)))) ft" }

    /// A number as it is typed back into a field: whole without a point, else to one place.
    static func plain(_ x: Double) -> String { x == x.rounded() ? String(Int64(x)) : oneDecimal(x) }

    /// A route's line in the list: its distance, time and fuel, the web's, or its points while it cannot be planned.
    static func meta(_ route: SketchRoute) -> String {
        guard let totals = RouteCalc.computeRoutePlan(route.points, route.plan, elevationsFt: route.elevations).totals else {
            return count(route.points.count, "point")
        }
        let fuel = totals.fuelLb.map { " · \(Int64(RouteCalc.jsRound($0))) lb" } ?? ""
        return "\(oneDecimal(totals.distNm)) nm · \(RouteCalc.formatDuration(totals.timeSec))\(fuel)"
    }

    /// One place after the point, rounded as JavaScript's `toFixed` rounds, in ASCII digits.
    static func oneDecimal(_ x: Double) -> String {
        let tenths = Int64(RouteCalc.jsRound(x * 10))
        let sign = tenths < 0 ? "-" : ""
        return "\(sign)\(abs(tenths) / 10).\(abs(tenths) % 10)"
    }
}

/// What floats over the map for routes (Android's drawing toolbar and the held point's bar): while a route is drawn, how many points and
/// *Add here*, *Undo*, *Cancel* and *Finish*; while a point of a route is held, its name and grid, its type as five chips (a checkpoint,
/// the SP, the RP, the target, a shaping point), and the way to its plan.
public struct RouteMapBar: View {
    @Bindable var workspace: RouteWorkspace
    let crosshair: () -> LatLon?
    let options: () -> Void
    @State private var refusal: String?
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack

    public init(workspace: RouteWorkspace, crosshair: @escaping () -> LatLon?, options: @escaping () -> Void) {
        self.workspace = workspace
        self.crosshair = crosshair
        self.options = options
    }

    public var body: some View {
        Group {
            if let draft = workspace.sketching.draft {
                drawing(draft)
            } else if let held = workspace.selection.held, let pointId = held.pointId,
                let route = workspace.session.active?.route(held.routeId),
                let point = route.points.first(where: { $0.id == pointId })
            {
                heldPoint(route, point, pointId)
            }
        }
        .padding(12)
        .frame(maxWidth: 520)
    }

    private func drawing(_ draft: RouteDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drawing a route · \(RouteWords.count(draft.points.count, "point"))").font(.callout.weight(.semibold))
            Text("Tap the map for each point, or put one at the crosshair.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            BarRow {
                BarButton(title: "Add here", symbol: "plus.viewfinder", prominent: false, role: nil) {
                    workspace.addAtCrosshair(crosshair())
                }
                BarButton(title: "Undo", symbol: "arrow.uturn.backward", prominent: false, role: nil) { workspace.undoPoint() }
                    .disabled(draft.points.isEmpty)
                BarButton(title: "Cancel", symbol: "xmark", prominent: false, role: nil) { Task { await workspace.cancelDrawing() } }
                BarButton(title: "Finish", symbol: "checkmark", prominent: true, role: nil) { workspace.finishDrawing() }
                    .disabled(!draft.canFinish)
            }
        }
        .barCard()
    }

    private func heldPoint(_ route: SketchRoute, _ point: RoutePoint, _ pointId: String) -> some View {
        let role = PointRoles.roleOf(kind: point.kind, ptType: point.ptType, name: point.name)
        let mission = workspace.session.active?.mission != nil
        let grid = MgrsConverter.toMgrs(point.lat, point.lon)?.format() ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        point.kind == RoutePoint.kindAmps
                            ? (point.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Route point") : "Shaping point"
                    )
                    .font(.callout.weight(.semibold))
                    Text("\(route.name) · \(grid)" + (role == nil ? " · an IP point" : "")).font(.caption)
                        .foregroundStyle(palette.onSurfaceVariant).lineLimit(2)
                }
                Spacer(minLength: 8)
                BarButton(title: "Plan", symbol: "list.bullet.rectangle", prominent: false, role: nil, action: options)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(PointRole.allCases, id: \.self) { r in
                        Button {
                            refusal = workspace.setPointRole(route.id, pointId, r)
                        } label: {
                            Text(r.label).font(.callout.weight(.semibold)).padding(.horizontal, 10).frame(minHeight: 36)
                        }
                        .buttonStyle(.bordered)
                        .tint(role == r ? palette.accent : nil)
                        .disabled(mission || pack?.locks(workspace.session.activeId) != nil)
                        .accessibilityLabel("\(r.label): \(r.meaning)" + (r.standardName.map { ", named \($0)" } ?? ""))
                        .accessibilityAddTraits(role == r ? .isSelected : [])
                    }
                }
            }
            if let words = mission ? "What kind of point this is is fixed in the mission's file." : refusal {
                Text(words).font(.caption).foregroundStyle(palette.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .barCard()
        .onChange(of: pointId) { refusal = nil }
    }
}

enum ImportDetectWords {
    static func withCommas(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return n < 0 ? "-" + out : out
    }
}
