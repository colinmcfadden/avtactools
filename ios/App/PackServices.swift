import CoreAuth
import CoreDocuments
import CoreMap
import CoreMissionPacks
import CoreModel
import CoreNetwork
import CoreSync
import DesignSystem
import FeatureMap
import FeaturePacks
import FeatureWorkspace
import Network
import SwiftUI

/// The mission packs run with the app (Android's `PackRuntime`, the shell's pack gate, `NetworkWatcher` and `InviteNotices`): the engine,
/// the editors' join to the open pack, and the models of every pack screen.
@MainActor @Observable
final class PackServices {
    let workspace: PackWorkspace
    let home: PackHome
    let panel: PackPanelModel
    let newPack: NewPack
    let members: PackMembers
    let teams: PackTeams
    let copies: PackCopies
    private var engine: PackEngine { workspace.engine }
    private let invites: InviteAcceptance
    private let network = NWPathMonitor()
    /// Changes of who packs run for are made one after another.
    private var gating: Task<Void, Never>?
    private var saying: [Task<Void, Never>] = []

    init(
        client: ApiClient, workspace: PackWorkspace, keeper: any PackKeeper, records: SyncRepository, sync: @escaping () -> Void,
        upload: @escaping (_ user: Int) async -> Uploaded
    ) {
        self.workspace = workspace
        let api = ClientPackScreensApi(client)
        let home = PackHome(api: api, workspace: workspace, last: DefaultsLastPack())
        self.home = home
        panel = PackPanelModel(api: api, workspace: workspace, home: home)
        newPack = NewPack(api: api, workspace: workspace, home: home)
        members = PackMembers(api: api, workspace: workspace, home: home)
        teams = PackTeams(api: api, workspace: workspace)
        copies = PackCopies(
            api: api, workspace: workspace,
            copier: LibraryToPack(
                records: records, api: ApiPackApi(client), workspace: workspace, upload: upload,
                copy: { pack, kind, record, item, user in
                    let saved = try await client.copyIntoPack(pack, kind: kind, record: record, item: item, asUser: user)
                    return (saved.value.item.name, saved.created)
                }), keeper: keeper, sync: sync)
        invites = InviteAcceptance { token, account in try await client.acceptInviteLink(token, asUser: account) }
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.engine.wake() }
        }
        network.start(queue: .global(qos: .utility))
    }

    // MARK: Who they run for

    enum Gate: Equatable {
        case run(PackUser)
        case stop
        /// Not known yet, or signed out, which has a way of its own (the open documents are written first).
        case leave
    }

    /// Whether packs run (Android's `packGateFor`): past the gate, the feature on, the plans on the device theirs, the app not too old.
    static func gate(_ shell: AppShell) -> Gate {
        guard case .signedIn(let user) = shell.auth else { return .leave }
        guard shell.mayGoOut, user.accessOk, user.hasFeature("mission_packs") else { return .stop }
        return switch shell.ownership {
        case nil: .leave
        case .yours: .run(PackUser(id: user.id, name: user.name))
        default: .stop
        }
    }

    func apply(_ gate: Gate) {
        let before = gating
        gating = Task {
            await before?.value
            switch gate {
            case .run(let user): try? await workspace.enable(user)
            case .stop: if engine.me.value != nil { await workspace.stop(restoring: true) }
            case .leave: break
            }
        }
    }

    /// Signed out: what is open of a pack is written into it and closed, then everything stops with what waits kept on the device.
    func signedOut() async {
        await gating?.value
        invites.forget()
        await workspace.stop(restoring: false)
    }

    func foreground(_ visible: Bool) {
        engine.foreground(visible)
        if visible { engine.wake() }
    }

    /// Sends what waits in the packs not open: before the Library's sync, so what a pack refused goes up with it.
    func drain() async {
        guard let user = engine.me.value else { return }
        _ = try? await engine.drainAll(user, timeout: 20_000)
    }

    // MARK: Invitation links

    /// Accepts the link the app was opened with, once the person can; what became of it is a toast. The link is let go once it is spent.
    func invite(_ shell: AppShell, map: MapStore) async {
        guard let token = shell.inviteToken, case .ready = shell.gate, shell.mayGoOut, let user = shell.auth.user else { return }
        let spent = await invites.run(token, enabled: user.hasFeature("mission_packs"), account: user.id)
        if spent { shell.inviteHandled(token) }
        switch invites.state.value {
        case .joined(let answer, let words):
            invites.dismiss()
            map.say(Toast(words))
            home.openJoined(answer)
        case .waiting(let words): map.say(Toast(words))
        case .failed(let words, let retryable):
            map.say(
                Toast(
                    words,
                    action: retryable
                        ? Toast.Action("Try again") { [weak self] in Task { await self?.invite(shell, map: map) } } : nil))
        case .none, .accepting: break
        }
    }

    // MARK: What they say

    /// What the packs and their screens say, as the frame's toasts.
    func say(on map: MapStore, library: @escaping @MainActor @Sendable (LibraryPage.Tab) -> Void) {
        guard saying.isEmpty else { return }
        func show(_ said: PackToast) {
            let action: Toast.Action? =
                if let pack = said.openPack {
                    Toast.Action("Open pack") { [weak self] in self?.home.switchTo(pack) }
                } else if let kind = said.library, let tab = Self.tab(kind) {
                    Toast.Action("Open Library") { library(tab) }
                } else { nil }
            map.say(Toast(said.words, action: action))
        }
        for announcer in [home.toasts, panel.toasts, newPack.toasts, members.toasts, teams.toasts, copies.toasts] {
            let said = announcer.values()
            saying.append(Task { for await toast in said { show(toast) } })
        }
        let notices = workspace.notices.values()
        saying.append(
            Task { [weak self] in
                for await notice in notices {
                    if let toast = PackPanelWords.notice(
                        notice, pack: self?.home.open?.name, stillOpen: self?.home.open?.uuid == notice.pack)
                    {
                        show(toast)
                    }
                }
            })
    }

    private static func tab(_ kind: String) -> LibraryPage.Tab? {
        ["lz": .lz, "route": .routes, "pointset": .points, "threatset": .threats, "document": .documents][kind]
    }

    // MARK: On the map

    /// Everyone else pointing somewhere, each session a pointer of its own; never this account's.
    var pointers: [MapPointer] {
        guard let me = workspace.user?.id else { return [] }
        return workspace.people.enumerated().compactMap { index, person in
            let user = person["user_id"]?.numberValue.map { Int($0.value) }
            guard user != me, let at = person["focus"]?["at"]?.arrayValue, at.count == 2, let lat = at[0].numberValue?.value,
                let lon = at[1].numberValue?.value, abs(lat) <= 90, abs(lon) <= 180
            else { return nil }
            let name = person["name"]?.stringValue ?? "Someone"
            return MapPointer(
                key: person["session"]?.stringValue ?? person["id"]?.stringValue ?? "\(index)", at: LatLon(lat: lat, lon: lon),
                label: PackFacts.shortName(name), color: PersonColors.of(user: user, name: name))
        }
    }

    /// Where this person points: the crosshair where they put the map by hand, or the finger while it moves something.
    func point(_ at: LatLon?) {
        guard workspace.glance != nil else { return }
        engine.setPointer(at?.lat, at?.lon)
    }

    /// What the workspace panels offer of packs (`PackLinks`), read as they are drawn.
    var links: PackLinks? {
        guard home.available else { return nil }
        let open = home.open.flatMap { $0.canEdit ? $0.name : nil }
        return PackLinks(
            openPack: open, adding: copies.adding, ask: { [copies] in copies.ask($0, $1, $2) },
            addToOpen: open == nil ? nil : { [copies] in copies.addToOpen($0, $1, $2) }, saveCopy: { [copies] in copies.askSave($0) })
    }
}

/// The pack screens, presented from whatever presents last (`ImportPresenters`' rule): New pack, Members, Teams, the copies and the
/// questions, each with the frame's toasts over it.
struct PackPresenters: ViewModifier {
    @Bindable var frame: FrameState
    let map: MapStore
    @Environment(\.palette) private var palette
    @Environment(AppServices.self) private var services

    private var packs: PackServices { services.packs }

    func body(content: Content) -> some View {
        content
            .modifier(PackQuestions(home: packs.home))
            .sheet(isPresented: shown({ packs.newPack.isOpen }, { packs.newPack.close() })) { dressed(NewPackForm(form: packs.newPack)) }
            .sheet(isPresented: shown({ packs.members.isOpen }, { packs.members.close() })) { dressed(MembersPage(model: packs.members)) }
            .sheet(isPresented: shown({ packs.teams.isOpen }, { packs.teams.close() })) { dressed(TeamsPage(model: packs.teams)) }
            // Asked for in the Library, it is presented over it (`LibraryCopies`).
            .sheet(isPresented: shown({ packs.copies.add != nil && frame.library == nil }, { packs.copies.dismissAdd() })) {
                dressed(AddToPackForm(copies: packs.copies))
            }
            .sheet(isPresented: shown({ packs.copies.update != nil }, { packs.copies.dismissUpdate() })) {
                dressed(UpdateCopyForm(copies: packs.copies)).presentationDetents([.medium, .large])
            }
            .sheet(isPresented: shown({ packs.copies.save != nil }, { packs.copies.dismissSave() })) {
                dressed(SaveCopyForm(copies: packs.copies)).presentationDetents([.medium, .large])
            }
            .sheet(
                isPresented: shown(
                    { if case .duplicate = packs.home.question { true } else { false } }, { packs.home.dismissQuestion() })
            ) {
                dressed(DuplicatePackForm(home: packs.home)).presentationDetents([.medium, .large])
            }
    }

    private func shown(_ up: @escaping @MainActor @Sendable () -> Bool, _ close: @escaping @MainActor @Sendable () -> Void) -> Binding<Bool>
    {
        // In a closure, not handed over as it is: Swift 6.3 (the CI's) crashes on turning a main actor's function into `isolated(any)`.
        Binding(get: { up() }, set: { if !$0 { close() } })
    }

    private func dressed<V: View>(_ page: V) -> some View {
        page.environment(\.palette, palette).overlay(alignment: .top) { ToastHost(map).padding(.top, 60) }
    }
}

/// *Add to Mission Pack…* over the Library it was asked from.
struct LibraryCopies: ViewModifier {
    let copies: PackCopies
    let map: MapStore
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) { ToastHost(map).padding(.top, 60) }
            .sheet(isPresented: Binding(get: { copies.add != nil }, set: { if !$0 { copies.dismissAdd() } })) {
                AddToPackForm(copies: copies).environment(\.palette, palette)
            }
    }
}

/// The switcher over the frame's own state.
struct SwitcherHost: View {
    @Bindable var frame: FrameState
    @Environment(AppServices.self) private var services

    var body: some View {
        SwitcherView(home: services.packs.home, library: services.libraryTally, close: { frame.switcher = false }) {
            later { services.packs.newPack.start() }
        } teams: {
            later { services.packs.teams.open() }
        }
    }

    /// One presentation at a time: the page comes once the switcher has gone.
    private func later(_ open: @escaping @MainActor () -> Void) {
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            open()
        }
    }
}
