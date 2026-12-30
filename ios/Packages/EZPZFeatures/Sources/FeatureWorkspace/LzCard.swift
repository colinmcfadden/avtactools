import CoreDocuments
import CoreGeo
import CoreModel
import CorePlanning
import DesignSystem
import ForeFlight
import SwiftUI

/// The open LZ/PZ's card: its name and *Save* (which names it: autosave stays, owner decision 1), its grid, the analysis, the summary
/// tiles with the slope's call and profile, how the slope map and the LZ box are drawn, and the weather.
struct LzCard: View {
    @Bindable var workspace: LzWorkspace
    let diagram: Diagram
    let show: (LatLon) -> Void
    /// Opens the LZ card's sheet; nil for an account without exports.
    let makeCard: (() -> Void)?
    let shareGrid: (LatLon, String?) -> Void
    @State private var naming = false
    @State private var typed = ""
    @State private var refusal: String?
    @FocusState private var nameFocused: Bool
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @Environment(\.pack) private var pack

    private var locked: Bool { pack?.locks(diagram.id) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(diagram.name).font(.title3.weight(.bold)).lineLimit(2)
                    if let grid = diagram.target?.mgrs {
                        Button {
                            if let t = diagram.target { show(LatLon(lat: t.lat, lon: t.lon)) }
                        } label: {
                            Text(grid).font(.system(.subheadline, design: .monospaced)).foregroundStyle(palette.onSurfaceVariant)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Target \(grid). Shows it on the map")
                        .contextMenu {
                            Button("Share grid…", systemImage: "square.and.arrow.up", action: shareTarget)
                            Button("Show in ForeFlight", systemImage: "airplane", action: showInForeFlight)
                        }
                    }
                }
                Spacer()
                if pack?.item(of: diagram.id) == nil { saveButton }
                Menu {
                    if !locked { Button("Rename…", systemImage: "pencil") { startNaming() } }
                    if pack?.item(of: diagram.id) != nil {
                        PackItemItems(id: diagram.id) { Task { await workspace.close(diagram.id) } }
                    } else {
                        if diagram.status != .draft { AddToPackItems(kind: .lz, record: diagram.id, name: diagram.name) }
                        Button("Close", systemImage: "xmark") { Task { await workspace.close(diagram.id) } }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("More for \(diagram.name)")
            }
            PackSavedLine(id: diagram.id)
            if naming { nameField }
            analysisRow.disabled(locked)
            if let tiles = workspace.summary { SummaryTiles(tiles: tiles) }
            if diagram.status == .analyzed { viewControls }
            if diagram.status == .analyzed { WeatherTiles(workspace: workspace, diagram: diagram) }
            if diagram.target != nil {
                BarRow {
                    if let makeCard, diagram.status == .analyzed {
                        BarButton(title: "LZ card", symbol: "doc.richtext", prominent: false, role: nil, action: makeCard)
                    }
                    BarButton(title: "Share grid", symbol: "qrcode", prominent: false, role: nil, action: shareTarget)
                    BarButton(title: "ForeFlight", symbol: "airplane", prominent: false, role: nil, action: showInForeFlight)
                        .accessibilityLabel("Show in ForeFlight")
                }
            }
        }
        .padding(16)
        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: Metrics.radiusLG))
        .onChange(of: workspace.analysis.status) { old, new in
            if old.runningId != nil, new == .idle { workspace.analysisSettled() }
        }
    }

    /// The target in ForeFlight's map, by its own link; without ForeFlight on this device, the grid's share sheet instead.
    private func showInForeFlight() {
        guard let t = diagram.target, let url = ForeFlightLinks.place(LatLon(lat: t.lat, lon: t.lon)) else { return }
        openURL(url) { opened in if !opened { shareTarget() } }
    }

    private func shareTarget() {
        if let t = diagram.target { shareGrid(LatLon(lat: t.lat, lon: t.lon), workspace.activeSaved ? diagram.name : nil) }
    }

    @ViewBuilder private var saveButton: some View {
        if workspace.activeSaved {
            Label("Saved", systemImage: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(palette.success)
                .contextMenu { Button("Rename…", systemImage: "pencil") { startNaming() } }
                .onTapGesture { startNaming() }
                .accessibilityHint("Renames it")
        } else if diagram.status != .analyzed {
            Text("Analyze to save").font(.caption).foregroundStyle(palette.onSurfaceVariant)
                .onTapGesture { startNaming() }
        } else {
            Button("Save") { startNaming() }.buttonStyle(.bordered)
        }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Name", text: $typed)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.done)
                    .focused($nameFocused)
                    .onSubmit(commitName)
                Button("Save", action: commitName).buttonStyle(.borderedProminent)
                Button("Cancel") { naming = false }.buttonStyle(.bordered)
            }
            if let refusal { Text(refusal).font(.caption).foregroundStyle(palette.error) }
        }
    }

    private func startNaming() {
        typed = LzNames.isMadeUp(diagram.name) ? "" : diagram.name
        refusal = nil
        naming = true
        nameFocused = true
    }

    private func commitName() {
        if let why = workspace.rename(typed) { refusal = why } else { naming = false }
    }

    @ViewBuilder private var analysisRow: some View {
        let status = workspace.analysis.status
        switch status {
        case .running(let id, let stage) where id == diagram.id:
            HStack {
                ProgressView()
                Text(stage == .findingArea ? "Finding the landing area…" : "Measuring the slope…").font(.callout)
                Spacer()
                Button("Stop") { workspace.analysis.cancel() }.buttonStyle(.bordered)
            }
        case .failed(let id, let message) where id == diagram.id:
            Banner(message, tone: .error) { workspace.analysis.dismiss() }
            Button("Try again") { workspace.analyze() }.buttonStyle(.bordered)
        default:
            if diagram.target != nil {
                Button {
                    workspace.analyze()
                } label: {
                    Label(diagram.status == .analyzed ? "Re-analyze" : "Analyze LZ/PZ", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(status.runningId != nil)
                if let other = status.runningId, other != diagram.id {
                    Text("Another LZ/PZ is being analysed: one runs at a time.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
                }
            }
        }
    }

    private var viewControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Slope map", isOn: $workspace.slopeShown)
            if workspace.slopeShown {
                HStack {
                    Text("Opacity").font(.callout)
                    Slider(
                        value: Binding(get: { Double(workspace.slopeOpacity) }, set: { workspace.slopeOpacity = Int($0) }),
                        in: Double(SlopeOpacity.min)...Double(SlopeOpacity.max), step: Double(SlopeOpacity.step)
                    )
                    .accessibilityLabel("Slope map opacity")
                    .accessibilityValue("\(workspace.slopeOpacity) percent")
                    Text("\(workspace.slopeOpacity)%").font(.callout.monospacedDigit()).frame(width: 48, alignment: .trailing)
                }
            }
            Toggle(
                "LZ box", isOn: Binding(get: { diagram.view.showLZOutline }, set: { workspace.setBoundaryShown($0) }))
        }
        .font(.callout)
    }
}

/// The summary tiles (the web's `MissionSummary`): capacity for the mission aircraft, area, elevation and the slope's call, with the
/// profile of the ground along and across the landing heading under them.
struct SummaryTiles: View {
    let tiles: LzSummaryTiles
    @State private var profileOpen = true
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                Tile(title: "Capacity", value: "\(tiles.capacity)", caption: tiles.aircraft)
                Tile(title: "Area", value: "\(Words.withCommas(tiles.areaSqFt)) ft²", caption: nil)
                Tile(title: "Elevation", value: tiles.elevation.map(Words.feet) ?? "--", caption: nil)
                slope
            }
            if let profile = tiles.profile {
                Button {
                    profileOpen.toggle()
                } label: {
                    Label("Slope profile", systemImage: profileOpen ? "chevron.up" : "chevron.down")
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(palette.outlineVariant))
                }
                .buttonStyle(.plain)
                if profileOpen {
                    ProfileGraph(line: profile.along, title: "Along the landing heading")
                    ProfileGraph(line: profile.across, title: "Across it")
                }
            }
        }
    }

    @ViewBuilder private var slope: some View {
        switch tiles.slope {
        case .measuring: Tile(title: "Slope", value: "…", caption: "Measuring")
        case .unavailable(let words): Tile(title: "Slope", value: "--", caption: words)
        case .measured(let call, let source, _):
            Tile(
                title: "Slope", value: call.label,
                caption: ([String(format: "%.1f°", call.maxDeg)] + call.lines + [tiles.landingLeg, source].compactMap(\.self)).joined(
                    separator: "\n"),
                tint: call.level == .danger ? palette.error : call.level == .warning ? palette.warning : palette.success)
        }
    }
}

struct Tile: View {
    let title: String
    let value: String
    let caption: String?
    var tint: Color?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(palette.onSurfaceVariant)
            Text(value).font(.headline).foregroundStyle(tint ?? palette.onSurface).lineLimit(2).minimumScaleFactor(0.7)
            if let caption {
                Text(caption).font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(10)
        .background(palette.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

/// The ground along one line through the LZ: its heights, the LZ shaded, and what the ground does through it in words. The height
/// axis spans at least 30 ft, so gentle ground is not drawn as steep.
struct ProfileGraph: View {
    let line: SlopeProfile.Line
    let title: String
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title) · \(line.heading)°").font(.caption.weight(.semibold))
            Canvas { context, size in
                let xs = line.distancesFt
                let ys = line.elevationsFt.compactMap { $0 }
                guard let x0 = xs.first, let x1 = xs.last, x1 > x0, let lo = ys.min(), let hi = ys.max() else { return }
                let mid = (lo + hi) / 2
                let span = max(30, hi - lo) * 1.1
                func px(_ x: Double) -> CGFloat { CGFloat((x - x0) / (x1 - x0)) * size.width }
                func py(_ y: Double) -> CGFloat { size.height / 2 - CGFloat((y - mid) / span) * size.height }
                if let lz = line.lz, lz.count == 2 {
                    let a = px(min(lz[0], lz[1]))
                    let b = px(max(lz[0], lz[1]))
                    context.fill(Path(CGRect(x: a, y: 0, width: b - a, height: size.height)), with: .color(palette.accent.opacity(0.16)))
                }
                var ground = Path()
                var started = false
                for (x, y) in zip(xs, line.elevationsFt) {
                    guard let y else {
                        started = false
                        continue
                    }
                    let p = CGPoint(x: px(x), y: py(y))
                    if started { ground.addLine(to: p) } else { ground.move(to: p) }
                    started = true
                }
                context.stroke(ground, with: .color(palette.onSurface), lineWidth: 2)
            }
            .frame(height: 72)
            .background(palette.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
            Text(line.words).font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The weather at the open LZ/PZ: the station's wind, temperature and altimeter with its flight category, how old the report is, and
/// the NOTAMs within 10 nm ("could not search" is never "none").
struct WeatherTiles: View {
    let workspace: LzWorkspace
    let diagram: Diagram
    @State private var notamsOpen = false
    @Environment(\.palette) private var palette

    var body: some View {
        let state = workspace.weather.state(of: diagram.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel("Weather")
                Spacer()
                if state.fetching { ProgressView().controlSize(.small) }
                Button("Refresh") {
                    if let t = diagram.target { workspace.weather.refresh(diagram.id, at: LatLon(lat: t.lat, lon: t.lon)) }
                }
                .font(.callout)
                .disabled(state.fetching)
            }
            if let snapshot = state.snapshot {
                if let o = snapshot.observation {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        Tile(title: "Wind", value: Words.wind(o), caption: nil)
                        Tile(title: "Temp", value: o.tempC.map { "\(Words.number($0))°C" } ?? "--", caption: nil)
                        Tile(title: "Altimeter", value: o.altimeterInHg.map { String(format: "%.2f", $0) } ?? "--", caption: nil)
                        Tile(title: o.stationId, value: o.flightCategory ?? "--", caption: "\(Words.number(o.distanceMiles)) mi")
                    }
                } else {
                    Text("No station reported.").font(.callout)
                }
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let now = Int64(context.date.timeIntervalSince1970 * 1000)
                    Text("Fetched \(snapshot.age(now))\(snapshot.isStale(now) ? ". This report is old." : ".")")
                        .font(.caption).foregroundStyle(snapshot.isStale(now) ? palette.warning : palette.onSurfaceVariant)
                }
                notams(snapshot.notams)
            } else if !state.fetching {
                Text("No report yet.").font(.callout).foregroundStyle(palette.onSurfaceVariant)
            }
            if let failure = state.failure { Text(failure).font(.caption).foregroundStyle(palette.error) }
        }
    }

    @ViewBuilder private func notams(_ notams: Notams) -> some View {
        switch notams {
        case .clear: Text("No NOTAMs within 10 nm.").font(.callout)
        case .unavailable:
            Text("NOTAMs could not be searched. Do not take that to mean there are none: check them before flight.")
                .font(.callout).foregroundStyle(palette.warning).fixedSize(horizontal: false, vertical: true)
        case .listed(let groups):
            DisclosureGroup("\(notams.count) NOTAMs within 10 nm", isExpanded: $notamsOpen) {
                ForEach(groups, id: \.title) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.title).font(.caption.weight(.bold))
                        ForEach(group.texts, id: \.self) { Text($0).font(.caption.monospaced()).textSelection(.enabled) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.callout)
        }
    }
}

/// Numbers as a station or a crew would say them, with no locale (a device's could write other digits).
enum Words {
    static func withCommas(_ n: Int64) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return (n < 0 ? "-" : "") + out
    }

    /// The grid's elevation as the server wrote it, with its unit when it is a bare number of feet.
    static func feet(_ text: String) -> String {
        text.allSatisfy { $0.isASCII && ($0.isNumber || $0 == "." || $0 == "-") } ? "\(text) ft" : text
    }

    static func number(_ x: Double) -> String {
        x.rounded() == x ? String(Int64(x)) : String(format: "%.1f", x)
    }

    static func wind(_ o: WeatherObservation) -> String {
        guard let speed = o.windSpeedKt else { return "--" }
        let from = o.windVariable ? "VRB" : o.windFromDegrees.map { String(format: "%03d°", $0) } ?? "--"
        let gust = o.windGustKt.map { " G\(number($0))" } ?? ""
        return "\(from) \(number(speed)) kt\(gust)"
    }
}
