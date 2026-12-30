import CoreJS
import CoreMissionPacks
import CoreNetwork
import Foundation
import Observation

/// The pack open last, so the next launch opens it again (the web's `ezpz.openPack`): on the device only, one slot with the account it is
/// for, so another person signing in never opens it.
@MainActor
public protocol LastPack: AnyObject {
    func id(_ user: Int) -> String?
    func remember(_ user: Int, _ uuid: String?)
}

@MainActor
public final class DefaultsLastPack: LastPack {
    private let defaults: UserDefaults
    private let key: String
    public init(_ key: String = "ezpz.openPack", defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
    }

    public func id(_ user: Int) -> String? {
        guard let kept = defaults.stringArray(forKey: key), kept.count == 2, kept[0] == String(user) else { return nil }
        return kept[1]
    }

    public func remember(_ user: Int, _ uuid: String?) {
        if let uuid { defaults.set([String(user), uuid], forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// Someone who has the open pack open now, or is in it.
public struct PackPersonFacts: Equatable, Sendable, Identifiable {
    public var user: Int?
    public var name: String
    public var me: Bool
    public var here: Bool

    public var id: String { user.map(String.init) ?? name }

    public init(user: Int?, name: String, me: Bool, here: Bool = false) {
        self.user = user
        self.name = name
        self.me = me
        self.here = here
    }
}

/// The open pack as the frame shows it (Android's `OpenPackUi`), narrowed to what is shown: a pointer that moves changes nothing here.
public struct OpenPackFacts: Equatable, Sendable {
    public struct Dropped: Equatable, Sendable {
        public var id: String
        public var reason: String
    }

    public var uuid: String
    public var name: String
    /// The device holds the pack.
    public var loaded: Bool
    /// Who has it open now, each once, this person included.
    public var people: [PackPersonFacts]
    public var status: PackStatus
    public var finished: Bool
    public var readOnly: Bool
    /// Edits on the device that the pack has not confirmed yet.
    public var pending: Int
    /// owner, editor or viewer; nil before anything says.
    public var role: String?
    public var finishedBy: String?
    public var finishedAt: String?
    public var description: String?
    /// Its members, by name or address.
    public var members: [PackPersonFacts]
    /// Who can see it: its members, and a team's.
    public var audience: Int
    /// This person's edits the pack would not take while it was open, waiting to be kept or let go.
    public var dropped: [Dropped]
    /// The newest event the device knows of, and how far the server says this person has looked (nil until it has answered in this run:
    /// the device's copy can carry an old one).
    public var head: Int
    public var seen: Int?

    public var others: [PackPersonFacts] { people.filter { !$0.me } }
    public var owner: Bool { role == "owner" }
    public var canEdit: Bool { !readOnly && (role == "owner" || role == "editor") }

    static func of(_ state: PackState, listed: PackSummary?, me: Int?) -> OpenPackFacts {
        let session = state.session
        let pack = session?.pack
        let me = session?.me ?? me
        func whole(_ tree: JSONTree?) -> Int? { tree?.numberValue.flatMap { Int(exactly: $0.value) } }
        func filled(_ tree: JSONTree?) -> String? { tree?.stringValue.flatMap { Js.trim($0).isEmpty ? nil : $0 } }
        var people: [PackPersonFacts] = []
        for person in state.people {
            guard let name = filled(person["name"]) else { continue }
            let facts = PackPersonFacts(user: whole(person["user_id"]), name: name, me: me != nil && whole(person["user_id"]) == me)
            if !people.contains(where: { $0.id == facts.id }) { people.append(facts) }
        }
        let here = Set(people.compactMap(\.user))
        var members: [PackPersonFacts] = []
        for member in session?.members ?? JSONArray() {
            guard let id = whole(member["user_id"]), let name = filled(member["name"]) ?? filled(member["email"]),
                !members.contains(where: { $0.user == id })
            else { continue }
            members.append(.init(user: id, name: name, me: id == me, here: here.contains(id)))
        }
        // The session says how it stands now; the list, only before the device holds it.
        return OpenPackFacts(
            uuid: state.uuid, name: session?.name ?? listed?.name ?? "Mission Pack", loaded: session != nil, people: people,
            status: state.status,
            finished: session != nil ? PackFacts.finished(state) : listed?.isFinished == true, readOnly: state.readOnly,
            pending: session?.pending.count ?? 0, role: session != nil ? pack?["role"]?.stringValue : listed?.role,
            finishedBy: session != nil ? filled(pack?["finished_by"]?["name"]) : listed?.finishedBy?.name,
            finishedAt: session != nil ? pack?["finished_at"]?.stringValue : listed?.finishedAt,
            description: filled(pack?["description"]), members: members.filter(\.here) + members.filter { !$0.here },
            audience: session.map(PackFacts.audience) ?? 0,
            dropped: (session?.dropped ?? []).compactMap { op in op.id.map { .init(id: $0, reason: op.reason) } },
            head: max(session?.seq ?? 0, whole(pack?["head_seq"]) ?? 0),
            seen: state.status == .polling || state.status == .live ? whole(pack?["seen_seq"]) ?? 0 : nil)
    }
}

/// How the open pack stands, as the workspace capsule's symbol says it: a shape of its own for each, never colour alone.
public enum PackStanding: Equatable, Sendable {
    case synced, saving, offline, opening, paused, unreachable, gone, finished

    /// Worth saying in words under the phone's row.
    public var attention: Bool { [.offline, .paused, .unreachable, .gone].contains(self) }

    public static func of(_ pack: OpenPackFacts) -> PackStanding {
        switch pack.status {
        case .loading: .opening
        case .error: .unreachable
        case .gone: .gone
        case .paused: .paused
        case _ where pack.finished: .finished
        case .offline: .offline
        default: pack.pending > 0 ? .saving : .synced
        }
    }
}

/// The words of the switcher and the frame for a pack, the web's (WorkspaceSwitcher.jsx, TopBar.jsx).
public enum PackWords {
    public static let teamless = "You are not in a team yet"

    public static func role(_ role: String?) -> String {
        ["owner": "Owner", "editor": "Editor", "viewer": "Viewer"][role ?? ""] ?? role ?? ""
    }

    static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n) \(n == 1 ? one : many ?? one + "s")" }

    /// "3 LZ/PZ · 2 route sets · 1 point set", what a pack holds; empty for nothing.
    public static func counts(_ counts: PackItemCounts) -> String {
        func some(_ key: String, _ one: String) -> String? {
            guard let n = counts.counts[key], n > 0 else { return nil }
            return key == "lz" ? "\(n) LZ/PZ" : plural(n, one)
        }
        return [
            some("lz", ""), some("route", "route set"), some("pointset", "point set"), some("threatset", "threat set"),
            some("document", "document"), some("maplayer", "map layer"),
        ].compactMap { $0 }.joined(separator: " · ")
    }

    /// "4 members · you are Owner", or "Finished Sep 22 · read-only".
    public static func meta(_ pack: PackSummary, zone: TimeZone = .current, now: Date = Date()) -> String {
        if pack.isFinished {
            let at = PackFacts.instant(pack.finishedAt).map { " " + PackFacts.shortDate($0, zone: zone, now: now) } ?? ""
            return "Finished\(at) · read-only"
        }
        let n = pack.audienceCount > 0 ? pack.audienceCount : max(pack.memberCount, 1)
        return "\(plural(n, "member")) · you are \(role(pack.role))"
    }

    /// "You are not in a team yet", "B Co 2-10 AVN", "B Co 2-10 AVN and 1 other team".
    public static func teams(_ teams: [TeamSummary]) -> String {
        switch teams.count {
        case 0: teamless
        case 1: teams[0].name
        default: "\(teams[0].name) and \(plural(teams.count - 1, "other team"))"
        }
    }

    /// An invitation in its parts: who, "invited you to", what, and as what.
    public static func invite(_ invite: Invite) -> (who: String, team: Bool, what: String, role: String?) {
        let name = invite.invitedBy?.name ?? ""
        let who = Js.trim(name).isEmpty ? "Someone" : name
        if let team = invite.team, invite.pack == nil { return (who, true, team.name, nil) }
        return (who, false, invite.pack?.name ?? "a pack", role(invite.role))
    }

    /// How the open pack stands (the web's top bar).
    public static func status(_ pack: OpenPackFacts) -> String {
        switch pack.status {
        case .loading: "Opening…"
        case .error: "Cannot reach the pack"
        case .gone: "No longer available"
        case .paused: "Paused · changes kept on this device"
        case _ where pack.finished: "Read-only for everyone"
        case .offline: pack.pending > 0 ? "Offline · changes will send when back" : "Offline"
        case _ where pack.pending > 0: "Saving changes…"
        case .polling: "All changes synced"
        case .live: "Live · all changes synced"
        }
    }

    /// How it stands, for a screen reader's sentence: "live, all changes synced", "offline".
    static func spokenStatus(_ pack: OpenPackFacts) -> String {
        var words = status(pack).replacingOccurrences(of: " · ", with: ", ")
        if words.hasSuffix("…") { words.removeLast() }
        return words.prefix(1).lowercased() + words.dropFirst()
    }

    /// A finished pack in two sentences: "OP DK was finished by Colin McFadden on Oct 5 at 14:20." and what that means.
    public static func finished(_ pack: OpenPackFacts, zone: TimeZone = .current, now: Date = Date()) -> (String, String) {
        let at = PackFacts.instant(pack.finishedAt).map { " on \(PackFacts.dateAtTime($0, zone: zone, now: now))" } ?? ""
        return ("\(pack.name) was finished by \(pack.finishedBy.map(Js.trim) ?? "its owner")\(at).", "It is read-only for everyone.")
    }

    /// What the workspace capsule says to VoiceOver.
    public static func capsule(_ pack: OpenPackFacts?) -> String {
        guard let pack else { return "Workspace: Personal" }
        let standing = PackStanding.of(pack)
        if pack.finished {
            return "Workspace: Mission Pack \(pack.name), finished and read-only"
                + (standing == .finished ? "" : ", \(spokenStatus(pack))")
        }
        let names = pack.people.map(\.name)
        let here =
            switch names.count {
            case 0: ""
            case 1: " 1 person here now: \(names[0])."
            case 2, 3: " \(names.count) people here now: \(names.dropLast().joined(separator: ", ")) and \(names.last!)."
            default: " \(names.count) people here now: \(names.prefix(3).joined(separator: ", ")) and \(names.count - 3) more."
            }
        return "Workspace: Mission Pack \(pack.name), \(spokenStatus(pack)).\(here)"
    }
}

/// A question about the open pack the frame shows, whatever asked it.
public enum PackQuestion: Equatable, Sendable, Identifiable {
    case finish(uuid: String, pack: String)
    case reopen(uuid: String, pack: String)
    case duplicate(uuid: String, pack: String, name: String, sending: Bool, error: String?)

    public var uuid: String {
        switch self {
        case .finish(let uuid, _), .reopen(let uuid, _), .duplicate(let uuid, _, _, _, _): uuid
        }
    }
    public var id: String {
        switch self {
        case .finish: "finish"
        case .reopen: "reopen"
        case .duplicate: "duplicate"
        }
    }
    var sending: Bool { if case .duplicate(_, _, _, true, _) = self { true } else { false } }
}

/// The workspace: which one edits go to (the Library, or a Mission Pack), the switcher's lists, and finishing, reopening and copying the
/// open pack (Android's `WorkspaceViewModel`; the web's `usePacksHome` and the switching half of `usePackWorkspace`). The pack open last
/// is opened again when packs start for the account; accepting an invitation to a pack opens it.
///
/// Switches are made one at a time, and the latest asked for wins over one still waiting. Everything shown belongs to the account packs
/// run for: another's lists go the moment the account changes, and an answer for an account no longer here is not shown.
@MainActor
@Observable
public final class PackHome {
    /// The open pack; nil in the Library.
    public private(set) var open: OpenPackFacts?
    public private(set) var packs: [PackSummary] = []
    public private(set) var invites: [Invite] = []
    public private(set) var teams: [TeamSummary] = []
    /// A load has answered for this account: an empty list then means none.
    public private(set) var loaded = false
    /// The last time the lists were asked for it did not work: what is shown is what was there.
    public private(set) var listError: String?
    /// An invitation is being answered, or a workspace opened.
    public private(set) var busy = false
    /// What became of the last invitation answered, when it did not go through: said in the switcher, which covers a toast.
    public private(set) var answerError: String?
    public private(set) var question: PackQuestion?
    /// A pack asked for by the person (or joined) has opened: the frame shows its panel. Counts each one.
    public private(set) var arrivals = 0
    /// What an action came to, for the frame's toasts.
    @ObservationIgnored public let toasts = Announcer<PackToast>()

    @ObservationIgnored private let api: any PackScreensApi
    @ObservationIgnored private let workspace: PackWorkspace
    @ObservationIgnored private let last: any LastPack
    @ObservationIgnored private let clock: PackClock
    private struct Wanted {
        var uuid: String?
        var onlyIfOpen: String?
        var asked: Bool
    }
    @ObservationIgnored private var wanted: Wanted?
    @ObservationIgnored private var switching = false
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var acting = false
    @ObservationIgnored private var user: Int?
    @ObservationIgnored private var restoredFor: Set<Int> = []
    @ObservationIgnored private var joinWaiting: String?
    @ObservationIgnored private var joinedOpened: Set<Int> = []

    private var engine: PackEngine { workspace.engine }

    public init(api: any PackScreensApi, workspace: PackWorkspace, last: any LastPack, clock: PackClock = .system) {
        self.api = api
        self.workspace = workspace
        self.last = last
        self.clock = clock
        engine.open.onChange { [weak self] in self?.changed($0) }
        engine.me.onChange { [weak self] in self?.account($0?.id) }
        account(engine.me.value?.id)
        changed(engine.open.value)
    }

    /// Packs run here now: the switcher offers them.
    public var available: Bool { workspace.user != nil }

    // MARK: Following the engine

    private func account(_ now: Int?) {
        guard now != user else { return }
        user = now
        (packs, invites, teams, loaded, listError, answerError, question) = ([], [], [], false, nil, nil, nil)
        guard let now else { return }
        // The pack to open first, then the lists. One an invitation link let them in to meanwhile is opened, not the one remembered.
        let joined = joinWaiting
        joinWaiting = nil
        let remembered = restoredFor.insert(now).inserted ? last.id(now) : nil
        if let uuid = joined ?? remembered { want(Wanted(uuid: uuid, asked: joined != nil)) }
        refresh()
    }

    private func changed(_ state: PackState?) {
        let next = state.map { state in OpenPackFacts.of(state, listed: packs.first { $0.uuid == state.uuid }, me: user) }
        guard next != open else { return }
        let was = open
        open = next
        // A question about a pack goes with it; one whose copy is being made stays for its answer.
        if let asked = question, asked.uuid != next?.uuid, !asked.sending { question = nil }
        if let next, next.status == .gone, was?.status != .gone || was?.uuid != next.uuid {
            toasts.say(PackToast("\(next.name) is no longer available to you."))
            want(Wanted(uuid: nil, onlyIfOpen: next.uuid, asked: false))
            refresh()
        }
    }

    /// Asks for the packs, invitations and teams again.
    public func refresh() {
        guard let user else { return }
        loads += 1
        let number = loads
        Task {
            do {
                async let p = api.packs(user)
                async let i = api.invites(user)
                async let t = api.teams(user)
                let (packs, invites, teams) = try await (p, i, t)
                guard number == loads, user == self.user else { return }
                (self.packs, self.invites, self.teams) = (packs, invites.filter { $0.status == "pending" }, teams)
                (loaded, listError) = (true, nil)
                changed(engine.open.value)
            } catch {
                // What was there stays: a list that could not be refreshed is still the last one known.
                if number == loads, user == self.user { listError = PackMessages.words(error) }
            }
        }
    }

    /// The switcher has opened: someone may have added this person meanwhile.
    public func switcherOpened() {
        answerError = nil
        refresh()
    }

    // MARK: Switching

    /// Opens pack `uuid`, or the Library for nil: asked for, and made once what is being made now is done.
    public func switchTo(_ uuid: String?) { want(Wanted(uuid: uuid, asked: true)) }

    private func want(_ next: Wanted) {
        // A way out of a pack that went never takes the place of where the person asked to go.
        if next.onlyIfOpen != nil, let waiting = wanted, waiting.onlyIfOpen == nil { return }
        wanted = next
        guard !switching else { return }
        switching = true
        busy = true
        Task {
            while let next = wanted {
                wanted = nil
                await make(next)
            }
            switching = false
            busy = false
        }
    }

    private func make(_ next: Wanted) async {
        guard let user else { return }
        let current = engine.open.value?.uuid
        if let only = next.onlyIfOpen, current != only { return }
        if next.uuid == current {
            if next.asked, next.uuid != nil { arrivals += 1 }
            return
        }
        let came = await (next.uuid != nil ? workspace.openPack(next.uuid!) : workspace.closePack())
        switch came {
        case .done: break
        case .ownNotSaved:
            toasts.say(PackToast("Your LZ/PZ could not be saved, so the pack was not opened. It is still open here."))
            return
        case .lastChangeLost: toasts.say(PackToast("The last change to an item of the pack could not be saved."))
        }
        if self.user == user { last.remember(user, engine.open.value?.uuid) }
        if next.uuid != nil, engine.open.value?.uuid == next.uuid { arrivals += 1 }
    }

    // MARK: Invitations

    /// Accepts invitation `id` (and opens the pack it let them in to), or declines it. True when an accept let them in to a pack.
    @discardableResult
    public func answer(_ id: Int, accept: Bool) async -> Bool {
        guard !busy, let user else { return false }
        busy = true
        answerError = nil
        var joined = false
        do {
            if accept {
                let answer = try await api.accept(id, user)
                if user == self.user {
                    if let pack = answer.pack {
                        joinedOpened.insert(id)
                        joined = true
                        switchTo(pack.uuid)
                    }
                    toasts.say(PackToast(PackMessages.joined(answer)))
                }
            } else {
                try await api.decline(id, user)
            }
        } catch {
            if user == self.user { answerError = PackMessages.words(error) }
        }
        if !switching { busy = false }
        refresh()
        return joined
    }

    /// An invitation link let the person in: its pack opens, once, when packs run here.
    public func openJoined(_ answer: InviteAccepted) {
        guard let pack = answer.pack, joinedOpened.insert(answer.invite.id).inserted else {
            if user != nil { refresh() }
            return
        }
        if user == nil {
            joinWaiting = pack.uuid
            return
        }
        refresh()
        switchTo(pack.uuid)
    }

    // MARK: Finishing, reopening, copying

    public func askFinish() {
        if let pack = open, pack.owner, !pack.finished, pack.status != .gone { question = .finish(uuid: pack.uuid, pack: pack.name) }
    }

    public func askReopen() {
        if let pack = open, pack.owner, pack.finished, pack.status != .gone { question = .reopen(uuid: pack.uuid, pack: pack.name) }
    }

    /// Asks anyone in the open pack what to call a copy of it ("OP DK 2" to start with).
    public func askDuplicate() {
        guard let pack = open, pack.status != .gone else { return }
        question = .duplicate(
            uuid: pack.uuid, pack: pack.name, name: PackChecks.cut("\(pack.name) 2", PackChecks.maxName), sending: false, error: nil)
    }

    /// The question is put away; not while a copy is being made, whose answer is still to come.
    public func dismissQuestion() { if question?.sending != true { question = nil } }

    /// The copy's name as typed: what was said of the last one goes.
    public func copyName(_ typed: String) {
        guard case .duplicate(let uuid, let pack, let name, false, _) = question else { return }
        question = .duplicate(uuid: uuid, pack: pack, name: PackChecks.typed(typed, over: name), sending: false, error: nil)
    }

    /// Finishes the pack asked about. This person's changes go first: what the editors hold is written and what is on its way is waited
    /// for a while, since a finished pack refuses it; one still not sent then stops it, in words.
    public func finish() {
        guard case .finish(let uuid, let pack) = question else { return }
        question = nil
        act { [self] user in
            do { try await workspace.flushOpen() } catch {
                return "The last change to \(pack) could not be saved, so it was not finished."
            }
            switch await workspace.settled(uuid, clock: clock) {
            case .elsewhere: return "\(pack) was not finished: it is not open here now."
            case .waiting: return "Your last changes are still on their way to \(pack). Finish it once they are sent."
            case .settled: break
            }
            guard self.user == user else { return nil }
            try await api.finish(uuid, user)
            engine.refresh()
            return "\(pack) is finished and read-only for everyone."
        }
    }

    public func reopen() {
        guard case .reopen(let uuid, let pack) = question else { return }
        question = nil
        act { [self] user in
            try await api.reopen(uuid, user)
            engine.refresh()
            return "\(pack) is open for editing again."
        }
    }

    static let lostCopy = "The answer did not come back, so the copy may have been made. Look in the switcher before trying again."
    static let copyMade = "The copy was made. Open it from the switcher."

    /// Makes a copy of the pack asked about, named as typed (trimmed, in capitals), and opens it once made. An answer lost on the way may
    /// have made the copy (the call is not repeatable), so it is said to look first.
    public func duplicate() {
        guard case .duplicate(let uuid, let pack, let typed, false, _) = question, let user else { return }
        let name = Js.trim(typed).uppercased()
        if let refused = PackChecks.refusal(name) {
            question = .duplicate(uuid: uuid, pack: pack, name: typed, sending: false, error: refused)
            return
        }
        question = .duplicate(uuid: uuid, pack: pack, name: typed, sending: true, error: nil)
        Task {
            defer { refresh() }
            do {
                let made = try await api.duplicate(uuid, name: name, user)
                guard user == self.user else { return }
                question = nil
                switchTo(made.uuid)
                toasts.say(PackToast("Made \(made.name)."))
            } catch {
                guard user == self.user, case .duplicate(uuid, _, _, true, _) = question else { return }
                if PackChecks.doneUnread(error) {
                    question = nil
                    toasts.say(PackToast(Self.copyMade))
                    return
                }
                let words = PackChecks.lostAnswer(error) ? Self.lostCopy : PackMessages.words(error)
                question = .duplicate(uuid: uuid, pack: pack, name: typed, sending: false, error: words)
            }
        }
    }

    /// Runs a finish or a reopen for the account here now, one at a time; what it came to is said only to that account.
    private func act(_ block: @escaping (_ user: Int) async throws -> String?) {
        guard let user else { return }
        if acting {
            toasts.say(PackToast(PackChecks.stillWorking))
            return
        }
        acting = true
        Task {
            var words: String?
            do { words = try await block(user) } catch { words = PackMessages.words(error) }
            if let words, user == self.user { toasts.say(PackToast(words)) }
            acting = false
            refresh()
        }
    }
}

extension PackWorkspace {
    enum Settled { case settled, waiting, elsewhere }

    /// Waits, at most `ms`, for this person's edits to the open pack `uuid` to reach it. Leaving it is not their having arrived.
    func settled(_ uuid: String, within ms: Int = 10_000, clock: PackClock) async -> Settled {
        var waited = 0
        while true {
            guard let state = engine.open.value, state.uuid == uuid, let session = state.session else { return .elsewhere }
            if session.pending.isEmpty { return .settled }
            if waited >= ms { return .waiting }
            guard (try? await clock.sleep(100)) != nil else { return .waiting }
            waited += 100
        }
    }
}
