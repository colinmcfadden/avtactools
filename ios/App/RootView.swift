import CoreDocuments
import CoreFormats
import CoreMissionPacks
import CoreModel
import DesignSystem
import FeatureMap
import FeaturePacks
import FeatureWorkspace
import SwiftUI
import UniformTypeIdentifiers

/// The map at the root, and over it the frame the window has room for: the iPad's at least 840 pt wide and 480 tall (Android's
/// expanded width, and not a phone on its side), else the iPhone's. One map view under both, so turning a window across the line
/// (Split View, Stage Manager, a rotation) moves nothing and builds no second map (AGENTS.md §17, *The tablet*).
struct RootView: View {
    let map: MapStore
    let display: DisplaySettings
    @State private var frame = FrameState()
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @Environment(AppServices.self) private var services

    var body: some View {
        GeometryReader { geo in
            let inset = geo.safeAreaInsets
            // In a window smaller than the screen the system's window buttons stand in the corner: the frame starts under them.
            let corner = geo.containerCornerInsets.topLeading
            let safe = EdgeInsets(
                top: corner.width > 0 ? max(inset.top, corner.height - 8) : inset.top, leading: inset.leading, bottom: inset.bottom,
                trailing: inset.trailing)
            let full = CGSize(
                width: geo.size.width + inset.leading + inset.trailing, height: geo.size.height + inset.top + inset.bottom)
            let pad = full.width >= 840 && full.height >= 480
            // Everything is laid out in the window's own coordinates, the safe areas included: the map's points, its labels, the
            // crosshair and the frame's boxes are then one space. Each layer is the window's size, so none can grow the stack and
            // move the map off the window (it once stood 62 pt taller, its middle 31 pt below the crosshair).
            ZStack(alignment: .topLeading) {
                MapLibreMap(store: map) { _ in
                    // A tap on the map that is the frame's hides it, and the next shows it again (the owner's, 2026-10-13).
                    // It also ends typing in the search, whose keyboard would otherwise stay up over the map (the iPad's search is
                    // always open; the phone's folds as the frame hides).
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    if map.pressed != nil { map.pressed = nil } else if !pad { frame.toggleHidden() }
                }
                .frame(width: full.width, height: full.height)
                // The dim goes over the grid's labels too (Android's order): bright pills would light a cockpit at night.
                GridLabels(store: map).frame(width: full.width, height: full.height)
                ThreatOverlay(store: map).frame(width: full.width, height: full.height)
                LzOverlay(store: map).frame(width: full.width, height: full.height)
                RouteDoghouseOverlay(store: map).frame(width: full.width, height: full.height)
                RouteOverlay(store: map).frame(width: full.width, height: full.height)
                MeasuresOverlay(store: map).frame(width: full.width, height: full.height)
                PointNamesOverlay(store: map).frame(width: full.width, height: full.height)
                PackPointers(map: map).frame(width: full.width, height: full.height)
                NightDim().frame(width: full.width, height: full.height)
                if pad {
                    PadFrame(map: map, display: display, frame: frame, window: full, safe: safe)
                } else {
                    PhoneFrame(map: map, display: display, frame: frame, window: full, safe: safe)
                }
            }
            .frame(width: full.width, height: full.height)
            .background(palette.background)
            .background(UndoKeys(services.undo))
            .environment(\.undoAcross, services.undo)
            .modifier(PackSight())
            .ignoresSafeArea()
        }
        .task { await services.planningOpened() }
        .modifier(PackFollower(map: map, frame: frame))
        .onChange(of: services.points.mapScene(), initial: true) { _, scene in map.points = scene }
        .onChange(of: services.threats.mapScene(), initial: true) { _, scene in map.threats = scene }
        // An admin may turn threats or cloud save off or on while the app is open.
        .onChange(of: services.threatFeatures) { Task { await services.threatsAllowed() } }
        .onChange(of: services.documentFeatures) { Task { await services.documentsAllowed() } }
        .modifier(DocumentWindows(frame: frame))
        .onChange(of: services.threats.offered) { _, offered in if !offered, frame.panel == .threats { frame.choose(.lz) } }
        // The form is presented from the frame's own sheet on a phone: a hidden frame comes back for it.
        .onChange(of: map.sharingGrid) { _, grid in if grid != nil { frame.hidden = false } }
        .onChange(of: services.asked, initial: true) { _, asked in
            guard let asked else { return }
            services.asked = nil
            // Whatever was open gives way: a sheet asked for under another is refused.
            frame.clearSheets()
            frame.hidden = false
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                switch asked {
                case .mission: frame.foreFlight = true
                case .route(let route):
                    openURL(route.link) { opened in
                        if !opened, let url = SharedFiles.write(route.file) { frame.shared = SharedURL(url: url) }
                    }
                }
            }
        }
        .onChange(of: services.threats.editing != nil) { _, open in if open { frame.hidden = false } }
        .onChange(of: services.threats.notice) { _, words in
            if let words {
                map.toast = words
                services.threats.notice = nil
            }
        }
        .onChange(of: services.measures.mapScene(), initial: true) { _, scene in map.measures = scene }
        .onChange(of: services.measures.held) { _, held in if held != nil { frame.choose(.routes) } }
        .onChange(of: services.overlays.mapScene(), initial: true) { _, scene in map.overlays = scene }
        .onChange(of: services.points.held) { _, held in if held != nil { frame.choose(.imports) } }
        .onChange(of: services.points.notice) { _, words in
            if let words {
                map.toast = words
                services.points.notice = nil
            }
        }
        .onChange(of: services.imports.isOpen) { _, open in
            // The review is presented from the frame's own sheet on a phone: a hidden frame comes back for it.
            if open { frame.hidden = false }
            // What each file came to is said once the review has closed, never under it.
            if !open, let said = services.imports.takeOutcomes().first { map.toast = said }
        }
        // A file dragged onto the map from Files or another app (an iPad's drag and drop) goes to the review as any other.
        .onDrop(of: [.fileURL, .item], isTargeted: nil) { providers in
            dropped(providers)
            return true
        }
        .onChange(of: services.lz.mapContent(), initial: true) { _, content in map.lz = content }
        .onChange(of: services.routes.scene, initial: true) { _, scene in map.routes = scene }
        .onChange(of: services.routes.doghouses, initial: true) { _, doghouses in map.routeDoghouses = doghouses }
        .onChange(of: services.routes.notice) { _, words in
            if let words {
                map.toast = words
                services.routes.notice = nil
            }
        }
        .onChange(of: services.undo.notice) { _, words in
            if let words {
                map.toast = words
                services.undo.notice = nil
            }
        }
        .onChange(of: services.lz.notice) { _, words in
            if let words {
                map.toast = words
                services.lz.notice = nil
            }
        }
        .onChange(of: services.lz.session.activeId) { _, _ in
            if let style = services.lz.session.active?.view.mapStyle { map.selectStyle(style) }
        }
        // The keyboard is not a safe area here: counted in the insets it moved the map's padding, the crosshair and the iPad's
        // panes each time it came up. It covers the map as the sheet at full height does.
        .ignoresSafeArea(.keyboard)
    }
}

/// The picker, the review and the Library, presented from whatever presents last (the phone's sheet, or the iPad's frame): SwiftUI
/// presents one thing at a time from a view, and a second from under a presented sheet is refused.
struct ImportPresenters: ViewModifier {
    @Bindable var frame: FrameState
    let map: MapStore
    let display: DisplaySettings
    @Environment(\.palette) private var palette
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        content
            // Every file waits for the review: nothing is brought in until Import.
            .sheet(isPresented: Binding(get: { services.imports.isOpen }, set: { if !$0 { services.imports.cancel() } })) {
                ImportReview(queue: services.imports).environment(\.palette, palette)
            }
            .fileImporter(
                isPresented: $frame.picking,
                allowedContentTypes: frame.pickingDocuments == nil
                    ? [.item] : DocumentTypes.offered(converts: services.documents.converts), allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result { services.bringIn(urls, prefer: frame.pickingDocuments) }
                frame.pickingDocuments = nil
            }
            .modifier(DocumentCover(frame: frame, map: map, presents: frame.library == nil, night: display.night))
            .sheet(
                isPresented: Binding(get: { services.threats.editing != nil }, set: { if !$0 { services.threats.cancelEdit() } })
            ) {
                ThreatForm(threats: services.threats) { map.camera?.center }.environment(\.palette, palette)
            }
            .sheet(item: Binding(get: { map.sharingGrid }, set: { map.sharingGrid = $0 })) { grid in
                GridShareSheet(store: map, grid: grid).environment(\.palette, palette).presentationDetents([.large])
            }
            .sheet(item: $frame.card) { card in
                LzCardSheet(card) { scale in
                    let picture = try await services.cardPicture(scale: scale, of: map)
                    return (picture.jpeg, picture.map)
                } excel: { form, jpeg in
                    try await services.client.generateExcel(form.fields, picture: jpeg)
                }
                .environment(\.palette, palette)
            }
            .sheet(isPresented: $frame.foreFlight) {
                ForeFlightSheet(workspace: services.foreFlight) {
                    // One sheet at a time: the overlay's comes once this one has gone.
                    frame.foreFlight = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        frame.overlay = OverlaySubject(map)
                    }
                }
                .environment(\.palette, palette)
            }
            .sheet(item: $frame.shared) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
            .sheet(item: $frame.overlay) { subject in
                MissionOverlaySheet(
                    maker: services.missionOverlay, content: subject.painter.content, shown: subject.shown, onTopo: subject.onTopo,
                    defaultName: services.foreFlight.defaultName
                ) { piece, plan in try await subject.painter.draw(piece, of: plan) }
                .environment(\.palette, palette)
            }
            .sheet(item: $frame.library) { tab in
                LibraryPage(
                    lz: services.lz, routes: services.routes, points: services.points, measures: services.measures,
                    threats: services.threats.offered && services.threats.store.saves ? services.threats : nil,
                    documents: services.documents.offered
                        ? LibraryPage.Documents(services.documents) {
                            frame.asked = $0
                        } upload: {
                            frame.pickDocuments(.library)
                        } : nil,
                    tab: tab
                ) { opened, id in
                    frame.library = nil
                    switch opened {
                    case .lz: frame.choose(.lz)
                    case .routes: frame.choose(.routes)
                    case .points: frame.choose(.imports)
                    case .threats:
                        frame.choose(.threats)
                        services.show(threatSet: id, on: map)
                    case .documents: break
                    }
                }
                .environment(\.palette, palette)
                .modifier(PackSight())
                .modifier(LibraryCopies(copies: services.packs.copies, map: map))
                .modifier(DocumentCover(frame: frame, map: map, presents: true, night: display.night))
            }
            .modifier(PackPresenters(frame: frame, map: map))
    }
}

extension RootView {
    /// Reads what was dropped (a file's own representation, under the name it had) and hands it to the review.
    func dropped(_ providers: [NSItemProvider]) {
        for provider in providers.prefix(ImportQueue.maxFiles) {
            let name = provider.suggestedName ?? "Dropped file"
            _ = provider.loadFileRepresentation(for: .item, openInPlace: false) { url, _, _ in
                guard let url, let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return }
                let file = (name: url.lastPathComponent.isEmpty ? name : url.lastPathComponent, bytes: bytes)
                Task { @MainActor in await services.imports.add([file]) }
            }
        }
    }
}

/// What a mission overlay is made of: the map as it was when it was asked for.
@MainActor
struct OverlaySubject: Identifiable {
    let id = UUID()
    let painter: OverlayPainter
    let shown: OverlayBox?
    let onTopo: Bool

    init?(_ map: MapStore) {
        guard let painter = try? OverlayPainter(map) else {
            map.toast = "The overlay could not be begun."
            return nil
        }
        (self.painter, shown, onTopo) = (painter, map.shownBox, map.style.id == "usgs-topo")
    }
}

/// What the frame shows, kept across a change of frame: the panel chosen, whether the phone's frame is hidden.
@MainActor @Observable
final class FrameState {
    var panel: Panel = .lz
    var hidden = false
    var searchOpen = false
    var searchText = ""
    var inspector = false
    var sidebar = true
    /// The system's file picker, from Import.
    var picking = false
    /// The phone's sheet is at its full height, over the map and what is said on it.
    var sheetTall = false
    /// The picker is for documents, which go here first where they may.
    var pickingDocuments: ImportDestination?
    /// A document asked for, until it is known where it opens; and the one over the frame.
    var asked: DocumentKey?
    var document: DocumentShown?
    /// The LZ card being made, as the open LZ/PZ was when it was asked for.
    var card: LzCardSheet.Subject?
    /// The Library page, open at a tab.
    var library: LibraryPage.Tab?
    /// Send to ForeFlight's sheet.
    var foreFlight = false
    /// The mission overlay being chosen or made, with what the map showed when it was asked for.
    var overlay: OverlaySubject?
    /// A file for the share sheet, from a shortcut.
    var shared: SharedURL?
    /// The workspace switcher.
    var switcher = false
    /// The phone's sheet is lowered to its header, so its panel is not in sight.
    var lowered = true

    /// Something covers the map: nobody is pointing at it, nor looking at the panel under it.
    var covered: Bool {
        card != nil || library != nil || overlay != nil || shared != nil || foreFlight || picking || switcher || document != nil
    }

    func clearSheets() {
        switcher = false
        (card, library, overlay, shared, foreFlight, picking) = (nil, nil, nil, nil, false, false)
        document = nil
    }

    /// Opens the picker for documents: the Library's page goes first, since the review is presented from the frame.
    func pickDocuments(_ prefer: ImportDestination) {
        let wait = library != nil
        library = nil
        Task {
            if wait { try? await Task.sleep(for: .milliseconds(600)) }
            pickingDocuments = prefer
            picking = true
        }
    }

    /// The Library's tab for the panel showing.
    var libraryTab: LibraryPage.Tab {
        switch panel {
        case .routes: .routes
        case .imports: .points
        case .threats: .threats
        default: .lz
        }
    }

    func toggleHidden() {
        hidden.toggle()
        if hidden { searchOpen = false }
    }

    func choose(_ panel: Panel) {
        self.panel = panel
        hidden = false
    }
}

/// The panels, in the bar's order: Pack first, while a pack is open.
enum Panel: String, CaseIterable, Identifiable {
    case pack, lz, routes, threats, imports

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pack: "Pack"
        case .lz: "LZ/PZ"
        case .routes: "Routes"
        case .threats: "Threats"
        case .imports: "Imports"
        }
    }

    var symbol: String {
        switch self {
        case .pack: "person.2"
        case .lz: "scope"
        case .routes: "point.topleft.down.to.point.bottomright.curvepath"
        case .threats: "exclamationmark.triangle"
        case .imports: "tray.and.arrow.down"
        }
    }

    /// Those there are now: Pack while one is open, Threats only for an account with them.
    @MainActor static func offered(_ services: AppServices) -> [Panel] {
        allCases.filter { ($0 != .threats || services.threats.offered) && ($0 != .pack || services.packs.home.open != nil) }
    }
}

/// A panel's contents.
struct PanelContent: View {
    let panel: Panel
    let map: MapStore
    var planElsewhere = false
    var pick: () -> Void = {}
    var openRoutes: () -> Void = {}
    var browse: () -> Void = {}
    var makeCard: () -> Void = {}
    var uploadDocument: () -> Void = {}
    /// The panel is in sight: nothing over it, and on a phone its sheet raised.
    var looking = true
    var opened: (Panel) -> Void = { _ in }
    @Environment(\.palette) private var palette
    @Environment(AppServices.self) private var services

    var body: some View {
        FinishedBanner(home: services.packs.home)
        if panel == .pack {
            PackPanel(
                model: services.packs.panel, home: services.packs.home, copies: services.packs.copies, looking: looking,
                members: { services.packs.members.open(invite: $0) },
                opened: { kind in
                    switch kind {
                    case .lz:
                        opened(.lz)
                        if let t = services.lz.session.active?.target { map.fly(to: LatLon(lat: t.lat, lon: t.lon), zoom: 16) }
                    case .routes: opened(.routes)
                    case .threats: opened(.threats)
                    case .point: opened(.imports)
                    }
                }, addFromLibrary: browse, documents: services.packDocuments(map, upload: uploadDocument))
        } else if panel == .lz {
            LzPanel(
                workspace: services.lz, planElsewhere: planElsewhere, crosshair: { map.camera?.center },
                makeCard: services.mayExport ? makeCard : nil, shareGrid: { map.sharingGrid = SharedGrid(at: $0, label: $1) }
            ) { at in
                map.fly(to: at, zoom: 16)
            }
        } else if panel == .routes {
            RoutesPanel(workspace: services.routes, measures: services.measures, planElsewhere: planElsewhere) { map.camera?.center }
        } else if panel == .imports {
            ImportsPanel(
                points: services.points, overlays: services.overlays, routes: services.routes, crosshair: { map.camera?.center },
                pick: pick, openRoutes: openRoutes)
        } else if services.threats.offered {
            ThreatsPanel(threats: services.threats, crosshair: { map.camera?.center }, pick: pick, browse: browse) { map.fly(to: $0) }
        }
    }
}

/// What the map's long press offers: a new LZ/PZ there, and a threat for an account with them.
@MainActor
func lzMenuItems(_ services: AppServices, _ map: MapStore, _ press: MapPress) -> [MapMenuItem] {
    // Nothing new goes into a read-only pack.
    guard services.packs.workspace.lock == nil else { return [] }
    var items = [
        MapMenuItem("New LZ/PZ here", symbol: "scope") {
            Task { _ = await services.lz.newAt(press.at) }
        }
    ]
    if services.threats.offered {
        items.append(MapMenuItem("Add threat here", symbol: "exclamationmark.triangle") { services.threats.beginAdd(at: press.at) })
    }
    return items
}

/// The account's menu: who is signed in, night mode, the version, sign-out (Android's `AccountButton`).
struct AccountMenu: View {
    let display: DisplaySettings
    /// Opens Send to ForeFlight; nil where the frame has a button of its own for it (the iPad's row).
    var foreFlight: (() -> Void)?
    var overlay: (() -> Void)?
    @Environment(AppServices.self) private var services

    var body: some View {
        Menu {
            if services.mayExport, foreFlight != nil || overlay != nil {
                Section {
                    if let foreFlight { Button("Send to ForeFlight…", systemImage: "airplane", action: foreFlight) }
                    if let overlay { Button("Mission overlay…", systemImage: "square.3.layers.3d", action: overlay) }
                }
            }
            Section(services.shell.auth.user.map { "Signed in as \($0.email)" } ?? "Not signed in") {
                Toggle("Night mode", systemImage: "moon", isOn: Binding(get: { display.night }, set: { display.night = $0 }))
                if services.shell.auth.user != nil {
                    Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right") { Task { await services.shell.signOut() } }
                }
            }
            Section { Text("EZ/PZ \(AppInfo.version) (\(AppInfo.build))") }
        } label: {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 20, weight: .semibold))
                .frame(width: Metrics.mapControl, height: Metrics.mapControl)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .mapGlass(Circle())
        .accessibilityLabel("Account")
    }
}

/// The packs' part of the root: who packs run for is asked again as things change, what they say is said, the panels follow the open pack.
struct PackFollower: ViewModifier {
    let map: MapStore
    let frame: FrameState
    @Environment(AppServices.self) private var services

    private var packs: PackServices { services.packs }
    private var home: PackHome { packs.home }

    func body(content: Content) -> some View {
        content
            .onAppear {
                packs.say(on: map) { frame.library = $0 }
                packs.panel.read = { frame.asked = $0 }
                map.movedByHand = { if !frame.covered { packs.point($0) } }
            }
            // An invitation link, once the person can accept it.
            .task(id: "\(services.shell.inviteToken ?? "") \(home.available)") { await packs.invite(services.shell, map: map) }
            // A pack that opens shows its panel; one that is left takes it away.
            .onChange(of: home.arrivals) {
                frame.choose(.pack)
                guard let wanted = packs.newPack.libraryFor else { return }
                packs.newPack.libraryFor = nil
                guard wanted == home.open?.uuid else { return }
                Task {
                    // The form's sheet is still going.
                    try? await Task.sleep(for: .milliseconds(700))
                    frame.library = .lz
                }
            }
            .onChange(of: home.open?.uuid) { _, open in
                if open == nil, frame.panel == .pack { frame.choose(.lz) }
                packs.point(nil)
            }
            .onChange(of: frame.covered) { _, covered in if covered { packs.point(nil) } }
            // Every sheet is presented from the phone's own: a hidden frame comes back for it.
            .onChange(of: asking) { _, asking in if asking { frame.hidden = false } }
            .onChange(of: services.threats.store.sets.map(\.id)) { packs.workspace.threatsChanged() }
            // One thing is held at a time: a threat just added puts down what was held of the LZ/PZ.
            .onChange(of: services.threats.heldEntry?.id) { _, held in if held != nil { services.lz.editor.deselect() } }
    }

    private var asking: Bool {
        packs.newPack.isOpen || packs.members.isOpen || packs.teams.isOpen || packs.copies.add != nil || packs.copies.update != nil
            || packs.copies.save != nil || home.question != nil || frame.switcher
    }
}

/// The open pack and what is offered of packs, for the panels under it.
struct PackSight: ViewModifier {
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        content.environment(\.pack, services.packs.workspace.glance).environment(\.packLinks, services.packs.links)
    }
}

/// Everyone else's pointers, read where they are drawn: a pack's people change many times a second, and nothing else is drawn again.
struct PackPointers: View {
    let map: MapStore
    @Environment(AppServices.self) private var services
    var body: some View { PointersOverlay(store: map, pointers: services.packs.pointers) }
}

/// Import and the Library, each a button on the row (their screens are I6 and I4).
struct RowButton: View {
    let title: String
    let symbol: String
    let showTitle: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                if showTitle { Text(title).font(.subheadline.weight(.semibold)).lineLimit(1) }
            }
            .padding(.horizontal, showTitle ? 14 : 0)
            .frame(minWidth: 40, minHeight: 40)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .mapGlass()
        .frame(minHeight: Metrics.mapControl)
        .accessibilityLabel(title)
    }
}
