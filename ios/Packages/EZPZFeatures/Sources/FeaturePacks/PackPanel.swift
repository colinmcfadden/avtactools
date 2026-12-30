import CoreDocuments
import CoreMissionPacks
import DesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// The Pack panel (Android's `PackPanelContent`): how the open pack stands, what it is for and who is in it, then its items by kind or its
/// history, newest first. While it is in sight, what someone else changed is taken as seen.
/// What an editor with documents can do with the pack's: a new version from a file chosen, and an upload through the import review.
public struct PackDocumentActions {
    let types: [UTType]
    let newVersion: (_ item: String, _ name: String, _ file: URL) -> Void
    let upload: () -> Void

    public init(types: [UTType], newVersion: @escaping (_ item: String, _ name: String, _ file: URL) -> Void, upload: @escaping () -> Void)
    {
        self.types = types
        self.newVersion = newVersion
        self.upload = upload
    }
}

public struct PackPanel: View {
    @Bindable var model: PackPanelModel
    let home: PackHome
    let copies: PackCopies
    /// The person can see it: its sheet is up, nothing is over it and the app is in front.
    let looking: Bool
    let members: (_ invite: Bool) -> Void
    let opened: (PackPanelModel.Kind) -> Void
    let addFromLibrary: () -> Void
    /// Nil where this person cannot upload documents; every member reads them.
    let documents: PackDocumentActions?
    @State private var versionOf: PackItemRow?
    @State private var choosing = false
    @State private var renaming: PackItemRow?
    @State private var typed = ""
    @State private var refusal: String?
    @State private var removing: PackItemRow?
    @State private var discarding: Set<String>?
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var phase

    public init(
        model: PackPanelModel, home: PackHome, copies: PackCopies, looking: Bool, members: @escaping (_ invite: Bool) -> Void,
        opened: @escaping (PackPanelModel.Kind) -> Void, addFromLibrary: @escaping () -> Void, documents: PackDocumentActions? = nil
    ) {
        self.model = model
        self.home = home
        self.copies = copies
        self.looking = looking
        self.members = members
        self.opened = opened
        self.addFromLibrary = addFromLibrary
        self.documents = documents
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let pack = home.open {
                VStack(alignment: .leading, spacing: 10) {
                    header(pack)
                    if pack.loaded {
                        if let about = pack.description {
                            Text(about).font(.callout).foregroundStyle(palette.onSurfaceVariant).fixedSize(
                                horizontal: false, vertical: true)
                        }
                        people(pack)
                    } else {
                        waiting(pack)
                    }
                }
                .packCard()
                if pack.loaded { content(pack) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .onChange(of: looking && phase == .active, initial: true) { _, now in model.looking = now }
        .onDisappear { model.looking = false }
        .alert(
            "Rename for everyone", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming
        ) { item in
            TextField("Name", text: $typed).textInputAutocapitalization(renaming?.kind == "document" ? .sentences : .characters)
            Button("Rename") {
                Task { refusal = await model.rename(item.id, to: typed) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Everyone in the pack sees the new name.")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: documents?.types ?? [.pdf]) { result in
            if let item = versionOf, case .success(let url) = result { documents?.newVersion(item.id, item.name, url) }
        }
        .confirmationDialog(
            removing.map { "Remove \($0.name) from the pack?" } ?? "",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible,
            presenting: removing
        ) { item in
            Button("Remove from pack", role: .destructive) { Task { await model.remove(item.id) } }
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text("It goes for everyone in the pack. The history keeps that it was there, and by whom it was removed.")
        }
        .confirmationDialog(
            "Discard your changes?", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
            titleVisibility: .visible, presenting: discarding
        ) { ids in
            Button("Discard", role: .destructive) { if let pack = home.open?.uuid { Task { await model.discardDropped(pack, ids) } } }
            Button("Keep them for now", role: .cancel) {}
        } message: { _ in
            Text("What the pack did not take is let go, without a copy in your Library. This cannot be undone.")
        }
    }

    // MARK: How it stands

    private func header(_ pack: OpenPackFacts) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.name).font(.title3.weight(.semibold)).foregroundStyle(palette.onSurface).fixedSize(
                        horizontal: false, vertical: true)
                    Text(PackPanelWords.subtitle(pack.role)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                }
                Spacer(minLength: 8)
                Menu {
                    Button("Members", systemImage: "person.2") { members(false) }
                    Button("Duplicate as a new pack…", systemImage: "plus.square.on.square") { home.askDuplicate() }
                    if pack.owner, pack.loaded {
                        if pack.finished {
                            Button("Reopen pack…", systemImage: "lock.open") { home.askReopen() }
                        } else {
                            Button("Finish pack…", systemImage: "lock") { home.askFinish() }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("More actions for \(pack.name)")
            }
            PackStatusLine(pack: pack)
        }
    }

    @ViewBuilder private func waiting(_ pack: OpenPackFacts) -> some View {
        if pack.status == .error {
            Text("The pack could not be opened. Check the connection; it is tried again by itself.").font(.callout)
                .foregroundStyle(palette.onSurfaceVariant)
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text("Opening the pack…").font(.callout).foregroundStyle(palette.onSurfaceVariant)
            }
        }
    }

    @ViewBuilder private func content(_ pack: OpenPackFacts) -> some View {
        if !pack.dropped.isEmpty { dropped(pack) }
        if let words = refusal {
            HStack(alignment: .top) {
                Text(words).font(.callout).foregroundStyle(palette.error)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { refusal = nil }.labelStyle(.iconOnly)
            }
            .packCard()
        }
        Picker("Show", selection: $model.tab) {
            Text("Items").tag(PackPanelModel.Tab.items)
            Text(model.newCount > 0 ? "History · \(model.newCount) new" : "History").tag(PackPanelModel.Tab.history)
        }
        .pickerStyle(.segmented)
        // "4 min ago" is read again as the minutes go.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 14) {
                switch model.tab {
                case .items: items(pack, context.date)
                case .history: history(context.date)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if pack.canEdit {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { foot(pack) }
                VStack(alignment: .leading, spacing: 8) { foot(pack) }
            }
            .packCard()
        }
    }

    @ViewBuilder private func foot(_ pack: OpenPackFacts) -> some View {
        Button("Add from Library", systemImage: "plus", action: addFromLibrary).buttonStyle(.bordered).fixedSize()
            .accessibilityHint("Copies of your own items")
        if let documents {
            Button("Upload document", systemImage: "arrow.up.doc", action: documents.upload).buttonStyle(.bordered).fixedSize()
        }
        if pack.owner {
            Button("Finish pack", systemImage: "lock") { home.askFinish() }.buttonStyle(.bordered).fixedSize()
                .accessibilityHint("Makes it read-only for everyone")
        }
    }

    private func people(_ pack: OpenPackFacts) -> some View {
        HStack(spacing: 10) {
            Button {
                members(false)
            } label: {
                HStack(spacing: 10) {
                    Faces(people: pack.members)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(PackPanelWords.count(pack.audience, "member")).font(.callout.weight(.medium)).foregroundStyle(
                            palette.onSurface)
                        if !pack.others.isEmpty {
                            Text("\(pack.others.count) here now").font(.caption).foregroundStyle(palette.success)
                        }
                    }
                }
                .frame(minHeight: Metrics.touchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows who is in the pack")
            Spacer(minLength: 0)
            if pack.owner { Button("Invite", systemImage: "person.badge.plus") { members(true) }.buttonStyle(.bordered) }
        }
    }

    private func dropped(_ pack: OpenPackFacts) -> some View {
        let (title, words) = PackPanelWords.dropped(pack.dropped)
        return VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "exclamationmark.triangle").font(.callout.weight(.semibold)).foregroundStyle(palette.warning)
            Text(words).font(.callout).fixedSize(horizontal: false, vertical: true)
            Button("Save my version to Library", systemImage: "books.vertical") { Task { await model.keepDropped() } }
                .buttonStyle(.borderedProminent)
            Button("Discard…", role: .destructive) { discarding = Set(pack.dropped.map(\.id)) }.buttonStyle(.bordered)
        }
        .disabled(model.keeping)
        .frame(maxWidth: .infinity, alignment: .leading)
        .packCard(tint: palette.warning.opacity(0.14))
    }

    // MARK: Its items

    @ViewBuilder private func items(_ pack: OpenPackFacts, _ now: Date) -> some View {
        let groups = model.groups(now: now)
        if groups.isEmpty {
            Text(
                pack.canEdit
                    ? "Nothing in this pack yet. Make an LZ/PZ, a route or a threat and it goes in here, or add copies from your Library."
                    : "Nothing in this pack yet."
            )
            .font(.callout).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            .packCard()
        }
        ForEach(groups) { group in
            VStack(alignment: .leading, spacing: 2) {
                PackHeading("\(group.title) · \(group.items.count)")
                ForEach(group.items) { item in row(item, pack) }
            }
            .packCard()
        }
    }

    private func row(_ item: PackItemRow, _ pack: OpenPackFacts) -> some View {
        let update = item.original == "changed" && pack.canEdit
        return HStack(alignment: .top, spacing: 6) {
            Button {
                Task { if let kind = await model.open(item.id) { opened(kind) } }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: packSymbol(item.kind)).foregroundStyle(item.openHere ? palette.accent : palette.onSurfaceVariant)
                        .frame(width: 24).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.name).font(.body.weight(.medium)).foregroundStyle(palette.onSurface).multilineTextAlignment(.leading)
                            if item.isNew {
                                Circle().fill(palette.accent).frame(width: 8, height: 8).accessibilityLabel("New since you looked")
                            }
                        }
                        Text(item.meta).font(.caption).foregroundStyle(palette.onSurfaceVariant).multilineTextAlignment(.leading)
                        let notes = [
                            item.openHere ? "Open here" : nil, item.original == "changed" ? "Original changed" : nil,
                            item.original == nil && item.fromLibrary ? "From Library" : nil,
                        ].compactMap { $0 }
                        if !notes.isEmpty {
                            Text(notes.joined(separator: " · ")).font(.caption2.weight(.semibold)).foregroundStyle(palette.accent)
                        }
                        if !item.openBy.isEmpty { Text(item.openBy).font(.caption2.weight(.semibold)).foregroundStyle(palette.success) }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: Metrics.touchTarget, alignment: .top)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if update {
                Button("Update") { copies.askUpdate(item.id) }.buttonStyle(.bordered).controlSize(.small)
                    .accessibilityLabel("Update \(item.name) from the changed original")
            }
            Menu {
                if item.openHere {
                    if item.closingRemoves {
                        Section("Nothing is in it, so closing it takes it out of the pack.") {
                            Button("Close and remove from pack", systemImage: "xmark") { Task { await model.closeHere(item.id) } }
                        }
                    } else {
                        Button("Close here", systemImage: "xmark") { Task { await model.closeHere(item.id) } }
                    }
                } else if item.canOpen {
                    Button(item.kind == "document" ? "Read" : "Open", systemImage: item.kind == "document" ? "book" : "eye") {
                        Task { if let kind = await model.open(item.id) { opened(kind) } }
                    }
                }
                if update { Button("Update from original…", systemImage: "arrow.clockwise") { copies.askUpdate(item.id) } }
                if item.kind == "document", pack.canEdit, documents != nil {
                    Button("New version…", systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard") {
                        versionOf = item
                        choosing = true
                    }
                }
                Button("Save a copy to Library…", systemImage: "books.vertical") { copies.askSave(item.id) }
                if pack.canEdit {
                    Button("Rename…", systemImage: "pencil") {
                        (typed, refusal, renaming) = (item.name, nil, item)
                    }
                    Button("Remove from pack…", systemImage: "trash", role: .destructive) { removing = item }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("More for \(item.name)")
        }
        .padding(.vertical, 6)
    }

    // MARK: Its history

    @ViewBuilder private func history(_ now: Date) -> some View {
        HStack {
            Menu {
                Picker("Person", selection: $model.person) {
                    Text("Everyone").tag(Int?.none)
                    ForEach((home.open?.members ?? []).filter { $0.user != nil }) { Text($0.me ? "You" : $0.name).tag($0.user) }
                }
            } label: {
                let who = home.open?.members.first { $0.user == model.person && $0.user != nil }
                Label(who.map { $0.me ? "You" : $0.name } ?? "Everyone", systemImage: "person")
            }
            .accessibilityLabel("Filter by person")
            Menu {
                Picker("Item", selection: $model.item) {
                    Text("Every item").tag(String?.none)
                    ForEach(model.itemNames, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                }
            } label: {
                Label(model.itemNames.first { $0.id == model.item }?.name ?? "Every item", systemImage: "line.3.horizontal.decrease")
                    .lineLimit(1)
            }
            .accessibilityLabel("Filter by item")
        }
        .buttonStyle(.bordered)
        let groups = model.history(now: now)
        if let note = model.historyNote(empty: groups.isEmpty) {
            Text(note).font(.callout).foregroundStyle(palette.onSurfaceVariant).packCard()
        }
        ForEach(groups) { group in
            VStack(alignment: .leading, spacing: 8) {
                Text(group.title.uppercased()).font(.caption.weight(.bold))
                    .foregroundStyle(group.fresh ? palette.accent : palette.onSurfaceVariant).accessibilityAddTraits(.isHeader)
                ForEach(group.rows) { line in
                    HStack(alignment: .top, spacing: 10) {
                        if let who = line.who { Face(person: who) } else { Image(systemName: "gearshape").frame(width: 28, height: 28) }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Text(line.lead).bold())\(line.rest)").font(.callout).foregroundStyle(palette.onSurface).fixedSize(
                                horizontal: false, vertical: true
                            )
                            .foregroundStyle(line.skipped ? palette.onSurfaceVariant : palette.onSurface)
                            Text(line.meta).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .packCard()
        }
    }
}

/// The notice at the top of every panel while the open pack is finished (Android's `FinishedBanner`): when and by whom, *Duplicate as new
/// pack* for anyone, *Reopen pack* for its owner.
public struct FinishedBanner: View {
    let home: PackHome
    @Environment(\.palette) private var palette
    public init(home: PackHome) { self.home = home }

    public var body: some View {
        if let pack = home.open, pack.finished, pack.loaded {
            let (title, words) = PackWords.finished(pack)
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: "lock.fill").font(.callout.weight(.semibold))
                Text(words).font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack { buttons(pack) }
                    VStack(alignment: .leading) { buttons(pack) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(palette.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: Metrics.radiusLG))
            .padding([.horizontal, .top], 16)
        }
    }

    @ViewBuilder private func buttons(_ pack: OpenPackFacts) -> some View {
        Button("Duplicate as new pack") { home.askDuplicate() }.buttonStyle(.bordered)
        if pack.owner { Button("Reopen pack", systemImage: "lock.open") { home.askReopen() }.buttonStyle(.borderedProminent) }
    }
}
