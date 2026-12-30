import DesignSystem
import FeatureMap
import FeaturePacks
import FeatureWorkspace
import SwiftUI

/// The iPad's frame (docs/IOS_PLAN.md §7.2): the map full bleed, a floating glass sidebar (340 pt) with the workspace, the panel picker
/// and the panel; a trailing inspector (320 pt) for the open LZ/PZ's plan or a route's nav log; and a toolbar over the map with the
/// search, Import, the Library and the account. Drawn over the one map view at the root rather than as a `NavigationSplitView`, whose
/// detail column would own a map of its own: crossing 840 pt must move nothing.
struct PadFrame: View {
    let map: MapStore
    let display: DisplaySettings
    @Bindable var frame: FrameState
    let window: CGSize
    let safe: EdgeInsets
    @Environment(\.palette) private var palette
    @Environment(AppServices.self) private var services

    private let sidebarWidth: CGFloat = 340
    private let inspectorWidth: CGFloat = 320
    private let gap: CGFloat = 12

    private var leading: CGFloat { frame.sidebar ? safe.leading + gap + sidebarWidth : safe.leading }
    private var trailing: CGFloat { frame.inspector ? safe.trailing + gap + inspectorWidth : safe.trailing }
    private var toolbarBottom: CGFloat { safe.top + gap + Metrics.mapControl }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Crosshair()
                .position(
                    x: leading + (window.width - leading - trailing) / 2,
                    y: toolbarBottom + (window.height - safe.bottom - toolbarBottom) / 2)
            // The map's own buttons stand at the foot of the map, the readout at its middle.
            VStack {
                Spacer()
                LzMapBar(workspace: services.lz, crosshair: { map.camera?.center }) { frame.inspector = true }
                    // Clear of the tool rail on the map's trailing edge.
                    .padding(.trailing, frame.panel == .lz ? Metrics.mapControl + gap : 0)
                RouteMapBar(workspace: services.routes, crosshair: { map.camera?.center }) {
                    frame.choose(.routes)
                    frame.inspector = true
                }
                MeasureMapBar(workspace: services.measures) { map.camera?.center }
                ThreatMapBar(threats: services.threats)
                ZStack(alignment: .bottomTrailing) {
                    ReadoutPill(store: map).mapChrome(map, "pad.readout").frame(maxWidth: .infinity)
                    MapButtons(store: map).mapChrome(map, "pad.buttons")
                }
                .padding(.bottom, safe.bottom + 24)
            }
            .padding(.leading, leading + gap)
            .padding(.trailing, trailing + gap)
            // The LZ/PZ's tools on the map's trailing edge, under the toolbar, while its panel is the one chosen.
            if frame.panel == .lz {
                LzToolRail(workspace: services.lz) { map.camera?.center }
                    .padding(.top, toolbarBottom + 2 * gap)
                    .padding(.trailing, trailing + gap)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            toolbar
                .padding(.top, safe.top + gap)
                .padding(.leading, leading + gap)
                .padding(.trailing, trailing + gap)
            if frame.sidebar {
                sidebar
                    .frame(width: sidebarWidth)
                    .padding(.top, safe.top + gap)
                    .padding(.bottom, safe.bottom + gap)
                    .padding(.leading, safe.leading + gap)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            if frame.inspector {
                inspector
                    .frame(width: inspectorWidth)
                    .padding(.top, safe.top + gap)
                    .padding(.bottom, safe.bottom + gap)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, safe.trailing + gap)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if let press = map.pressed { MapMenu(store: map, press: press, extra: lzMenuItems(services, map, press)) }
            if frame.library == nil {
                ToastHost(map)
                    .frame(maxWidth: .infinity)
                    .padding(.top, toolbarBottom + gap)
                    .padding(.leading, leading)
                    .padding(.trailing, trailing)
            }
        }
        .frame(width: window.width, height: window.height)
        .modifier(ImportPresenters(frame: frame, map: map, display: display))
        .animation(.easeInOut(duration: 0.3), value: frame.sidebar)
        .animation(.easeInOut(duration: 0.3), value: frame.inspector)
        .onChange(of: leading, initial: true) { setPadding() }
        // Each frame tells the grid of its own boxes under keys of its own, and takes them away as it goes: a window turned
        // across 840 pt shows the other frame first, so a shared key was cleared by the frame leaving after the new one set it.
        .onDisappear { for key in ["pad.status", "pad.row", "pad.sidebar", "pad.inspector"] { map.setAvoid(key, nil) } }
        .onChange(of: trailing) { setPadding() }
        .onChange(of: window) { setPadding() }
        // Opening an LZ/PZ puts its plan beside the map.
        .onChange(of: services.lz.session.activeId) { _, id in if id != nil { frame.inspector = true } }
    }

    private var toolbar: some View {
        HStack(alignment: .top, spacing: 8) {
            MapButton(frame.sidebar ? "Hide the sidebar" : "Show the sidebar", symbol: "sidebar.leading") { frame.sidebar.toggle() }
            // The search keeps room to read a grid; Import and the Library give up their words first (the phone's rule).
            MapSearchField(store: map, text: $frame.searchText, open: .constant(true), foldable: false)
                .frame(minWidth: 160, maxWidth: 420)
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                fileButtons(titled: true)
                fileButtons(titled: false)
            }
            MapButton(frame.inspector ? "Hide the inspector" : "Show the inspector", symbol: "sidebar.trailing", selected: frame.inspector)
            {
                frame.inspector.toggle()
            }
            AccountMenu(display: display, overlay: { frame.overlay = OverlaySubject(map) })
        }
    }

    private func fileButtons(titled: Bool) -> some View {
        HStack(spacing: 8) {
            RowButton(title: "Import", symbol: "square.and.arrow.down", showTitle: titled) { frame.picking = true }
                .keyboardShortcut("i", modifiers: .command)
            RowButton(title: "Library", symbol: "books.vertical", showTitle: titled) { frame.library = frame.libraryTab }
                .keyboardShortcut("l", modifiers: .command)
            if services.mayExport {
                RowButton(title: "ForeFlight", symbol: "airplane", showTitle: titled) { frame.foreFlight = true }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    // Held, it is the mission itself, to drop on ForeFlight in another window.
                    .onDrag { PackDrag.provider(services.foreFlight, name: services.foreFlight.defaultName) { map.toast = $0 } }
                    .accessibilityLabel("Send to ForeFlight")
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            if services.packs.home.available {
                WorkspaceCapsule(pack: services.packs.home.open, faces: true) { frame.switcher = true }
                    .popover(isPresented: $frame.switcher) {
                        SwitcherHost(frame: frame).environment(\.palette, palette).frame(width: 380, height: 560)
                            // Words over the sidebar's own words: nothing shows through.
                            .presentationBackground(palette.surface)
                    }
                // The Pack panel says it itself.
                if frame.panel != .pack, let pack = services.packs.home.open { PackStatusLine(pack: pack).padding(.horizontal, 4) }
            }
            Picker("Panel", selection: $frame.panel) {
                ForEach(Panel.offered(services)) { panel in Text(panel.title).tag(panel) }
            }
            .pickerStyle(.segmented)
            ScrollView {
                PanelContent(
                    panel: frame.panel, map: map, planElsewhere: true, pick: { frame.picking = true },
                    openRoutes: { frame.choose(.routes) },
                    browse: { frame.library = frame.libraryTab },
                    makeCard: { frame.card = LzCardSheet.Subject(services.lz) }, uploadDocument: { frame.pickDocuments(.pack) },
                    looking: !frame.covered, opened: { frame.choose($0) }
                ).padding(-8)
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .mapGlass(RoundedRectangle(cornerRadius: 28), interactive: false)
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Plan").font(.title3.weight(.semibold))
                if frame.panel == .routes, let held = services.routes.selection.held,
                    let route = services.routes.session.active?.route(held.routeId)
                {
                    RoutePlanView(workspace: services.routes, route: route, table: true) { map.camera?.center }
                } else if services.lz.session.active != nil {
                    LzPlan(workspace: services.lz) { map.camera?.center }
                } else {
                    Text(
                        "The open LZ/PZ's plan, its tools and what is placed on it, is shown here once one is open. A route's plan is shown here once a route is held in the Routes panel."
                    )
                    .foregroundStyle(palette.onSurfaceVariant)
                }
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .mapGlass(RoundedRectangle(cornerRadius: 28), interactive: false)
    }

    private func setPadding() {
        map.setPadding(MapInsets(top: toolbarBottom, bottom: safe.bottom, leading: leading, trailing: trailing))
        map.setAvoid("pad.status", CGRect(x: 0, y: 0, width: window.width, height: safe.top))
        map.setAvoid("pad.row", CGRect(x: 0, y: 0, width: window.width, height: toolbarBottom))
        map.setAvoid("pad.sidebar", frame.sidebar ? CGRect(x: 0, y: 0, width: leading, height: window.height) : nil)
        map.setAvoid(
            "pad.inspector", frame.inspector ? CGRect(x: window.width - trailing, y: 0, width: trailing, height: window.height) : nil)
    }
}
