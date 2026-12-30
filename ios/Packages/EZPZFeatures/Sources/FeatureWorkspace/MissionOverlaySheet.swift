import CoreDocuments
import CoreFormats
import CoreMap
import DesignSystem
import SwiftUI
import UIKit

/// A mission overlay (the web's `MissionOverlayDialog`; docs/IOS_PLAN.md §3.2): everything planned on the map but the LZ/PZ as one map
/// layer for ForeFlight, its area, base map, detail and file chosen here with what each comes to, drawn in pieces on this device and put
/// together by the server, then handed to the share sheet.
public struct MissionOverlaySheet: View {
    @Bindable var maker: MissionOverlayMaker
    private let content: OverlayContent
    private let mission: OverlayBox?
    private let shown: OverlayBox?
    private let draw: @MainActor (OverlayContent.Piece, OverlayPlan) async throws -> Data
    @State private var whole: Bool
    @State private var base: OverlayPlan.Base
    @State private var lighter = false
    @State private var format = OverlayPlan.Format.mbtiles
    @State private var name: String
    @State private var chosen: Chosen?
    @State private var sharing: SharedURL?
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    /// The plan for what is chosen, worked out off the main actor: a long line crosses thousands of pieces.
    private struct Chosen: Equatable {
        let key: Key
        let finest: OverlayPlan
        let lighter: OverlayPlan?
        let limitedBy: OverlayPlan.Limit
        let plan: OverlayPlan
        let pieces: [OverlayContent.Piece]
    }

    private struct Key: Equatable {
        let whole: Bool
        let base: OverlayPlan.Base
        let lighter: Bool
        let format: OverlayPlan.Format
    }

    public init(
        maker: MissionOverlayMaker, content: OverlayContent, shown: OverlayBox?, onTopo: Bool, defaultName: String,
        draw: @escaping @MainActor (OverlayContent.Piece, OverlayPlan) async throws -> Data
    ) {
        self.maker = maker
        self.content = content
        self.shown = shown
        self.draw = draw
        mission = content.bounds
        _whole = State(initialValue: content.bounds != nil)
        // The screen's own base only where it is one that may go in a file.
        _base = State(initialValue: onTopo ? .usgsTopo : .none)
        _name = State(initialValue: "\(defaultName) OVERLAY")
    }

    private static let top = "stands"

    private var key: Key { Key(whole: whole, base: base, lighter: lighter, format: format) }
    private var area: OverlayBox? { whole ? mission : shown }

    public var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    if let error = maker.error {
                        Section {
                            Text(error).foregroundStyle(palette.error)
                            if maker.waiting != nil {
                                Button("Fetch the file again", systemImage: "arrow.down.circle") { maker.downloadAgain() }
                            }
                        }
                        .id(Self.top)
                    }
                    if maker.busy { Section { working }.id(Self.top) }
                    Group {
                        Section {
                            Picker("Area", selection: $whole) {
                                Text("The whole mission").tag(true)
                                Text("The map as shown").tag(false)
                            }
                            .pickerStyle(.segmented).disabled(mission == nil || shown == nil)
                        } header: {
                            Text("Area")
                        } footer: {
                            Text(areaWords)
                        }
                        Section {
                            Picker("Base map", selection: $base) {
                                Text("None").tag(OverlayPlan.Base.none)
                                Text("USGS topo").tag(OverlayPlan.Base.usgsTopo)
                            }
                            .pickerStyle(.segmented)
                        } header: {
                            Text("Base map")
                        } footer: {
                            Text(
                                base == .none
                                    ? "Only what is planned, see-through, over whichever chart ForeFlight shows under it."
                                    : "The USGS topographic map under it, down to about 1:20,000. United States only; ForeFlight's chart does not show through."
                            )
                        }
                        Section {
                            Picker("File", selection: $format) {
                                ForEach(OverlayPlan.Format.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                        } header: {
                            Text("File")
                        } footer: {
                            Text(
                                format == .mbtiles
                                    ? "ForeFlight's map layer file, sharp at every zoom. Works on every subscription."
                                    : "One image in latitude and longitude, at most 10,000 pixels a side. ForeFlight takes it with Military Flight Bag; ATAK and GIS apps open it too."
                            )
                        }
                        Section {
                            Picker("Detail", selection: $lighter) {
                                Text("Finest").tag(false)
                                Text("Lighter").tag(true)
                            }
                            .pickerStyle(.segmented).disabled(chosen?.lighter == nil)
                        } header: {
                            Text("Detail")
                        } footer: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(detailWords)
                                if !comesTo.isEmpty { Text(comesTo) }
                            }
                        }
                        Section {
                            TextField("Layer name", text: $name).textInputAutocapitalization(.characters).autocorrectionDisabled()
                        } header: {
                            Text("Layer name")
                        } footer: {
                            Text("What ForeFlight lists it as in Map Layers, and the file's name.")
                        }
                    }
                    .disabled(maker.busy)
                    Section {
                        Text(
                            "In it: the routes, control measures, threats, local points and overlays shown on the map. The LZ/PZ stays out, with the base map on the screen and the MGRS grid. It is a picture: hide what should not go in first. What is drawn goes to the server to make the file, which it keeps for 30 minutes. Not authorised for CUI or classified information."
                        )
                        .font(.footnote).foregroundStyle(palette.onSurfaceVariant)
                    }
                }
                // How it stands is at the top: said where the person has scrolled past it, it would not be seen.
                .onChange(of: maker.busy) { withAnimation { scroll.scrollTo(Self.top, anchor: .top) } }
            }
            .navigationTitle("Mission overlay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if maker.busy { Button("Stop") { maker.stop() } } else { Button("Cancel") { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Make") { make() }.disabled(maker.busy || chosen?.key != key || nothing)
                }
            }
            .interactiveDismissDisabled(maker.busy)
            .task(id: key) { await work() }
            .onChange(of: maker.file) { _, file in
                guard let file else { return }
                maker.file = nil
                sharing = SharedURL(url: file)
            }
            // The server lets go of a job nobody asks about, and the device cannot draw while it is locked.
            .onChange(of: maker.busy, initial: true) { _, busy in UIApplication.shared.isIdleTimerDisabled = busy }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
                if maker.busy { maker.stop() }
            }
            .sheet(item: $sharing, onDismiss: { dismiss() }) { shared in
                ShareSheet(url: shared.url).presentationDetents([.medium, .large])
            }
        }
    }

    /// Without a base map there must be something drawn.
    private var nothing: Bool { chosen?.pieces.isEmpty == true && base == .none }

    @ViewBuilder private var working: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch maker.stage {
            case .starting, nil:
                ProgressView("Starting…")
            case .drawing(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("Drawing piece \(OverlayPlan.commas(min(done + 1, total))) of \(OverlayPlan.commas(total))…")
                }
            case .making(let job):
                let running = job?.state == "running" && (job?.total ?? 0) > 0
                ProgressView(value: running ? Double(job?.done ?? 0) : 0, total: running ? Double(job?.total ?? 1) : 1) {
                    Text(MissionOverlayMaker.words(job, format: format))
                }
            case .downloading(let part):
                ProgressView(value: min(1, max(0, part))) { Text("Bringing the file here…") }
            }
            Text("Keep EZ/PZ open until it is done.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private var areaWords: String {
        guard let area else { return "Nothing is planned on the map yet." }
        let size = OverlayPlan.words(area: area)
        if mission == nil { return "Nothing is planned on the map yet, so what the screen shows · \(size)" }
        return whole ? "Everything planned on the map · \(size)" : "What the screen shows now · \(size)"
    }

    private var detailWords: String {
        guard let chosen else { return "Working it out…" }
        let p = chosen.plan
        let what =
            "About \(p.scaleWords) · \(p.resolutionWords.replacingOccurrences(of: "about ", with: "")) · \(p.pixelWords) pixels."
        if chosen.plan != chosen.finest { return what + " A quarter the size, quicker to make and send." }
        switch chosen.limitedBy {
        case .base: return what + " The USGS topo map has no more detail than this."
        case .size:
            return what
                + (format == .geotiff
                    ? " As much as a GeoTIFF of 10,000 pixels a side holds for this area."
                    : " As much as an MBTiles file holds for this area.")
        case .zoom: return what
        }
    }

    /// What it comes to, said before it is started.
    private var comesTo: String {
        guard let chosen else { return "" }
        if nothing { return "Nothing is drawn in this area." }
        var out: [String] = []
        let plan = chosen.plan
        if chosen.pieces.count < plan.pieces {
            out.append(
                "Draws \(OverlayPlan.commas(chosen.pieces.count)) of its \(OverlayPlan.commas(plan.pieces)) pieces of map, where something is planned."
            )
        }
        if let estimate = plan.estimate, let tiles = plan.tiles {
            out.append(
                "About \(OverlayPlan.commas(tiles)) tiles, \(OverlayPlan.words(bytes: estimate.bytes)); the server takes \(OverlayPlan.words(seconds: estimate.seconds)) to make it."
            )
        }
        return out.joined(separator: " ")
    }

    private func work() async {
        guard let area else { return chosen = nil }
        let (key, content) = (key, content)
        let made = await Task.detached(priority: .userInitiated) {
            let plans = OverlayPlan.plans(area, format: key.format, base: key.base)
            let plan = key.lighter ? plans.lighter ?? plans.finest : plans.finest
            return Chosen(
                key: key, finest: plans.finest, lighter: plans.lighter, limitedBy: plans.limitedBy, plan: plan,
                pieces: content.pieces(of: plan))
        }.value
        if !Task.isCancelled { chosen = made }
    }

    private func make() {
        guard let chosen, chosen.key == key, let place = SharedFiles.place(OverlayPlan.fileName(name, format)) else { return }
        maker.make(chosen.plan, name: name, pieces: chosen.pieces, to: place) { [draw] piece in try await draw(piece, chosen.plan) }
    }
}
