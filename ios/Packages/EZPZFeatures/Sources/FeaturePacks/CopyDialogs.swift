import CoreDocuments
import DesignSystem
import SwiftUI

/// Add to a Mission Pack (Android's `AddToPackContent`): which pack, and for a route set, into a set of its own or one the pack has.
public struct AddToPackForm: View {
    let copies: PackCopies
    @Environment(\.palette) private var palette
    public init(copies: PackCopies) { self.copies = copies }

    public var body: some View {
        NavigationStack {
            if let asked = copies.add {
                Form {
                    Section {
                        Text("Adding “\(asked.name)”.")
                        if let words = asked.error { Trouble(words: words) }
                    }
                    packs(asked)
                    if asked.asksWhere { into(asked) }
                    Section {
                    } footer: {
                        Text(asked.into == nil ? PackCopies.note : PackCopies.noteInto)
                    }
                }
                .disabled(asked.sending)
                .navigationTitle(asked.only ? "Add to the pack" : "Add to a Mission Pack")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(asked.sending ? "Close" : "Cancel") { copies.dismissAdd() } }
                    ToolbarItem(placement: .confirmationAction) {
                        if asked.sending {
                            ProgressView()
                        } else {
                            Button(asked.into == nil ? "Add copy" : "Add routes") { copies.addCopy() }.disabled(!asked.ready)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func packs(_ asked: PackCopies.Add) -> some View {
        Section("Mission Pack") {
            if let words = asked.listError {
                Trouble(words: words) { copies.loadPacks() }
            } else if let packs = asked.packs {
                if packs.isEmpty { Text(PackCopies.noPacks).foregroundStyle(palette.onSurfaceVariant) }
                ForEach(packs) { pack in
                    choice(pack.name, pack.meta, chosen: asked.chosen == pack.id) { copies.choose(pack.id) }.disabled(!pack.usable)
                }
            } else {
                ProgressView()
            }
        }
    }

    private func into(_ asked: PackCopies.Add) -> some View {
        Section("The routes go") {
            if asked.looking {
                ProgressView()
            } else {
                choice("Into a route set of its own", "As it is in your Library, under its own name", chosen: asked.into == nil) {
                    copies.chooseInto(nil)
                }
                ForEach(asked.choices) { set in
                    choice(
                        "Into \(set.name)",
                        set.routeCount > 0 ? "Beside its \(PackPanelWords.count(set.routeCount, "route"))" : "It has no routes yet",
                        chosen: asked.into == set.uuid
                    ) { copies.chooseInto(set.uuid) }
                }
            }
        }
    }

    private func choice(_ title: String, _ words: String, chosen: Bool, _ choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(palette.onSurface)
                    if !words.isEmpty { Text(words).font(.caption).foregroundStyle(palette.onSurfaceVariant) }
                }
                Spacer()
                if chosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(palette.accent) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Update a copy from its Library original (Android's `UpdateContent`): what it replaces, said first.
public struct UpdateCopyForm: View {
    let copies: PackCopies
    @Environment(\.palette) private var palette
    public init(copies: PackCopies) { self.copies = copies }

    public var body: some View {
        NavigationStack {
            if let asked = copies.update {
                Form {
                    Section {
                        Text(asked.text()).fixedSize(horizontal: false, vertical: true)
                        if asked.loading { ProgressView() }
                        if let (count, rest) = asked.replaced {
                            Label("\(Text(count).bold())\(rest)", systemImage: "exclamationmark.triangle").foregroundStyle(palette.warning)
                        }
                        if let words = asked.error { Trouble(words: words) }
                    }
                }
                .navigationTitle("Update \(asked.name)?")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { copies.dismissUpdate() }.disabled(asked.sending) }
                    ToolbarItem(placement: .confirmationAction) {
                        if asked.sending { ProgressView() } else { Button("Update") { copies.confirmUpdate() }.disabled(asked.loading) }
                    }
                }
                .interactiveDismissDisabled(asked.sending)
            }
        }
    }
}

/// Save a pack's item to the person's own Library (Android's `SaveCopyContent`).
public struct SaveCopyForm: View {
    let copies: PackCopies
    public init(copies: PackCopies) { self.copies = copies }

    public var body: some View {
        NavigationStack {
            if let asked = copies.save {
                Form {
                    Section {
                        TextField("Name", text: Binding(get: { copies.save?.name ?? "" }, set: { copies.saveName($0) }))
                            .textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.done)
                            .onSubmit { copies.confirmSave() }
                    } header: {
                        Text("From \(asked.packName)")
                    } footer: {
                        FieldFoot(error: asked.error, hint: "Only you can see this copy. Later changes in the pack do not update it.")
                    }
                }
                .disabled(asked.sending)
                .navigationTitle("Save a copy to your Library")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { copies.dismissSave() }.disabled(asked.sending) }
                    ToolbarItem(placement: .confirmationAction) {
                        if asked.sending { ProgressView() } else { Button("Save copy") { copies.confirmSave() } }
                    }
                }
                .interactiveDismissDisabled(asked.sending)
            }
        }
    }
}

/// A new pack with copies of everything in the open one.
public struct DuplicatePackForm: View {
    let home: PackHome
    public init(home: PackHome) { self.home = home }

    public var body: some View {
        NavigationStack {
            if case .duplicate(_, let pack, _, let sending, let error) = home.question {
                Form {
                    Section {
                        TextField("Name", text: Binding(get: { name }, set: { home.copyName($0) }))
                            .textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.done).onSubmit {
                                home.duplicate()
                            }
                    } footer: {
                        FieldFoot(
                            error: error,
                            hint: "A new pack with copies of everything in \(pack). You are its owner; nobody else is in it yet.")
                    }
                }
                .disabled(sending)
                .navigationTitle("Duplicate as a new pack")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { home.dismissQuestion() }.disabled(sending) }
                    ToolbarItem(placement: .confirmationAction) {
                        if sending { ProgressView() } else { Button("Duplicate") { home.duplicate() } }
                    }
                }
                .interactiveDismissDisabled(sending)
            }
        }
    }

    private var name: String { if case .duplicate(_, _, let name, _, _) = home.question { name } else { "" } }
}

/// Finish and reopen, each asked about first; duplicating is a form of its own.
public struct PackQuestions: ViewModifier {
    let home: PackHome
    public init(home: PackHome) { self.home = home }

    private var asking: (title: String, text: String, action: String, run: () -> Void)? {
        switch home.question {
        case .finish(_, let pack):
            (
                "Finish \(pack)?",
                "Everyone becomes read-only, you included. Members can still view, export and save copies to their own Library. You can reopen the pack whenever you need to.",
                "Finish pack", { home.finish() }
            )
        case .reopen(_, let pack):
            ("Reopen \(pack)?", "Editors can change it again. The history keeps when it was finished.", "Reopen pack", { home.reopen() })
        default: nil
        }
    }

    public func body(content: Content) -> some View {
        let asked = asking
        content.alert(asked?.title ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { home.dismissQuestion() } })) {
            Button(asked?.action ?? "") { asked?.run() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(asked?.text ?? "")
        }
    }
}
