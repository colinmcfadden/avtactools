import CoreDocuments
import CoreGeo
import CoreModel
import DesignSystem
import SwiftUI

/// What floats over the map above the readout while something is under way on the open LZ/PZ (Android's `BoundaryToolbar`,
/// `PlacementToolbar` and `HeldObjectBar`): a boundary being drawn, a tool's mode, the held graphic or corner. One at a time, in that
/// order, so they never lie over each other.
public struct LzMapBar: View {
    @Bindable var workspace: LzWorkspace
    let crosshair: () -> LatLon?
    /// The held thing's options: the panel at its plan, where the inspector is.
    let options: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack

    public init(workspace: LzWorkspace, crosshair: @escaping () -> LatLon?, options: @escaping () -> Void) {
        self.workspace = workspace
        self.crosshair = crosshair
        self.options = options
    }

    public var body: some View {
        Group {
            if let draft = workspace.boundary.draft {
                boundary(draft)
            } else if let draft = workspace.backstop.draft {
                backstop(draft)
            } else if let placing = workspace.placement.placing {
                placement(placing)
            } else if let inspector = workspace.editor.inspector {
                held(inspector)
            } else if let extra = workspace.heldExtra {
                heldExtra(extra)
            } else if workspace.heldCorner != nil {
                corner
            }
        }
        .padding(12)
        .frame(maxWidth: 520)
    }

    private func boundary(_ draft: BoundaryDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drawing the boundary · \(draft.points.count) corner\(draft.points.count == 1 ? "" : "s")").font(
                .callout.weight(.semibold))
            Text("Tap the map for each corner, or draw with Apple Pencil.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            BarRow {
                barButton("Add here", "plus.viewfinder") { if let at = crosshair() { workspace.boundary.add(at) } }
                barButton("Undo", "arrow.uturn.backward") { workspace.boundary.removeLast() }.disabled(draft.points.isEmpty)
                barButton("Cancel", "xmark") { workspace.boundary.cancel() }
                barButton("Finish", "checkmark", prominent: true) {
                    if let why = workspace.boundary.finish() { workspace.error = why } else { workspace.analyze() }
                }
                .disabled(!draft.canFinish)
            }
        }
        .barCard()
    }

    /// The web's `BackstopDrawBar`: what is being drawn, how many points, and its three buttons.
    private func backstop(_ draft: BackstopDraft) -> some View {
        let count = draft.points.count
        return VStack(alignment: .leading, spacing: 8) {
            Text("Drawing a backstop.").font(.callout.weight(.semibold))
            Text(
                "Tap the map beyond the LZ/PZ to lay out the line."
                    + (count > 0 ? " \(count) \(count == 1 ? "point" : "points") so far." : "")
            )
            .font(.caption).foregroundStyle(palette.onSurfaceVariant)
            BarRow {
                barButton("Add here", "plus.viewfinder") { if let at = crosshair() { workspace.backstop.add(at) } }
                barButton("Undo point", "arrow.uturn.backward") { workspace.backstop.removeLast() }.disabled(count == 0)
                barButton("Cancel", "xmark") { workspace.backstop.cancel() }
                barButton(count < 2 ? "Add two points" : "Finish", "checkmark", prominent: true) {
                    if let why = workspace.backstop.finish() { workspace.notice = why }
                }
                .disabled(count < 2)
            }
        }
        .barCard()
    }

    /// A backstop or the measurement line held: what it reads, and how to move it.
    private func heldExtra(_ extra: LzWorkspace.HeldExtra) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    switch extra {
                    case .backstop(let reading, let onTarget):
                        Text("Backstop").font(.callout.weight(.semibold))
                        if let reading { Text(reading).font(.caption.monospaced()).foregroundStyle(palette.onSurfaceVariant) }
                        if onTarget { Text("Points at the target.").font(.caption).foregroundStyle(palette.onSurfaceVariant) }
                    case .measure(let length, let width):
                        Text("LZ measurement").font(.callout.weight(.semibold))
                        Text("Length \(length) · width \(width)").font(.caption.monospaced()).foregroundStyle(palette.onSurfaceVariant)
                    }
                }
                Spacer()
                Button {
                    workspace.editor.deselect()
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Put it down")
            }
            switch extra {
            case _ where locked: lockedWords
            case .backstop:
                barButton("Delete backstop", "trash", role: .destructive) { workspace.editor.delete() }
                Text("Press and hold the arrow to move it, or its head to aim it.").font(.caption)
                    .foregroundStyle(palette.onSurfaceVariant)
            case .measure:
                Text("Press and hold the corner or either end to move it.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
        }
        .barCard()
    }

    /// The LZ/PZ is a read-only pack's: what is held can be looked at, not changed.
    private var locked: Bool { pack?.locks(workspace.session.activeId) != nil }
    private var lockedWords: some View {
        Text(pack?.lock?.short ?? "").font(.caption).foregroundStyle(palette.onSurfaceVariant)
    }

    private func placement(_ placing: GraphicPlacement.Placing) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Placing \(placing.tool.plural) · \(placing.placed.count)").font(.callout.weight(.semibold))
            Text("Tap the map for each one.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            if let why = workspace.placement.error { Text(why).font(.caption).foregroundStyle(palette.error) }
            BarRow {
                barButton("Add here", "plus.viewfinder") { workspace.placement.place(at: crosshair()) }
                barButton("Cancel all", "xmark") { workspace.placement.cancel() }
                barButton("Done", "checkmark", prominent: true) { workspace.placement.finish() }
            }
        }
        .barCard()
    }

    private func held(_ inspector: Inspector) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(inspector.title).font(.callout.weight(.semibold)).lineLimit(1)
                    if let grid = inspector.grid { Text(grid).font(.caption.monospaced()).foregroundStyle(palette.onSurfaceVariant) }
                }
                Spacer()
                Button {
                    workspace.editor.deselect()
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Put it down")
            }
            if let rotation = inspector.rotation, !locked { TurnRow(rotation: rotation) { workspace.editor.rotate(by: $0) } }
            if let fields = inspector.doghouse, !locked {
                DoghouseForm(editor: workspace.editor, fields: fields, on: GraphicOf(diagramId: inspector.diagramId, ref: inspector.ref))
            }
            BarRow {
                barButton("Options", "slider.horizontal.3", action: options)
                if !locked { barButton("Delete", "trash", role: .destructive) { workspace.editor.delete() } }
            }
            if locked {
                lockedWords
            } else {
                Text("Press and hold it on the map to move it.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
        }
        .barCard()
    }

    private var corner: some View {
        HStack {
            Text("Boundary corner").font(.callout.weight(.semibold))
            Spacer()
            if locked {
                lockedWords
            } else {
                barButton("Delete corner", "trash", role: .destructive) {
                    if let why = workspace.deleteHeldCorner() { workspace.error = why }
                }
            }
            Button {
                workspace.releaseCorner()
            } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Put it down")
        }
        .barCard()
    }

    private func barButton(
        _ title: String, _ symbol: String, prominent: Bool = false, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        BarButton(title: title, symbol: symbol, prominent: prominent, role: role, action: action)
    }
}

/// A bar's buttons on one line: with their words where they fit, else as their symbols alone (still named for a screen reader),
/// never cut to "Ad…".
struct BarRow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content() }
            HStack(spacing: 8) { content() }.environment(\.barCompact, true)
        }
    }
}

struct BarButton: View {
    let title: String
    let symbol: String
    let prominent: Bool
    let role: ButtonRole?
    let action: () -> Void
    @Environment(\.barCompact) private var compact
    @Environment(\.isEnabled) private var enabled
    @Environment(\.palette) private var palette

    var body: some View {
        Button(role: role, action: action) {
            Group {
                if compact {
                    Image(systemName: symbol).frame(minWidth: 28)
                } else {
                    Label(title, systemImage: symbol).lineLimit(1).fixedSize()
                }
            }
            .font(.callout.weight(.semibold))
            .frame(minHeight: 36)
            // A panel's own text colour would reach the label of a filled button.
            .foregroundStyle(prominent && enabled ? AnyShapeStyle(palette.onPrimary) : AnyShapeStyle(.foreground))
        }
        .buttonStyle(prominent ? AnyPrimitiveButtonStyle(.borderedProminent) : AnyPrimitiveButtonStyle(.bordered))
        .accessibilityLabel(title)
    }
}

extension EnvironmentValues {
    @Entry var barCompact = false
}

/// The open LZ/PZ's tools on the map's edge (the owner's request of 2026-10-22: no going into the panel to add an object): Draw LZ,
/// the four placing modes, a unit and a backstop, each named for what it does. The one on is marked, and tapped again finishes it. Where
/// `room` holds fewer than all, the rest are in *More* (`LzRail`), never the one that is on.
public struct LzToolRail: View {
    @Bindable var workspace: LzWorkspace
    let crosshair: () -> LatLon?
    /// The height the column may take; nil for as much as it needs.
    let room: CGFloat?
    @State private var askClear = false
    @Environment(\.palette) private var palette
    @Environment(\.pack) private var pack

    public init(workspace: LzWorkspace, room: CGFloat? = nil, crosshair: @escaping () -> LatLon?) {
        self.workspace = workspace
        self.room = room
        self.crosshair = crosshair
    }

    struct Tool {
        let title: String
        let symbol: String
        let on: Bool
        let enabled: Bool
        let action: () -> Void
    }

    public var body: some View {
        if let open = workspace.session.active, open.target != nil, pack?.locks(open.id) == nil {
            let tools = self.tools(analysed: open.canEditGraphics)
            let fits = room.map { LzRail.fits(room: Double($0), size: Double(Metrics.mapControl), gap: 8) } ?? tools.count
            let split = LzRail.split(count: tools.count, fits: fits, on: tools.firstIndex(where: \.on))
            VStack(spacing: 8) {
                ForEach(split.shown, id: \.self) { rail(tools[$0]) }
                if !split.more.isEmpty { more(split.more.map { tools[$0] }) }
            }
            .confirmationDialog("Draw a new boundary?", isPresented: $askClear, titleVisibility: .visible) {
                Button("Draw boundary", role: .destructive) { if let why = workspace.boundary.start() { workspace.notice = why } }
                Button("Keep the analysis", role: .cancel) {}
            } message: {
                Text("Drawing a boundary clears this LZ/PZ's analysis.")
            }
        }
    }

    private func tools(analysed: Bool) -> [Tool] {
        let placing = workspace.placement.placing?.tool
        var tools = [
            Tool(title: "Draw LZ", symbol: "pencil.and.outline", on: workspace.boundary.draft != nil, enabled: true) {
                if workspace.boundary.draft != nil { return }
                if workspace.boundary.startWouldClearAnalysis {
                    askClear = true
                } else if let why = workspace.boundary.start() {
                    workspace.notice = why
                }
            }
        ]
        for tool in PlaceTool.allCases {
            tools.append(
                Tool(title: ToolGlyph.title(tool), symbol: ToolGlyph.symbol(tool), on: placing == tool, enabled: analysed) {
                    if placing == tool {
                        workspace.placement.finish()
                    } else if let why = workspace.placement.begin(tool) {
                        workspace.notice = why
                    }
                })
        }
        tools.append(
            Tool(title: "Add a unit", symbol: "shield.lefthalf.filled", on: false, enabled: analysed) {
                workspace.editor.addUnit(UnitDraft(), at: crosshair())
            })
        tools.append(
            Tool(title: "Backstop", symbol: ToolGlyph.backstopSymbol, on: workspace.backstop.draft != nil, enabled: analysed) {
                if let why = workspace.toggleBackstop() { workspace.notice = why }
            })
        return tools
    }

    private func rail(_ tool: Tool) -> some View {
        Button(action: tool.action) {
            circle(tool.symbol, on: tool.on)
        }
        .buttonStyle(.plain)
        .mapGlass(Circle())
        .disabled(!tool.enabled)
        .opacity(tool.enabled ? 1 : 0.5)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(tool.on ? .isSelected : [])
        .accessibilityHint(tool.enabled ? "" : "Analyze the LZ/PZ first")
    }

    private func more(_ tools: [Tool]) -> some View {
        Menu {
            ForEach(Array(tools.enumerated()), id: \.offset) { _, tool in
                Button(action: tool.action) {
                    if tool.on {
                        Label(tool.title, systemImage: "checkmark")
                    } else {
                        Label(tool.title, systemImage: tool.symbol)
                    }
                }
                .disabled(!tool.enabled)
            }
        } label: {
            circle("ellipsis", on: tools.contains(where: \.on))
        }
        // In the rail's order, wherever the menu opens from.
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .mapGlass(Circle())
        .accessibilityLabel("More tools")
    }

    private func circle(_ symbol: String, on: Bool) -> some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
            .frame(width: Metrics.mapControl, height: Metrics.mapControl)
            .foregroundStyle(on ? palette.onPrimary : palette.onSurface)
            .background(on ? palette.primary : .clear, in: Circle())
            .contentShape(Circle())
    }
}

/// `.bordered` or `.borderedProminent`, chosen at run time.
struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

extension View {
    func barCard() -> some View {
        padding(14).mapGlass(RoundedRectangle(cornerRadius: 22), interactive: false)
    }
}
