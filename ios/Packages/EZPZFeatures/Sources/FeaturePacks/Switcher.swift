import CoreDocuments
import CoreNetwork
import DesignSystem
import SwiftUI

/// The workspace on the map's row: where edits go, the Library (Personal) or the open mission pack, whose leading symbol says how it
/// stands (Android's `PackChip`). It opens the switcher.
public struct WorkspaceCapsule: View {
    let pack: OpenPackFacts?
    let faces: Bool
    let open: () -> Void
    @Environment(\.palette) private var palette

    public init(pack: OpenPackFacts?, faces: Bool = false, open: @escaping () -> Void) {
        self.pack = pack
        self.faces = faces
        self.open = open
    }

    public var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                if let pack {
                    let standing = PackStanding.of(pack)
                    Image(systemName: standing.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(standing.color(palette))
                    Text(pack.name).font(.subheadline.weight(.semibold)).foregroundStyle(palette.onSurface).lineLimit(1).truncationMode(
                        .tail)
                    if pack.finished { Image(systemName: "lock.fill").font(.system(size: 11, weight: .bold)) }
                    if faces, !pack.others.isEmpty { Faces(people: pack.others, most: 3, size: 24) }
                } else {
                    Image(systemName: "person.fill").font(.system(size: 13, weight: .semibold))
                    Text("Personal").font(.subheadline.weight(.semibold)).foregroundStyle(palette.onSurface).lineLimit(1)
                }
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .mapGlass()
        .frame(minHeight: Metrics.mapControl)
        .accessibilityLabel(PackWords.capsule(pack))
        .accessibilityHint("Switches workspace")
    }
}

/// How the open pack stands, in words, when it wants attention: said once its state has lasted two seconds, so a launch's moment on the
/// device's copy or a blip of the connection says nothing (Android's `PackAttentionLine`).
public struct PackAttentionLine: View {
    let pack: OpenPackFacts?
    @State private var shown: String?
    @Environment(\.palette) private var palette

    public init(pack: OpenPackFacts?) { self.pack = pack }

    private var wanting: String? { pack.flatMap { PackStanding.of($0).attention ? $0.uuid : nil } }

    public var body: some View {
        VStack(spacing: 0) {
            if let pack, shown == pack.uuid, wanting != nil {
                PackStatusLine(pack: pack).padding(.horizontal, 12).mapGlass(interactive: false)
            }
        }
        .task(id: wanting) {
            if let wanting, shown != wanting { try? await Task.sleep(for: .seconds(2)) }
            guard !Task.isCancelled else { return }
            shown = wanting
            if let pack, wanting != nil { AccessibilityNotification.Announcement(PackWords.status(pack)).post() }
        }
    }
}

/// The words for how the open pack stands, beside its symbol.
public struct PackStatusLine: View {
    let pack: OpenPackFacts
    @Environment(\.palette) private var palette
    public init(pack: OpenPackFacts) { self.pack = pack }

    public var body: some View {
        let standing = PackStanding.of(pack)
        Label {
            Text(PackWords.status(pack)).foregroundStyle(palette.onSurface).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: standing.symbol).foregroundStyle(standing.color(palette))
        }
        .font(.caption.weight(.semibold))
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
    }
}

/// The switcher (Android's `SwitcherContent`): the invitations waiting, the Library, the packs worked on and then the finished ones, and
/// the person's teams.
public struct SwitcherView: View {
    @Bindable var home: PackHome
    let library: String
    let close: () -> Void
    let newPack: () -> Void
    let teams: () -> Void
    @Environment(\.palette) private var palette

    public init(
        home: PackHome, library: String, close: @escaping () -> Void, newPack: @escaping () -> Void, teams: @escaping () -> Void
    ) {
        self.home = home
        self.library = library
        self.close = close
        self.newPack = newPack
        self.teams = teams
    }

    /// Those worked on, then the finished; the open one has its row even where no list has it (offline, or just joined).
    private var packs: [PackSummary] { home.packs.filter { !$0.isFinished } + home.packs.filter(\.isFinished) }

    public var body: some View {
        NavigationStack {
            List {
                ForEach(home.invites) { invite in Section { card(invite) } }
                if let words = home.answerError ?? home.listError { Section { Trouble(words: words) { home.refresh() } } }
                Section("Workspace") {
                    row(current: home.open == nil) {
                        close()
                        home.switchTo(nil)
                    } content: {
                        Image(systemName: "books.vertical").foregroundStyle(palette.accent).frame(width: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Library").font(.body.weight(.medium)).foregroundStyle(palette.onSurface)
                            Text(library).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                        }
                    }
                }
                Section {
                    if let open = home.open, !home.packs.contains(where: { $0.uuid == open.uuid }) { openRow(open) }
                    ForEach(packs) { pack in packRow(pack) }
                    if home.loaded, home.packs.isEmpty, home.open == nil {
                        Text(
                            "No packs yet. A Mission Pack is a shared space for one operation: everyone in it edits the same LZ/PZs, routes and threats."
                        )
                        .font(.callout).foregroundStyle(palette.onSurfaceVariant)
                    } else if !home.loaded, home.packs.isEmpty, home.listError == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    Button("New pack", systemImage: "plus") {
                        close()
                        newPack()
                    }
                    .disabled(home.busy)
                } header: {
                    Text("Mission Packs")
                }
                Section("Teams") {
                    Text(PackWords.teams(home.teams)).foregroundStyle(palette.onSurfaceVariant)
                    Button("Manage teams", systemImage: "person.3") {
                        close()
                        teams()
                    }
                }
            }
            .navigationTitle("Switch workspace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) } }
        }
        .onAppear { home.switcherOpened() }
    }

    private func row<C: View>(current: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> C) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                content()
                Spacer(minLength: 0)
                if current { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(palette.accent) }
            }
            .frame(minHeight: Metrics.touchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(home.busy)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private func openRow(_ open: OpenPackFacts) -> some View {
        row(current: true) {
            close()
            home.switchTo(open.uuid)
        } content: {
            tile(finished: open.finished)
            VStack(alignment: .leading, spacing: 2) {
                Text(open.name).font(.body.weight(.medium)).foregroundStyle(palette.onSurface)
                PackStatusLine(pack: open)
            }
        }
    }

    private func tile(finished: Bool) -> some View {
        Image(systemName: finished ? "lock.fill" : "person.2.fill").foregroundStyle(finished ? palette.onSurfaceVariant : palette.tertiary)
            .frame(width: 32)
    }

    private func packRow(_ pack: PackSummary) -> some View {
        let open = home.open.flatMap { $0.uuid == pack.uuid ? $0 : nil }
        return row(current: open != nil) {
            close()
            home.switchTo(pack.uuid)
        } content: {
            tile(finished: pack.isFinished)
            VStack(alignment: .leading, spacing: 2) {
                Text(pack.name).font(.body.weight(.medium)).foregroundStyle(pack.isFinished ? palette.onSurfaceVariant : palette.onSurface)
                Text(PackWords.meta(pack)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                if let open, !open.finished { PackStatusLine(pack: open) }
                let counts = PackWords.counts(pack.itemCounts)
                if !counts.isEmpty { Text(counts).font(.caption).foregroundStyle(palette.onSurfaceVariant) }
                if let open, !open.others.isEmpty {
                    Label("\(open.others.count) here now", systemImage: "circle.fill").font(.caption).foregroundStyle(palette.success)
                }
            }
        }
    }

    private func card(_ invite: Invite) -> some View {
        let words = PackWords.invite(invite)
        return VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(
                    "\(words.who) invited you to \(words.team ? "the team " : "")\(Text(words.what).bold())\(words.role.map { " as \($0)" } ?? "")"
                )
            } icon: {
                Image(systemName: "envelope.badge").foregroundStyle(palette.tertiary)
            }
            HStack {
                Button("Decline") { Task { await home.answer(invite.id, accept: false) } }.buttonStyle(.bordered)
                    .accessibilityLabel("Decline the invitation to \(words.what)")
                Button("Accept") { Task { if await home.answer(invite.id, accept: true) { close() } } }.buttonStyle(.borderedProminent)
                    .accessibilityLabel("Accept the invitation to \(words.what)")
            }
            .disabled(home.busy)
        }
        .padding(.vertical, 4)
    }
}
