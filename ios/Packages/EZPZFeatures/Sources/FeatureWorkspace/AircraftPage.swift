import CoreDocuments
import CoreModel
import DesignSystem
import SwiftUI

/// The aircraft (Android's `AircraftContent`): the admin's airframes and the person's own, the mission aircraft chosen from them, and
/// the person's own made, copied, changed and deleted. A profile made here waits for the server to name it before it can be chosen.
struct AircraftPage: View {
    let profiles: AircraftProfiles
    @State private var editing: Editing?
    @State private var refusal: String?
    @State private var confirmDelete: AircraftEntry?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    struct Editing: Identifiable {
        var id = UUID()
        var uuid: String?
        var draft: AircraftDraft
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Airframes") {
                    ForEach(profiles.entries) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.profile.designation).font(.body.weight(.semibold))
                                Text(caption(entry)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                            }
                            Spacer()
                            if entry.usable, entry.profile.slug == profiles.active.slug {
                                Image(systemName: "checkmark").foregroundStyle(palette.accent)
                            }
                        }
                        .frame(minHeight: Metrics.touchTarget)
                        .contentShape(Rectangle())
                        .onTapGesture { if entry.usable { _ = profiles.select(entry.profile.slug) } }
                        .swipeActions {
                            if entry.own, let uuid = entry.uuid {
                                Button("Delete", role: .destructive) { confirmDelete = entry }
                                Button("Edit") { editing = Editing(uuid: uuid, draft: AircraftDraft.of(entry.profile)) }
                            }
                            Button("Copy") { editing = Editing(uuid: nil, draft: AircraftDraft.copyOf(entry.profile)) }
                        }
                        .accessibilityAddTraits(entry.profile.slug == profiles.active.slug ? .isSelected : [])
                    }
                }
            }
            .navigationTitle("Aircraft")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("New", systemImage: "plus") { editing = Editing(uuid: nil, draft: AircraftDraft()) }
                }
            }
            .sheet(item: $editing) { e in AircraftForm(profiles: profiles, editing: e) }
            .confirmationDialog(
                "Delete \(confirmDelete?.profile.designation ?? "")?",
                isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let uuid = confirmDelete?.uuid { Task { try? await profiles.delete(uuid) } }
                }
            } message: {
                Text("LZ/PZs placed with it draw its aircraft as the mission aircraft.")
            }
        }
    }

    private func caption(_ entry: AircraftEntry) -> String {
        let p = entry.profile
        var parts = ["\(p.name)", "rotor \(Words.number(p.rotorDiameterM)) m"]
        if entry.waiting { parts.append("waiting to sync before it can be chosen") }
        if entry.conflictOf != nil { parts.append("kept from this device") }
        if !p.isSystem && entry.own { parts.append("yours") }
        if p.perfSource != "vidx" { parts.append("published data, unverified") }
        return parts.joined(separator: " · ")
    }
}

/// The aircraft form (the web's `AircraftProfileModal`): each number refused in words, naming the field, as the server would.
struct AircraftForm: View {
    let profiles: AircraftProfiles
    let editing: AircraftPage.Editing
    @State private var draft: AircraftDraft
    @State private var refusal: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    init(profiles: AircraftProfiles, editing: AircraftPage.Editing) {
        self.profiles = profiles
        self.editing = editing
        _draft = State(initialValue: editing.draft)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Airframe") {
                    TextField("Name", text: $draft.name)
                    TextField("Designation", text: $draft.designation).textInputAutocapitalization(.characters)
                    Picker("Picture", selection: $draft.iconKey) {
                        ForEach(AircraftDraft.iconKeys, id: \.self) { Text($0.uppercased()).tag($0) }
                    }
                }
                Section("Footprint") {
                    number("Rotor diameter (m)", $draft.rotorDiameterM)
                    number("Tip clearance (m)", $draft.rotorTipClearanceM)
                }
                Section("Planning defaults") {
                    number("Airspeed (kt)", $draft.defaultAirspeedKts)
                    Picker("Airspeed is", selection: $draft.defaultAirspeedType) {
                        ForEach(AircraftDraft.airspeedTypes, id: \.self) { Text($0).tag($0) }
                    }
                    number("Max indicated (kt)", $draft.maxIndicatedKts)
                    number("Altitude (ft)", $draft.defaultAltitudeFt)
                    Picker("Altitude from", selection: $draft.defaultAltitudeRef) {
                        ForEach(AircraftDraft.altitudeRefs, id: \.self) { Text($0.uppercased()).tag($0) }
                    }
                    number("Fuel flow (lb/hr)", $draft.defaultFuelFlowLbHr)
                    number("Gross weight (lb)", $draft.defaultGrossWeightLb)
                }
                if let refusal { Section { Text(refusal).foregroundStyle(palette.error) } }
            }
            .navigationTitle(editing.uuid == nil ? "New aircraft" : "Edit aircraft")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
        }
    }

    private func number(_ title: String, _ text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(title, text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
        }
    }

    private func save() {
        Task {
            do {
                let why: String?
                if let uuid = editing.uuid { why = try await profiles.update(uuid, draft) } else { why = try await profiles.create(draft) }
                if let why { refusal = why } else { dismiss() }
            } catch {
                refusal = "It could not be saved on this device."
            }
        }
    }
}
