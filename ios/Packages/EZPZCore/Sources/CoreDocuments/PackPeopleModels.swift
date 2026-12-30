import CoreJS
import CoreMissionPacks
import CoreNetwork
import Foundation
import Observation

/// Someone to bring into a pack: a teammate found by name (`user`), or anyone by address.
public struct PackInvitee: Equatable, Sendable, Identifiable {
    public var user: Int?
    public var name: String
    public var email: String
    public var role = "editor"

    /// One person once: a teammate by their id, anyone else by their address.
    public var id: String { user.map { "user:\($0)" } ?? "email:\(email)" }
    public var label: String { Js.trim(name).isEmpty ? email : name }
}

/// The person field (the web's PersonPicker): a whole address is an invitation; two characters or more of anything else are looked for
/// among the person's teammates a moment after typing stops. There is no open directory: nobody else is ever found.
@MainActor
@Observable
public final class PersonSearch {
    public private(set) var text = ""
    public private(set) var found: [UserBrief] = []
    /// A whole email address typed.
    public private(set) var email: String?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private let api: any PackScreensApi
    @ObservationIgnored private let clock: PackClock

    static let pause = 250
    public static let pickSomeone = "Choose someone from the list, type their whole email address, or clear the field."

    init(api: any PackScreensApi, clock: PackClock) {
        self.api = api
        self.clock = clock
    }

    /// What is typed, looked for as `user`; `leaveOut` are those in already.
    func type(_ typed: String, as user: Int?, leaveOut: @escaping () -> Set<Int>) {
        search?.cancel()
        text = typed
        let wanted = Js.trim(typed)
        email = PackChecks.email(wanted)
        guard email == nil, wanted.count >= 2, let user else {
            found = []
            return
        }
        search = Task { [weak self, api, clock] in
            guard (try? await clock.sleep(Self.pause)) != nil, !Task.isCancelled else { return }
            // A search that fails finds nobody, without a word: the field's hint says how else to add someone.
            let people = (try? await api.searchPeople(wanted, user)) ?? []
            guard let self, !Task.isCancelled, Js.trim(self.text) == wanted else { return }
            let out = leaveOut()
            self.found = people.filter { !out.contains($0.id) }
        }
    }

    /// Shows `label` (who was picked), looking for nobody.
    func show(_ label: String) {
        search?.cancel()
        (text, found, email) = (label, [], nil)
    }

    func clear() { show("") }
}

/// New Mission Pack (Android's `NewPackViewModel`; the web's NewPackDialog): a name, what it is for, who can open it, then made and
/// opened. Made under a uuid this form chose, so a try whose answer was lost and is made again is the same pack. Each person is brought
/// in once it is made, one at a time, and one who cannot be is said with why: the pack stands.
@MainActor
@Observable
public final class NewPack {
    public enum Audience: String, CaseIterable, Sendable, Identifiable {
        case justMe = "Just me"
        case team = "A team"
        case people = "Specific people"
        public var id: String { rawValue }
    }

    public private(set) var isOpen = false
    public private(set) var name = ""
    public private(set) var about = ""
    public private(set) var audience = Audience.justMe
    public private(set) var teams: [TeamSummary] = []
    public private(set) var teamsLoaded = false
    public private(set) var teamsFailed = false
    public var team: Int?
    public var teamRole = "editor"
    public private(set) var invitees: [PackInvitee] = []
    public private(set) var nameError: String?
    public private(set) var peopleError: String?
    public private(set) var error: String?
    /// The pack is being made: the form stays, and cannot be put away.
    public private(set) var busy = false
    /// Once made and open, the Library opens on it, adding to it.
    public var withLibrary = false
    /// A pack made that starts with items from the Library.
    public var libraryFor: String?
    public let search: PersonSearch
    @ObservationIgnored public let toasts = Announcer<PackToast>()

    @ObservationIgnored private let api: any PackScreensApi
    @ObservationIgnored private let home: PackHome
    @ObservationIgnored private let workspace: PackWorkspace
    @ObservationIgnored private var user: Int?
    @ObservationIgnored private var uuid = ""
    @ObservationIgnored private var chosen = false
    @ObservationIgnored private var forms = 0

    public static let maxAbout = 2000
    public static let noTeam = "You are not in a team yet. Make one under Manage teams."
    public static let teamsNotLoaded =
        "Your teams could not be loaded, so the pack cannot be shared with a team now. You can share it later from Members."
    static let notYet = "The pack was made by the last try, but what you changed since did not reach it."

    public init(api: any PackScreensApi, workspace: PackWorkspace, home: PackHome, clock: PackClock = .system) {
        self.api = api
        self.workspace = workspace
        self.home = home
        search = PersonSearch(api: api, clock: clock)
        workspace.engine.me.onChange { [weak self] in
            guard let self, self.isOpen, !self.busy, $0?.id != self.user else { return }
            self.close()
        }
    }

    /// Why *A team* cannot be chosen, or nil when it can (or the teams are still on their way).
    public var teamUnavailable: String? { teamsFailed ? Self.teamsNotLoaded : teamsLoaded && teams.isEmpty ? Self.noTeam : nil }

    /// The form opens, empty, with the person's teams asked for again.
    public func start() {
        guard !isOpen, let user = workspace.engine.me.value?.id else { return }
        reset()
        self.user = user
        uuid = UUID().uuidString.lowercased()
        isOpen = true
        let form = forms
        Task {
            do {
                let teams = try await api.teams(user)
                guard form == forms else { return }
                self.teams = teams
                teamsLoaded = true
                team = teams.first?.id
                // A team is the default for someone in one, unless they have chosen already.
                if !chosen, !teams.isEmpty { audience = .team }
            } catch { if form == forms { teamsFailed = true } }
        }
    }

    private func reset() {
        forms += 1
        search.clear()
        (name, about, audience, teams, teamsLoaded, teamsFailed, team, teamRole) = ("", "", .justMe, [], false, false, nil, "editor")
        (invitees, nameError, peopleError, error, busy, withLibrary, chosen, user) = ([], nil, nil, nil, false, false, false, nil)
        isOpen = false
    }

    /// The form is put away; not while the pack is being made, whose answer is still to come.
    public func close() { if !busy { reset() } }

    /// The name as typed, in capitals as the web types it.
    public func type(name typed: String) {
        name = PackChecks.typed(typed.uppercased(), over: name)
        nameError = nil
    }

    public func type(about typed: String) {
        if typed.utf16.count <= Self.maxAbout || typed.utf16.count < about.utf16.count { about = typed }
    }

    public func choose(_ audience: Audience) {
        if busy || (audience == .team && teams.isEmpty) { return }
        chosen = true
        self.audience = audience
    }

    public func type(person typed: String) {
        guard isOpen, !busy else { return }
        peopleError = nil
        search.type(typed, as: user) { [weak self] in Set(self?.invitees.compactMap(\.user) ?? []) }
    }

    public func pick(_ person: UserBrief) { add(PackInvitee(user: person.id, name: person.name, email: person.email)) }
    public func pickEmail() { if let email = search.email { add(PackInvitee(user: nil, name: "", email: email)) } }

    private func add(_ invitee: PackInvitee) {
        guard !busy else { return }
        // Someone already chosen stays as they are (a viewer stays a viewer).
        if !invitees.contains(where: { $0.id == invitee.id }) { invitees.append(invitee) }
        search.clear()
        peopleError = nil
    }

    public func role(_ id: String, _ role: String) {
        if !busy, let i = invitees.firstIndex(where: { $0.id == id }) { invitees[i].role = role }
    }
    public func remove(_ id: String) { if !busy { invitees.removeAll { $0.id == id } } }

    /// Makes the pack, brings each person in, and opens it. A name that will not do, or a name typed in the person field that was not
    /// chosen, is said at its field before anything is sent; a whole address typed there is taken as the person meant it.
    public func create() {
        guard isOpen, !busy, let user, workspace.engine.me.value?.id == user else { return }
        let name = Js.trim(name)
        if let refused = PackChecks.refusal(name, empty: "Give the pack a name.") {
            nameError = refused
            return
        }
        let choosing = audience != .justMe
        if choosing, search.email == nil, !Js.trim(search.text).isEmpty {
            peopleError = PersonSearch.pickSomeone
            return
        }
        if choosing { pickEmail() }
        let about = Js.trim(about)
        let share = audience == .team ? team.map { TeamPick(team: $0, role: teamRole) } : nil
        let people = choosing ? invitees : []
        chosen = true  // what was shown when Create was pressed is the choice: teams that come later change nothing
        (busy, nameError, peopleError, error) = (true, nil, nil, nil)
        Task { await make(name, about, share, people, user) }
    }

    private func make(_ name: String, _ about: String, _ share: TeamPick?, _ people: [PackInvitee], _ user: Int) async {
        func refuse(_ words: String) {
            busy = false
            error = words
            if workspace.engine.me.value?.id != user { reset() }  // nothing is said to another account
        }
        let made: PackMade
        do { made = try await api.createPack(uuid, name: name, description: about, share: share, user) } catch {
            // A pack deleted since had the uuid: the next try takes another.
            if (error as? ApiError)?.code == "uuid_taken" { uuid = UUID().uuidString.lowercased() }
            return refuse(PackMessages.words(error))
        }
        // A try that finds the pack an earlier one made sets on it only what differs: every field sent is in the pack's history.
        if !made.created, made.name != name || made.description != about || made.share != share {
            let sharing: TeamShare =
                made.share == share ? .unchanged : share.map { .with(team: $0.team, role: $0.role) } ?? .none
            do {
                try await api.updatePack(
                    made.uuid, name: made.name == name ? nil : name, description: made.description == about ? nil : about, share: sharing,
                    user)
            } catch { return refuse("\(Self.notYet) \(PackMessages.words(error))") }
        }
        var failed: [(String, String)] = []
        var notEmailed: [String] = []
        for person in people {
            do {
                if let id = person.user {
                    try await api.addMember(made.uuid, id, role: person.role, user)
                } else if !(try await api.invite(made.uuid, email: person.email, role: person.role, user)) {
                    notEmailed.append(person.label)
                }
            } catch { failed.append((person.label, PackMessages.words(error))) }
        }
        let library = withLibrary
        reset()
        guard workspace.engine.me.value?.id == user else { return }  // made, but neither opened nor said for another account
        if library { libraryFor = made.uuid }
        home.switchTo(made.uuid)
        toasts.say(PackToast("Made \(name). You are its owner."))
        if !failed.isEmpty {
            let who = failed.map(\.0).joined(separator: ", ")
            let reasons = Set(failed.map(\.1))
            let why = reasons.count == 1 ? ": \(reasons.first!.hasSuffix(".") ? String(reasons.first!.dropLast()) : reasons.first!)" : ""
            toasts.say(PackToast("Could not add \(who)\(why). Try again from Members."))
        }
        if !notEmailed.isEmpty {
            toasts.say(PackToast("The email to \(notEmailed.joined(separator: ", ")) did not go. Send it again from Members."))
        }
    }
}

/// Members' words: the web's (MembersDialog.jsx, time.js), with times in the person's zone.
public enum MembersWords {
    public static let hint = "Name search only finds people on your teams. To invite anyone else, type their full email address."
    public static let intro = "Owners manage who can see and edit this pack. Viewers can look but not change anything."
    public static let note =
        "Everyone with access sees every item in this pack, its threats included. A threat’s terrain mask, and which are hidden, stay yours."

    public static func label(_ member: PackMember) -> String { Js.trim(member.name).isEmpty ? member.email : member.name }

    /// "Here now", "Seen 2 h ago", "Not opened yet"; nothing for this person themselves.
    public static func seen(_ member: PackMember, here: Set<Int>, me: Int?, zone: TimeZone = .current, now: Date = Date()) -> String? {
        if member.userId == me { return nil }
        if here.contains(member.userId) { return "Here now" }
        return PackFacts.instant(member.seenAt).map { "Seen \(ago($0, zone: zone, now: now))" } ?? "Not opened yet"
    }

    static func ago(_ at: Date, zone: TimeZone, now: Date) -> String {
        let minutes = Int((now.timeIntervalSince(at) / 60 + 0.5).rounded(.down))
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = Int((Double(minutes) / 60 + 0.5).rounded(.down))
        return hours < 24 ? "\(hours) h ago" : PackFacts.shortDate(at, zone: zone, now: now)
    }

    /// "Invited Oct 4 as Editor · expires in 6 days".
    public static func pending(_ invite: Invite, zone: TimeZone = .current, now: Date = Date()) -> String {
        let sent = PackFacts.instant(invite.createdAt).map { PackFacts.shortDate($0, zone: zone, now: now) + " " } ?? ""
        let roles = ["owner": "Owner", "viewer": "Viewer", "admin": "admin", "member": "member"]
        return "Invited \(sent)as \(roles[invite.role] ?? "Editor") · \(expiry(invite.expiresAt, zone: zone, now: now))"
    }

    /// By the calendar in the person's zone: "expires today", "expires tomorrow", "expires in 6 days", or "expired".
    static func expiry(_ iso: String, zone: TimeZone, now: Date) -> String {
        guard let at = PackFacts.instant(iso) else { return "expiry unknown" }
        if at <= now { return "expired" }
        let calendar = PackPanelWords.calendar(zone)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: at)).day ?? 0
        return days == 0 ? "expires today" : days == 1 ? "expires tomorrow" : "expires in \(days) days"
    }
}

/// Members of the open pack (Android's `MembersViewModel`; the web's MembersDialog): who is in it, and for its owner inviting people,
/// their roles, handing the pack over, taking someone off, the invitations waiting and sharing with a team. One change at a time, after
/// which the people are read again and the open pack is asked what is new. The page is the open pack's, for one account: another pack or
/// account puts it away.
@MainActor
@Observable
public final class PackMembers {
    public enum Question: Equatable, Sendable, Identifiable {
        case handOver(PackMember)
        case remove(PackMember)
        case revoke(Invite)
        case stopSharing(PackPeople.Shared)
        public var id: String {
            switch self {
            case .handOver(let m): "hand-\(m.userId)"
            case .remove(let m): "remove-\(m.userId)"
            case .revoke(let i): "revoke-\(i.id)"
            case .stopSharing(let s): "stop-\(s.id)"
            }
        }
    }

    public private(set) var isOpen = false
    /// Opened from Invite: the field takes the keyboard.
    public private(set) var inviting = false
    public private(set) var pack = ""
    public private(set) var people: PackPeople?
    public private(set) var loadError: String?
    public private(set) var teams: [TeamSummary] = []
    /// Who the invite field holds: a teammate picked, or a whole address typed.
    public private(set) var chosen: PackInvitee?
    public var role = "editor"
    public private(set) var inviteError: String?
    public var shareTo: Int?
    public var shareRole = "editor"
    public private(set) var busy = false
    public private(set) var question: Question?
    public let search: PersonSearch
    @ObservationIgnored public let toasts = Announcer<PackToast>()

    @ObservationIgnored private let api: any PackScreensApi
    @ObservationIgnored private let home: PackHome
    @ObservationIgnored private let workspace: PackWorkspace
    @ObservationIgnored private var uuid = ""
    @ObservationIgnored private var user: Int?
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var page = 0

    public init(api: any PackScreensApi, workspace: PackWorkspace, home: PackHome, clock: PackClock = .system) {
        self.api = api
        self.workspace = workspace
        self.home = home
        search = PersonSearch(api: api, clock: clock)
        workspace.engine.me.onChange { [weak self] in if $0?.id != self?.user { self?.close() } }
        workspace.engine.open.onChange { [weak self] in if $0?.uuid != self?.uuid { self?.close() } }
    }

    /// This person owns the pack: only then are inviting, roles, the invitations and sharing offered.
    public var owner: Bool { people?.owner == true }
    public var me: Int? { user }
    /// Who is here now, by account.
    public var here: Set<Int> { Set(home.open?.people.compactMap(\.user) ?? []) }
    /// The teams it could be shared with: the person's own, but the one it is shared with now.
    public var shareable: [TeamSummary] { teams.filter { $0.id != people?.shared?.id } }
    public var shareTeam: TeamSummary? { shareable.first { $0.id == shareTo } ?? shareable.first }
    /// Under the invite field: who it holds, else how to find someone.
    public var inviteHint: String {
        guard let chosen, chosen.user != nil else { return MembersWords.hint }
        return "\(chosen.label), \(chosen.email). Type to look for someone else."
    }

    public func open(invite: Bool = false) {
        guard let user = workspace.engine.me.value?.id, let open = home.open else { return }
        inviting = invite
        if isOpen { return }
        page += 1
        (self.user, uuid, pack, isOpen) = (user, open.uuid, open.name, true)
        load()
    }

    public func close() {
        guard isOpen else { return }
        page += 1
        loads += 1
        search.clear()
        (isOpen, inviting, people, loadError, teams, chosen, role, inviteError) = (false, false, nil, nil, [], nil, "editor", nil)
        (shareTo, shareRole, question, user, uuid) = (nil, "editor", nil, nil, "")
    }

    /// Asks for the pack's people (and this person's teams) again; only the latest answer, for the page as it is, is shown.
    public func load() {
        guard isOpen, let user else { return }
        loads += 1
        let (number, uuid) = (loads, uuid)
        Task {
            do {
                let people = try await api.people(uuid, user)
                // Teams that could not be had leave sharing as it was offered.
                let teams = people.owner ? try? await api.teams(user) : nil
                guard number == loads else { return }
                self.people = people
                pack = people.pack
                if let teams { self.teams = teams }
                loadError = nil
                if !people.owner { question = nil }
            } catch { if number == loads { loadError = PackMessages.words(error) } }
        }
    }

    // MARK: Inviting

    public func type(person typed: String) {
        guard isOpen, !busy, typed != search.text else { return }
        inviteError = nil
        search.type(typed, as: user) { [weak self] in Set(self?.people?.members.map(\.userId) ?? []) }
        chosen = search.email.map { PackInvitee(user: nil, name: "", email: $0) }
    }

    public func pick(_ person: UserBrief) {
        let invitee = PackInvitee(user: person.id, name: person.name, email: person.email)
        chosen = invitee
        inviteError = nil
        search.show(invitee.label)
    }

    /// Brings in who the field holds, as the role beside it: a teammate is added at once, anyone else is invited by email.
    public func invite() {
        guard isOpen, owner else { return }
        guard let chosen else {
            if !Js.trim(search.text).isEmpty { inviteError = PersonSearch.pickSomeone }
            return
        }
        let (uuid, role, pack) = (uuid, role, pack)
        act(
            failed: { self.inviteError = $0 },
            done: {
                self.search.clear()
                (self.chosen, self.inviteError) = (nil, nil)
            }
        ) { [api] user in
            if let id = chosen.user {
                try await api.addMember(uuid, id, role: role, user)
                return "\(chosen.label) is in \(pack) now"
            }
            return try await api.invite(uuid, email: chosen.email, role: role, user)
                ? "Invited \(chosen.email)" : "Invited \(chosen.email), but the email did not go. Send it again under Pending."
        }
    }

    // MARK: Members, invitations, sharing

    /// Makes `member` an editor or a viewer; making them the owner is asked first (it cannot be taken back here).
    public func role(_ member: PackMember, _ role: String) {
        guard owner, member.role != "owner", role != member.role else { return }
        if role == "owner" {
            question = .handOver(member)
            return
        }
        let uuid = uuid
        act { [api] user in
            try await api.changeMember(uuid, member.userId, role: role, user)
            return "\(MembersWords.label(member)) is \(role == "viewer" ? "a viewer" : "an editor") now"
        }
    }

    public func ask(_ question: Question) { if owner { self.question = question } }
    public func dismissQuestion() { question = nil }

    public func resend(_ invite: Invite) {
        guard owner else { return }
        let (uuid, email) = (uuid, invite.email ?? "")
        act { [api] user in
            try await api.resendInvite(uuid, invite.id, user)
                ? "Sent the invitation to \(email) again"
                : "The invitation to \(email) is waiting, but its email did not go. Try again later."
        }
    }

    /// Shares the pack with the team picked; one team at a time, so this one takes the place of any other.
    public func share() {
        guard owner, let team = shareTeam else { return }
        let (uuid, role) = (uuid, shareRole)
        act { [api] user in
            try await api.updatePack(uuid, name: nil, description: nil, share: .with(team: team.id, role: role), user)
            return "Shared with \(team.name)\(role == "viewer" ? " to view" : "")"
        }
    }

    /// What the team the pack is shared with can do there.
    public func sharedRole(_ role: String) {
        guard owner, let shared = people?.shared, shared.role != role else { return }
        let uuid = uuid
        act { [api] user in
            try await api.updatePack(uuid, name: nil, description: nil, share: .with(team: shared.id, role: role), user)
            return "\(shared.name) can \(role == "viewer" ? "only view" : "edit") this pack now"
        }
    }

    /// Does what was asked about.
    public func confirm() {
        guard let asked = question else { return }
        question = nil
        guard owner else { return }
        let (uuid, pack) = (uuid, pack)
        switch asked {
        case .handOver(let member):
            // This person is an editor at once, before the people are read again, so no owner's control stays on offer meanwhile.
            act(done: { self.handed(to: member.userId) }) { [api] user in
                try await api.changeMember(uuid, member.userId, role: "owner", user)
                return "\(MembersWords.label(member)) owns \(pack) now. You are an editor."
            }
        case .remove(let member):
            act { [api] user in
                try await api.removeMember(uuid, member.userId, user)
                return "\(MembersWords.label(member)) is no longer in \(pack)"
            }
        case .revoke(let invite):
            act { [api] user in
                try await api.revokeInvite(uuid, invite.id, user)
                return "Withdrew the invitation to \(invite.email ?? "")"
            }
        case .stopSharing(let team):
            act { [api] user in
                try await api.updatePack(uuid, name: nil, description: nil, share: .none, user)
                return "\(team.name) no longer has this pack"
            }
        }
    }

    private func handed(to owner: Int) {
        people?.role = "editor"
        for i in people?.members.indices ?? 0..<0 {
            if people?.members[i].userId == owner {
                people?.members[i].role = "owner"
            } else if people?.members[i].userId == user {
                people?.members[i].role = "editor"
            }
        }
    }

    /// Makes one change for the page's account; what it came to lands only on the page it was asked from, and is said only to that account.
    private func act(
        failed: ((String) -> Void)? = nil, done: @escaping () -> Void = {}, _ change: @escaping (_ user: Int) async throws -> String
    ) {
        guard isOpen, let user else { return }
        if busy {
            toasts.say(PackToast(PackChecks.stillWorking))
            return
        }
        busy = true
        let asked = page
        Task {
            var said: String?
            do {
                said = try await change(user)
                if page == asked { done() }
            } catch {
                let words = PackMessages.words(error)
                if page == asked, let failed { failed(words) } else { said = words }
            }
            busy = false
            guard workspace.engine.me.value?.id == user else { return }
            if let said { toasts.say(PackToast(said)) }
            workspace.engine.refresh()
            if page == asked { load() }
        }
    }
}

/// Teams' words (TeamsDialog.jsx), with dates in the person's zone.
public enum TeamsWords {
    public static let intro = "A team lets you find each other by name and share a Mission Pack with everyone in it at once."
    public static let empty =
        "You are not in a team yet. Make one for your company or section, then invite people by email. Once they join, you can find them by name and share packs with everyone at once."
    public static let inviteHint = "They get an email with a link to join. Invitations last 14 days."

    public static func role(_ role: String) -> String { ["owner": "Owner", "admin": "Admin"][role] ?? "Member" }

    /// "18 members · Owner".
    public static func meta(_ team: TeamSummary) -> String { "\(PackPanelWords.count(team.memberCount, "member")) · \(role(team.role))" }

    /// "18 members · you are the owner · since Sep 1".
    public static func meta(_ team: Team, zone: TimeZone = .current, now: Date = Date()) -> String {
        let since = PackFacts.instant(team.summary.createdAt).map { " · since \(PackFacts.shortDate($0, zone: zone, now: now))" } ?? ""
        let you = ["owner": "the owner", "admin": "an admin"][team.summary.role] ?? "a member"
        return "\(PackPanelWords.count(team.members.count, "member")) · you are \(you)\(since)"
    }

    public static func joined(_ member: TeamMember, zone: TimeZone = .current, now: Date = Date()) -> String {
        member.email + (PackFacts.instant(member.joinedAt).map { " · joined \(PackFacts.shortDate($0, zone: zone, now: now))" } ?? "")
    }

    public static func label(_ member: TeamMember) -> String { Js.trim(member.name).isEmpty ? member.email : member.name }

    /// A refusal in words: a team's own where the pack's would name the wrong thing.
    static func refusal(_ error: any Error) -> String {
        var failure = PackFailure(error)
        switch failure.code {
        case "owner_only": return "Only the team's owner can do that."
        case "invalid_role": return "Only the team's owner can invite an admin."
        case nil where failure.status == 404: failure.code = "team_not_found"
        default: break
        }
        return PackMessages.words(failure)
    }
}

/// The person's teams (Android's `TeamsViewModel`; the web's TeamsDialog): the one chosen with its members and roles, inviting by email,
/// the invitations waiting, renaming, leaving or deleting it, and a new team. What each role may do is the server's: the owner everything,
/// an admin inviting and taking members off, a member leaving. What is begun belongs to the team it was begun on.
@MainActor
@Observable
public final class PackTeams {
    public enum Question: Equatable, Sendable, Identifiable {
        case handOver(TeamMember)
        case remove(TeamMember)
        case revoke(Invite)
        case leave
        case delete
        public var id: String {
            switch self {
            case .handOver(let m): "hand-\(m.userId)"
            case .remove(let m): "remove-\(m.userId)"
            case .revoke(let i): "revoke-\(i.id)"
            case .leave: "leave"
            case .delete: "delete"
            }
        }
    }

    /// A team's name being asked for: a new team, or that team renamed.
    public struct Naming: Equatable, Sendable {
        public var team: Int?
        public var name: String
        public var error: String?
    }

    public private(set) var isOpen = false
    public private(set) var teams: [TeamSummary] = []
    /// The list has answered: empty then means in no team.
    public private(set) var loaded = false
    public private(set) var listError: String?
    public private(set) var chosen: Int?
    private var held: TeamPage?
    public private(set) var teamError: String?
    public var email = "" { didSet { emailError = nil } }
    public var inviteRole = "member"
    public private(set) var emailError: String?
    public private(set) var busy = false
    public private(set) var question: Question?
    public private(set) var naming: Naming?
    @ObservationIgnored public let toasts = Announcer<PackToast>()

    @ObservationIgnored private let api: any PackScreensApi
    @ObservationIgnored private let workspace: PackWorkspace
    @ObservationIgnored private var user: Int?
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var listLoads = 0
    @ObservationIgnored private var teamLoads = 0
    /// A team just made is chosen before the list that has it comes back: missing from the list for now is not gone.
    @ObservationIgnored private var made: Int?

    static let lostTeam = "The answer did not come back, so the team may have been made. Look in the list before trying again."

    public init(api: any PackScreensApi, workspace: PackWorkspace) {
        self.api = api
        self.workspace = workspace
        workspace.engine.me.onChange { [weak self] in if $0?.id != self?.user { self?.close() } }
    }

    /// The team shown, once its page has come (never another team's while the chosen one's is on its way).
    public var shown: TeamPage? { held?.team.id == chosen ? held : nil }
    public var me: Int? { user }
    public var owner: Bool { shown?.team.summary.role == "owner" }
    public var manager: Bool { owner || shown?.team.summary.role == "admin" }
    public var chosenName: String { shown?.team.summary.name ?? teams.first { $0.id == chosen }?.name ?? "Team" }

    /// Never themselves or the owner; the owner takes off anyone else, an admin members only.
    public func removable(_ member: TeamMember) -> Bool {
        member.userId != user && member.role != "owner" && (owner || (manager && member.role == "member"))
    }

    private func allows(_ asked: Question) -> Bool {
        switch asked {
        case .handOver(let member): owner && member.userId != user
        case .remove(let member): removable(member)
        case .revoke: manager
        case .leave: shown != nil && !owner
        case .delete: owner
        }
    }

    public func open() {
        guard !isOpen, let user = workspace.engine.me.value?.id else { return }
        page += 1
        (self.user, isOpen, made) = (user, true, nil)
        loadList()
    }

    public func close() {
        guard isOpen else { return }
        page += 1
        listLoads += 1
        teamLoads += 1
        (isOpen, teams, loaded, listError, held, naming, user, made) = (false, [], false, nil, nil, nil, nil, nil)
        show(nil)
    }

    /// Shows team `id`: what was begun for another goes with it, so none of it is ever done to the wrong team.
    private func show(_ id: Int?) {
        guard id != chosen else { return }
        (chosen, email, emailError, inviteRole, teamError, question) = (id, "", nil, "member", nil, nil)
        if naming?.team != nil, !busy { naming = nil }
    }

    public func loadList() {
        guard isOpen, let user else { return }
        listLoads += 1
        let number = listLoads
        Task {
            do {
                let teams = try await api.teams(user)
                guard number == listLoads else { return }
                if teams.contains(where: { $0.id == made }) { made = nil }
                (self.teams, loaded, listError) = (teams, true, nil)
                if let chosen, chosen != made, !teams.contains(where: { $0.id == chosen }) { show(nil) }
            } catch { if number == listLoads { listError = "Your teams could not be loaded." } }
        }
    }

    public func choose(_ id: Int?) {
        show(id)
        if id != nil { loadTeam() }
    }

    public func loadTeam() {
        guard isOpen, let user, let id = chosen else { return }
        teamLoads += 1
        let number = teamLoads
        teamError = nil
        Task {
            do {
                let page = try await api.team(id, user)
                guard number == teamLoads, chosen == id else { return }
                held = page
                if let asked = question, !allows(asked) { question = nil }
            } catch {
                guard number == teamLoads, chosen == id else { return }
                let failure = PackFailure(error)
                let gone = failure.status == 404 || failure.code == "team_not_found"
                teamError = gone || failure.code != nil ? TeamsWords.refusal(error) : "The team could not be loaded."
                if gone { loadList() }
            }
        }
    }

    // MARK: Naming

    public func newTeam() { naming = Naming(team: nil, name: "") }
    public func rename() { if manager, let team = shown?.team { naming = Naming(team: team.id, name: team.summary.name) } }
    public func name(_ typed: String) {
        guard let last = naming?.name, !busy, typed != last else { return }
        naming?.name = PackChecks.typed(typed, over: last)
        naming?.error = nil
    }
    public func dismissName() { if !busy { naming = nil } }

    /// Makes the team named (its owner), or renames the team it was asked for. A new team's answer lost, it may have been made: the call is
    /// not repeatable, so it is said to look first.
    public func submitName() {
        guard let asked = naming, let user, !busy else { return }
        let name = Js.trim(asked.name)
        if let refused = PackChecks.refusal(name) {
            naming?.error = refused
            return
        }
        if let id = asked.team, id != shown?.team.id {
            naming = nil
            return
        }
        busy = true
        let (page, was) = (page, chosenName)
        Task {
            var said: String?
            let done = asked.team == nil ? "Made \(name). You are its owner." : "Renamed \(was) to \(name)"
            do {
                if let id = asked.team {
                    try await api.renameTeam(id, name, user)
                } else {
                    let id = try await api.createTeam(name, user)
                    if self.page == page {
                        made = id
                        show(id)
                    }
                }
                said = done
            } catch {
                if PackChecks.doneUnread(error) {
                    said = done
                } else {
                    let words = asked.team == nil && PackChecks.lostAnswer(error) ? Self.lostTeam : TeamsWords.refusal(error)
                    if self.page == page { naming?.error = words } else { said = words }
                }
            }
            busy = false
            finish(said, user, page) { if said != nil { self.naming = nil } }
        }
    }

    // MARK: Inviting, members

    public func invite() {
        guard manager, let team = shown?.team else { return }
        guard let address = PackChecks.email(Js.trim(email)) else {
            emailError = "Type their whole email address."
            return
        }
        let role = owner ? inviteRole : "member"
        let name = team.summary.name
        act(failed: { self.emailError = $0 }, done: { self.email = "" }) { [api] user in
            try await api.inviteToTeam(team.id, email: address, role: role, user)
                ? "Invited \(address) to \(name)"
                : "Invited \(address) to \(name), but the email did not go. Withdraw it and invite them again."
        }
    }

    public func role(_ member: TeamMember, _ role: String) {
        guard owner, let team = shown?.team, member.userId != user, member.role != "owner", role != member.role else { return }
        if role == "owner" {
            question = .handOver(member)
            return
        }
        act { [api] user in
            try await api.changeTeamMember(team.id, member.userId, role: role, user)
            return "\(TeamsWords.label(member)) is \(role == "admin" ? "an admin" : "a member") now"
        }
    }

    public func ask(_ question: Question) { if allows(question) { self.question = question } }
    public func dismissQuestion() { question = nil }

    /// Does what was asked about, if it is still this person's to do.
    public func confirm() {
        guard let asked = question else { return }
        question = nil
        guard allows(asked), let team = shown?.team else { return }
        let name = team.summary.name
        switch asked {
        case .handOver(let member):
            act(done: { self.handed(to: member.userId) }) { [api] user in
                try await api.changeTeamMember(team.id, member.userId, role: "owner", user)
                return "\(TeamsWords.label(member)) owns \(name) now"
            }
        case .remove(let member):
            act { [api] user in
                try await api.removeTeamMember(team.id, member.userId, user)
                return "\(TeamsWords.label(member)) is no longer in \(name)"
            }
        case .revoke(let invite):
            act { [api] user in
                try await api.revokeTeamInvite(team.id, invite.id, user)
                return "Withdrew the invitation to \(invite.email ?? "")"
            }
        case .leave:
            act(done: { self.gone(team.id) }) { [api] user in
                try await api.removeTeamMember(team.id, user, user)
                return "You left \(name)"
            }
        case .delete:
            act(done: { self.gone(team.id) }) { [api] user in
                try await api.deleteTeam(team.id, user)
                return "Deleted \(name)"
            }
        }
    }

    private func handed(to owner: Int) {
        held?.team.summary.role = "admin"
        inviteRole = "member"
        for i in held?.team.members.indices ?? 0..<0 {
            if held?.team.members[i].userId == owner {
                held?.team.members[i].role = "owner"
            } else if held?.team.members[i].userId == user {
                held?.team.members[i].role = "admin"
            }
        }
    }

    private func gone(_ id: Int) {
        teams.removeAll { $0.id == id }
        if chosen == id { show(nil) }
    }

    private func act(
        failed: ((String) -> Void)? = nil, done: @escaping () -> Void = {}, _ change: @escaping (_ user: Int) async throws -> String
    ) {
        guard isOpen, let user else { return }
        if busy {
            toasts.say(PackToast(PackChecks.stillWorking))
            return
        }
        busy = true
        let (page, team) = (page, chosen)
        Task {
            var said: String?
            var landed = {}
            do {
                said = try await change(user)
                landed = done
            } catch {
                if PackChecks.doneUnread(error) {
                    said = "That was done, but its answer could not be read."
                    landed = done
                } else if let failed, self.page == page, chosen == team {
                    failed(TeamsWords.refusal(error))
                } else {
                    said = TeamsWords.refusal(error)
                }
            }
            busy = false
            finish(said, user, page) { if self.chosen == team { landed() } }
        }
    }

    /// What a change came to: landed on the page it was asked from, said only to its account, then the list and the team read again.
    private func finish(_ said: String?, _ user: Int, _ page: Int, _ land: () -> Void) {
        if self.page == page { land() }
        guard workspace.engine.me.value?.id == user else { return }
        if let said { toasts.say(PackToast(said)) }
        if isOpen {
            loadList()
            loadTeam()
        }
    }
}
