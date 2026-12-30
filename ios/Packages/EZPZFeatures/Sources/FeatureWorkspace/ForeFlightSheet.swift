import CoreDocuments
import DesignSystem
import ForeFlight
import SwiftUI

/// Send to ForeFlight (docs/IOS_PLAN.md §3.6): what goes, each choice saying what it carries, the pack's name, and one button that
/// builds the content pack on this device and opens the share sheet, ForeFlight among its apps. The classification notice is on it.
public struct ForeFlightSheet: View {
    @Bindable var workspace: ForeFlightWorkspace
    @State private var name: String
    @State private var sharing: SharedURL?
    /// What came of a drag, where there is something to say.
    @State private var dragged: String?
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    /// Opens the mission overlay's sheet in place of this one.
    private let overlay: () -> Void

    public init(workspace: ForeFlightWorkspace, overlay: @escaping () -> Void) {
        self.workspace = workspace
        self.overlay = overlay
        _name = State(initialValue: workspace.defaultName)
    }

    private static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    private var rows: [(key: WritableKeyPath<ForeFlightWorkspace.Choices, Bool>, title: String, text: String, available: Bool)] {
        let c = workspace.contents
        let threats = workspace.threatCount
        return [
            (
                \.pack.routes, "Routes",
                c.routes > 0 ? "\(Self.plural(c.routes, "route")), \(Self.plural(c.routePoints, "waypoint"))" : "No routes", c.routes > 0
            ),
            (
                \.pack.lzs, "LZ/PZs",
                c.lzs > 0 ? "\(Self.plural(c.lzs, "LZ/PZ")) with \(c.lzs == 1 ? "its" : "their") graphics and backstops" : "No LZ/PZs",
                c.lzs > 0
            ),
            (
                \.cards, "LZ cards",
                workspace.cardCount > 0
                    ? "\(Self.plural(workspace.cardCount, "card")), each a PDF on its waypoint" : "No analysed LZ/PZs",
                workspace.cardCount > 0 && workspace.choices.pack.lzs
            ),
            (
                \.pack.measures, "Control measures",
                c.lines > 0 ? "\(Self.plural(c.lines, "line")): FLOTs and phase lines" : "No FLOTs or phase lines", c.lines > 0
            ),
            (
                \.threats, "Threats",
                threats > 0
                    ? threats == 1
                        ? "1 threat with its terrain mask (made by the server)"
                        : "\(threats) threats with their terrain masks (made by the server)" : "No threats are open",
                threats > 0
            ),
            (\.pack.grid, "MGRS grid", "Lines over the mission's area", c.routes + c.lzs + c.points > 0),
            (
                \.pack.points, "Local points", c.points > 0 ? "\(Self.plural(c.points, "point")), as waypoints" : "No local points",
                c.points > 0
            ),
        ]
    }

    private func binding(
        _ row: (key: WritableKeyPath<ForeFlightWorkspace.Choices, Bool>, title: String, text: String, available: Bool)
    )
        -> Binding<Bool>
    {
        Binding(
            get: { row.available && workspace.choices[keyPath: row.key] },
            set: { workspace.choices[keyPath: row.key] = $0 })
    }

    /// What is sent: only what is chosen and there to send.
    private var sendable: Bool { rows.contains { $0.available && $0.key != \.cards && workspace.choices[keyPath: $0.key] } }

    /// The mission's documents, each ticked for this pack alone, and the LZ/PZ whose waypoint opens them.
    @ViewBuilder private var papers: some View {
        let documents = workspace.documents()
        if !documents.isEmpty {
            let can = workspace.choices.pack.lzs && !workspace.places.isEmpty
            Section {
                ForEach(documents) { document in
                    Toggle(
                        isOn: Binding(
                            get: { can && workspace.ticked.contains(document.id) },
                            set: { if $0 { workspace.ticked.insert(document.id) } else { workspace.ticked.remove(document.id) } })
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(document.name)
                            Text(document.detail).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                        }
                    }
                }
                if can, workspace.places.count > 1, !workspace.ticked.isEmpty {
                    Picker(
                        "On the waypoint of",
                        selection: Binding(
                            get: { workspace.documentsOn ?? workspace.places.first?.id ?? "" }, set: { workspace.documentsOn = $0 })
                    ) {
                        ForEach(workspace.places, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
            } header: {
                Text("Documents")
            } footer: {
                Text(
                    can
                        ? "Each goes as a PDF on an LZ/PZ's waypoint. Tick them each time."
                        : "A document goes on an LZ/PZ's waypoint: open one with a target, and send the LZ/PZs.")
            }
            .disabled(!can || workspace.building)
        }
    }

    public var body: some View {
        NavigationStack {
            Form {
                if let doing = workspace.doing { Section { ProgressView(doing).frame(maxWidth: .infinity) } }
                if let error = workspace.error {
                    Section { Text(error).foregroundStyle(palette.error) }
                }
                // Beside ForeFlight on an iPad the window is a phone's width, with no toolbar: the sheet has the pack to drag.
                if UIDevice.current.userInterfaceIdiom == .pad, sendable {
                    Section {
                        Label("Drag this onto ForeFlight beside EZ/PZ", systemImage: "hand.draw")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onDrag { PackDrag.provider(workspace, name: name) { dragged = $0 } }
                            .accessibilityHint("Drags the content pack as a file. Send does the same with the share sheet.")
                        if let dragged { Text(dragged).font(.footnote).foregroundStyle(palette.onSurfaceVariant) }
                    }
                }
                if let leftOut = workspace.leftOut {
                    Section { Label(leftOut, systemImage: "exclamationmark.circle").foregroundStyle(palette.onSurface) }
                }
                Section {
                    TextField("Name", text: $name).textInputAutocapitalization(.characters).autocorrectionDisabled()
                } header: {
                    Text("Pack name")
                } footer: {
                    Text("Sent again under the same name, it is a newer version of the same pack.")
                }
                Section("Send") {
                    ForEach(rows, id: \.title) { row in
                        Toggle(isOn: binding(row)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title)
                                Text(row.text).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                            }
                        }
                        .disabled(!row.available || workspace.building)
                    }
                }
                papers
                Section {
                    Button("Make one picture instead…", systemImage: "square.3.layers.3d", action: overlay).disabled(workspace.building)
                } footer: {
                    Text("A mission overlay: everything on the map but the LZ/PZ as one map layer, with or without the USGS topo map.")
                }
                Section {
                    Text(
                        "Not authorised for CUI or classified information. Only the threats go to the server, to have their masks drawn; nothing is kept. Send only documents that are unclassified. A card's map comes from USGS or the FAA. Open the pack in ForeFlight from the share sheet, or AirDrop it to the iPad that runs it."
                    )
                    .font(.footnote).foregroundStyle(palette.onSurfaceVariant)
                }
            }
            .navigationTitle("Send to ForeFlight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if workspace.building {
                        ProgressView().accessibilityLabel("Making the content pack")
                    } else {
                        Button("Send") {
                            Task {
                                if let file = await workspace.send(name: name), let url = SharedFiles.write(file) {
                                    sharing = SharedURL(url: url)
                                } else if workspace.error == nil {
                                    workspace.error = "The content pack could not be made ready to share."
                                }
                            }
                        }
                        .disabled(!sendable)
                    }
                }
            }
            .task {
                workspace.ticked = []
                await workspace.refresh()
            }
            // Once shared the sheet goes, unless something was left out of the pack, which it stays to say.
            .sheet(item: $sharing, onDismiss: { if workspace.leftOut == nil { dismiss() } }) { shared in
                ShareSheet(url: shared.url).presentationDetents([.medium, .large])
            }
        }
    }
}
