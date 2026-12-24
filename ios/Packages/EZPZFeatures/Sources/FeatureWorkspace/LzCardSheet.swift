import CoreDocuments
import CoreMap
import CoreModel
import DesignSystem
import SwiftUI

/// An LZ card (the web's `ExportModal`): its picture, drawn off the screen from the map, what it says, filled from the LZ/PZ and then the
/// person's to change, and the files it can be: a page drawn on this device, the workbook the server fills, or the picture alone.
public struct LzCardSheet: View {
    /// The picture of the area at a scale of the standard one, and the words for the map it is on when that is not the screen's.
    public typealias Capture = (_ scale: Double) async throws -> (jpeg: Data, map: String?)
    public typealias Excel = (_ form: LzCardForm, _ jpeg: Data) async throws -> Data

    /// What the sheet is about, read when it opens: the card is of the LZ/PZ as it was then.
    public struct Subject: Identifiable {
        public let id = UUID()
        let form: LzCardForm
        let scale: Double
        let tooClose: Bool
        let notams: [NotamGroup]

        @MainActor public init?(_ workspace: LzWorkspace) {
            guard let d = workspace.session.active, d.status == .analyzed, let t = d.target else { return nil }
            form = LzCardForm(workspace.flown(d), named: workspace.activeSaved)
            scale = CaptureArea.scale(around: LatLon(lat: t.lat, lon: t.lon), holding: DiagramGeometry.boundary(d))
            tooClose = !workspace.editor.alerts.isEmpty
            notams = if case .listed(let groups)? = workspace.weather.state(of: d.id).snapshot?.notams { groups } else { [] }
        }
    }

    private let subject: Subject
    private let capture: Capture
    private let excel: Excel
    @State private var form: LzCardForm
    @State private var scale: Double
    @State private var picture: UIImage?
    @State private var jpeg: Data?
    @State private var mapWords: String?
    @State private var problem: String?
    @State private var making = false
    @State private var sharing: SharedURL?
    @State private var askClose: Kind?
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    private enum Kind { case pdf, excel, image }

    public init(_ subject: Subject, capture: @escaping Capture, excel: @escaping Excel) {
        self.subject = subject
        self.capture = capture
        self.excel = excel
        _form = State(initialValue: subject.form)
        _scale = State(initialValue: subject.scale)
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section { drawn }
                if let problem {
                    Banner(problem, tone: .error) { self.problem = nil }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                Section("The LZ/PZ") {
                    choice("Type", $form.label, LzCardForm.labels)
                    field("Name", $form.name)
                    Menu {
                        ForEach(LzCardNames.suggestions(form.label, form.name).prefix(30), id: \.self) { name in
                            Button(name) { form.name = name }
                        }
                    } label: {
                        // The whole row, not only its words.
                        Label("Suggest a name", systemImage: "lightbulb").frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    field("Objective", $form.objective)
                    field("MGRS grid", $form.mgrs)
                    field("Lat/long", $form.latLong)
                    field("Elevation", $form.elevation)
                }
                Section("Landing and takeoff") {
                    field("Call sign", $form.callSign)
                    field("Freq", $form.freq)
                    field("Land dir", $form.landDir)
                    field("T/O dir", $form.takeoffDir)
                    choice("Go around", $form.goAround, LzCardForm.sides)
                    choice("Landing formation", $form.landingFormation, LzCardForm.formations)
                    choice("Takeoff formation", $form.takeoffFormation, LzCardForm.formations)
                    choice("Spacing", $form.spacing, LzCardForm.spacings)
                }
                Section("Aircraft") {
                    choice("Weapons control", $form.weaponsControl, LzCardForm.controls)
                    choice("Weapons status", $form.weaponsStatus, LzCardForm.statuses)
                    choice("Door", $form.door, LzCardForm.doors)
                    choice("Load", $form.load, LzCardForm.sides)
                }
                Section("Remarks and hazards") {
                    TextField("Remarks", text: capitals($form.remarks), axis: .vertical).lineLimit(3...10)
                    ForEach(subject.notams, id: \.title) { group in
                        DisclosureGroup("NOTAMs · \(group.title) · \(group.texts.count)") {
                            ForEach(Array(group.texts.enumerated()), id: \.offset) { _, notam in
                                Button {
                                    form.toggle(notam: notam)
                                } label: {
                                    Label(notam, systemImage: form.notams.contains(notam) ? "checkmark.circle.fill" : "circle")
                                        .font(.caption).multilineTextAlignment(.leading)
                                }
                                .accessibilityAddTraits(form.notams.contains(notam) ? .isSelected : [])
                            }
                        }
                    }
                }
            }
            .navigationTitle("LZ card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if making {
                        ProgressView()
                    } else {
                        Menu("Share", systemImage: "square.and.arrow.up") {
                            Button("PDF", systemImage: "doc.richtext") { ask(.pdf) }
                            Button("Excel workbook (.xlsx)", systemImage: "tablecells") { ask(.excel) }
                            Button("Picture only (.jpg)", systemImage: "photo") { ask(.image) }
                        }
                        .disabled(jpeg == nil)
                    }
                }
            }
            .confirmationDialog(
                "Aircraft are too close", isPresented: Binding(get: { askClose != nil }, set: { if !$0 { askClose = nil } }),
                titleVisibility: .visible, presenting: askClose
            ) { kind in
                Button("Make the card anyway", role: .destructive) { make(kind) }
                Button("Go back", role: .cancel) {}
            } message: { _ in
                Text("Two or more helicopters on this LZ/PZ are closer than their separation allows.")
            }
        }
        .task(id: scale) { await draw() }
        .sheet(item: $sharing) { shared in ShareSheet(url: shared.url).presentationDetents([.medium, .large]) }
        .interactiveDismissDisabled(making)
    }

    // MARK: The picture

    private var drawn: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(palette.surfaceContainer)
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel("The card's picture")
                } else if problem == nil {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Drawing the card's picture…").font(.caption).foregroundStyle(palette.onSurfaceVariant)
                    }
                } else {
                    Button("Try again", systemImage: "arrow.clockwise") { Task { await draw() } }.buttonStyle(.bordered)
                }
            }
            .aspectRatio(CaptureArea.width / CaptureArea.height, contentMode: .fit)
            Picker("Area shown", selection: $scale) {
                Text("Close").tag(0.5)
                Text("Standard").tag(1.0)
                Text("Wide").tag(2.0)
                Text("Widest").tag(4.0)
            }
            .pickerStyle(.segmented)
            if let mapWords {
                Text("Map: \(mapWords). Mapbox's maps may not be printed.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func draw() async {
        (picture, jpeg, mapWords, problem) = (nil, nil, nil, nil)
        do {
            let made = try await capture(scale)
            guard !Task.isCancelled else { return }
            (picture, jpeg, mapWords) = (UIImage(data: made.jpeg), made.jpeg, made.map)
        } catch {
            guard !Task.isCancelled else { return }
            problem = (error as? LocalizedError)?.errorDescription ?? "The card's picture could not be drawn."
        }
    }

    // MARK: The files

    private func ask(_ kind: Kind) { if subject.tooClose { askClose = kind } else { make(kind) } }

    private func make(_ kind: Kind) {
        guard let jpeg, let picture, !making else { return }
        problem = nil
        making = true
        Task {
            defer { making = false }
            let file: ExportFile
            switch kind {
            case .pdf: file = ExportFile(fileName: form.fileName("Card.pdf"), bytes: LzCardPdf.draw(form, picture: picture))
            case .image: file = ExportFile(fileName: form.fileName("Map.jpg"), bytes: jpeg)
            case .excel:
                do {
                    file = ExportFile(fileName: form.fileName("Card.xlsx"), bytes: try await excel(form, jpeg))
                } catch {
                    problem = "The server fills the workbook, and it could not be made. The PDF is drawn on this device."
                    return
                }
            }
            if let url = SharedFiles.write(file) {
                sharing = SharedURL(url: url)
            } else {
                problem = "The file could not be made ready to share."
            }
        }
    }

    // MARK: Fields

    /// The card is in capitals, as the web's is.
    private func capitals(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { text.wrappedValue = $0.uppercased() })
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(title, text: capitals(text)).multilineTextAlignment(.trailing).autocorrectionDisabled()
                .textInputAutocapitalization(.characters)
        }
    }

    private func choice(_ title: String, _ value: Binding<String>, _ choices: [LzCardForm.Choice]) -> some View {
        Picker(title, selection: value) { ForEach(choices) { Text($0.words).tag($0.value) } }
    }
}
