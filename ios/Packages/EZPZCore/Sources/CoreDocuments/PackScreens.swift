import CoreJS
import CoreMissionPacks
import CoreNetwork
import Foundation

/// The calls the mission-pack screens make, each for one account and never sent under another's session (Android's `PacksApi`,
/// `PeopleApi`, `TeamsApi` and `PackItemCalls` in one). `ApiClient` answers them in the app.
@MainActor
public protocol PackScreensApi: Sendable {
    func packs(_ user: Int) async throws -> [PackSummary]
    func invites(_ user: Int) async throws -> [Invite]
    func teams(_ user: Int) async throws -> [TeamSummary]
    func accept(_ invite: Int, _ user: Int) async throws -> InviteAccepted
    func decline(_ invite: Int, _ user: Int) async throws
    func finish(_ pack: String, _ user: Int) async throws
    func reopen(_ pack: String, _ user: Int) async throws
    /// A copy `user` owns: its uuid and the name the server gave it. Not repeatable: a lost answer may have made it.
    func duplicate(_ pack: String, name: String, _ user: Int) async throws -> (uuid: String, name: String)

    func events(_ pack: String, since: Int, limit: Int, _ user: Int) async throws -> PackEventPage
    /// Moves how far this person has looked to `seq`; how far the server now says they have.
    func markSeen(_ pack: String, _ seq: Int, _ user: Int) async throws -> Int

    /// Makes a pack under `uuid`, the device's choice, so a try whose answer was lost and is made again is the same pack.
    func createPack(_ uuid: String, name: String, description: String, share: TeamPick?, _ user: Int) async throws -> PackMade
    func updatePack(_ pack: String, name: String?, description: String?, share: TeamShare, _ user: Int) async throws
    func addMember(_ pack: String, _ member: Int, role: String, _ user: Int) async throws
    /// False when the invitation was made but its email did not go.
    func invite(_ pack: String, email: String, role: String, _ user: Int) async throws -> Bool
    func searchPeople(_ query: String, _ user: Int) async throws -> [UserBrief]
    func people(_ pack: String, _ user: Int) async throws -> PackPeople
    func changeMember(_ pack: String, _ member: Int, role: String, _ user: Int) async throws
    func removeMember(_ pack: String, _ member: Int, _ user: Int) async throws
    func resendInvite(_ pack: String, _ invite: Int, _ user: Int) async throws -> Bool
    func revokeInvite(_ pack: String, _ invite: Int, _ user: Int) async throws

    func team(_ id: Int, _ user: Int) async throws -> TeamPage
    func createTeam(_ name: String, _ user: Int) async throws -> Int
    func renameTeam(_ id: Int, _ name: String, _ user: Int) async throws
    func deleteTeam(_ id: Int, _ user: Int) async throws
    func changeTeamMember(_ id: Int, _ member: Int, role: String, _ user: Int) async throws
    func removeTeamMember(_ id: Int, _ member: Int, _ user: Int) async throws
    func inviteToTeam(_ id: Int, email: String, role: String, _ user: Int) async throws -> Bool
    func revokeTeamInvite(_ id: Int, _ invite: Int, _ user: Int) async throws

    /// Where a copied item came from and what an update from there would replace, as the server has it now.
    func source(_ pack: String, _ item: String, _ user: Int) async throws -> PackItemSource?
    func updateFromOriginal(_ pack: String, _ item: String, _ user: Int) async throws
}

/// A team a pack is shared with, and what its members can do in it (`editor` or `viewer`).
public struct TeamPick: Equatable, Sendable {
    public var team: Int
    public var role: String

    public init(team: Int, role: String) {
        self.team = team
        self.role = role
    }
}

/// A pack made: as the server has it now, and whether this try made it or an earlier one whose answer was lost did.
public struct PackMade: Equatable, Sendable {
    public var uuid: String
    public var name: String
    public var description: String
    public var share: TeamPick?
    public var created: Bool

    public init(uuid: String, name: String, description: String, share: TeamPick?, created: Bool) {
        self.uuid = uuid
        self.name = name
        self.description = description
        self.share = share
        self.created = created
    }
}

/// A pack's people as the server has them: its name, this person's role, its members, the invitations waiting (the owner's only; nil
/// when they could not be had, which leaves the members shown), and the team it is shared with.
public struct PackPeople: Equatable, Sendable {
    public struct Shared: Equatable, Sendable {
        public var id: Int
        public var name: String
        public var role: String

        public init(id: Int, name: String, role: String) {
            self.id = id
            self.name = name
            self.role = role
        }
    }
    public var pack: String
    public var role: String
    public var members: [PackMember]
    public var pending: [Invite]?
    public var shared: Shared?

    public init(pack: String, role: String, members: [PackMember], pending: [Invite]?, shared: Shared?) {
        self.pack = pack
        self.role = role
        self.members = members
        self.pending = pending
        self.shared = shared
    }

    public var owner: Bool { role == "owner" }
}

/// A team as its page shows it: the team, and its invitations waiting (none for a member; nil when they could not be had).
public struct TeamPage: Equatable, Sendable {
    public var team: Team
    public var invites: [Invite]?

    public init(team: Team, invites: [Invite]?) {
        self.team = team
        self.invites = invites
    }
}

/// The screens' calls over the app's client.
@MainActor
public struct ClientPackScreensApi: PackScreensApi {
    let client: ApiClient
    public init(_ client: ApiClient) { self.client = client }

    public func packs(_ user: Int) async throws -> [PackSummary] { try await client.listPacks(asUser: user) }
    public func invites(_ user: Int) async throws -> [Invite] { try await client.myInvites(asUser: user) }
    public func teams(_ user: Int) async throws -> [TeamSummary] { try await client.listTeams(asUser: user) }
    public func accept(_ invite: Int, _ user: Int) async throws -> InviteAccepted { try await client.acceptInvite(invite, asUser: user) }
    public func decline(_ invite: Int, _ user: Int) async throws { _ = try await client.declineInvite(invite, asUser: user) }
    public func finish(_ pack: String, _ user: Int) async throws { try await client.finishPack(pack, asUser: user) }
    public func reopen(_ pack: String, _ user: Int) async throws { try await client.reopenPack(pack, asUser: user) }
    public func duplicate(_ pack: String, name: String, _ user: Int) async throws -> (uuid: String, name: String) {
        let made = try await client.duplicatePack(pack, name: name, asUser: user).summary
        return (made.uuid, made.name)
    }

    public func events(_ pack: String, since: Int, limit: Int, _ user: Int) async throws -> PackEventPage {
        try await client.packEvents(pack, since: since, limit: limit, asUser: user)
    }
    public func markSeen(_ pack: String, _ seq: Int, _ user: Int) async throws -> Int {
        try await client.markPackSeen(pack, seq: seq, asUser: user).seenSeq
    }

    private static func shared(_ summary: PackSummary) -> TeamPick? {
        summary.team.map { TeamPick(team: $0.id, role: $0.role ?? "editor") }
    }

    public func createPack(_ uuid: String, name: String, description: String, share: TeamPick?, _ user: Int) async throws -> PackMade {
        let made = try await client.createPack(
            name: name, description: description, share: share.map { .with(team: $0.team, role: $0.role) } ?? .unchanged, uuid: uuid,
            asUser: user)
        let pack = made.value.summary
        return PackMade(
            uuid: pack.uuid, name: pack.name, description: pack.description, share: Self.shared(pack), created: made.created)
    }
    public func updatePack(_ pack: String, name: String?, description: String?, share: TeamShare, _ user: Int) async throws {
        _ = try await client.updatePack(pack, name: name, description: description, share: share, asUser: user)
    }
    public func addMember(_ pack: String, _ member: Int, role: String, _ user: Int) async throws {
        _ = try await client.addPackMember(pack, user: member, role: role, asUser: user)
    }
    public func invite(_ pack: String, email: String, role: String, _ user: Int) async throws -> Bool {
        try await client.inviteToPack(pack, email: email, role: role, asUser: user).value.emailSent != false
    }
    public func searchPeople(_ query: String, _ user: Int) async throws -> [UserBrief] {
        try await client.searchPeople(query, asUser: user)
    }
    public func people(_ pack: String, _ user: Int) async throws -> PackPeople {
        let whole = try await client.pack(pack, asUser: user)
        let owner = whole.summary.role == "owner"
        // Invitations that could not be had leave the members shown.
        let pending = owner ? (try? await client.packInvites(pack, asUser: user))?.filter { $0.status == "pending" } : []
        return PackPeople(
            pack: whole.summary.name, role: whole.summary.role, members: whole.members, pending: pending,
            shared: whole.summary.team.map { .init(id: $0.id, name: $0.name, role: $0.role ?? "editor") })
    }
    public func changeMember(_ pack: String, _ member: Int, role: String, _ user: Int) async throws {
        _ = try await client.changePackMember(pack, user: member, role: role, asUser: user)
    }
    public func removeMember(_ pack: String, _ member: Int, _ user: Int) async throws {
        _ = try await client.removePackMember(pack, user: member, asUser: user)
    }
    public func resendInvite(_ pack: String, _ invite: Int, _ user: Int) async throws -> Bool {
        try await client.resendPackInvite(pack, invite: invite, asUser: user).emailSent != false
    }
    public func revokeInvite(_ pack: String, _ invite: Int, _ user: Int) async throws {
        _ = try await client.revokePackInvite(pack, invite: invite, asUser: user)
    }

    public func team(_ id: Int, _ user: Int) async throws -> TeamPage {
        let team = try await client.team(id, asUser: user)
        let manager = team.summary.role == "owner" || team.summary.role == "admin"
        let invites = manager ? (try? await client.teamInvites(id, asUser: user))?.filter { $0.status == "pending" } : []
        return TeamPage(team: team, invites: invites)
    }
    public func createTeam(_ name: String, _ user: Int) async throws -> Int { try await client.createTeam(name: name, asUser: user).id }
    public func renameTeam(_ id: Int, _ name: String, _ user: Int) async throws {
        try await client.renameTeam(id, name: name, asUser: user)
    }
    public func deleteTeam(_ id: Int, _ user: Int) async throws { _ = try await client.deleteTeam(id, asUser: user) }
    public func changeTeamMember(_ id: Int, _ member: Int, role: String, _ user: Int) async throws {
        _ = try await client.changeTeamMember(id, user: member, role: role, asUser: user)
    }
    public func removeTeamMember(_ id: Int, _ member: Int, _ user: Int) async throws {
        _ = try await client.removeTeamMember(id, user: member, asUser: user)
    }
    public func inviteToTeam(_ id: Int, email: String, role: String, _ user: Int) async throws -> Bool {
        try await client.inviteToTeam(id, email: email, role: role, asUser: user).emailSent != false
    }
    public func revokeTeamInvite(_ id: Int, _ invite: Int, _ user: Int) async throws {
        _ = try await client.revokeTeamInvite(id, invite: invite, asUser: user)
    }

    public func source(_ pack: String, _ item: String, _ user: Int) async throws -> PackItemSource? {
        try await client.packItem(pack, item, asUser: user).source
    }
    public func updateFromOriginal(_ pack: String, _ item: String, _ user: Int) async throws {
        _ = try await client.updateFromOriginal(pack, item, asUser: user)
    }
}

/// What something in the pack screens came to, for the frame's toasts, with what the toast offers.
public struct PackToast: Equatable, Sendable {
    public var words: String
    /// *Open pack*: a copy into a pack that is not the one open.
    public var openPack: String?
    /// *Open Library*, at this kind (`lz`, `route`, `pointset`, `threatset`).
    public var library: String?

    public init(_ words: String, openPack: String? = nil, library: String? = nil) {
        self.words = words
        self.openPack = openPack
        self.library = library
    }
}

/// What the pack screens share: the checks a name has to pass, an email address, and an answer that may have been lost.
enum PackChecks {
    static let stillWorking = "Still working on the last change. Try again in a moment."
    static let nameRefused = "Give it a name of 1 to 100 characters."
    static let maxName = 100

    static func characters(_ text: String) -> Int { text.unicodeScalars.count }

    /// Why `name` (trimmed) will not do: the server's rule, 1 to 100 characters and no control characters.
    static func refusal(_ name: String, empty: String = "Give it a name.") -> String? {
        if name.isEmpty { return empty }
        if characters(name) > maxName || name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return nameRefused }
        return nil
    }

    /// What is typed in a name field: one too long can always be made shorter, never longer.
    static func typed(_ next: String, over last: String) -> String {
        characters(next) > maxName && characters(next) > characters(last) ? last : next
    }

    static func cut(_ text: String, _ limit: Int) -> String {
        characters(text) <= limit ? text : String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit)))
    }

    /// A whole email address, as the web tests one (`^[^\s@]+@[^\s@]+\.[^\s@]+$`), lower-cased; nil for anything else.
    static func email(_ text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        guard !scalars.contains(where: Js.isSpace), scalars.count(where: { $0 == "@" }) == 1, let at = scalars.firstIndex(of: "@"), at > 0
        else { return nil }
        let domain = scalars[(at + 1)...]
        guard domain.indices.contains(where: { domain[$0] == "." && $0 > domain.startIndex && $0 < domain.endIndex - 1 }) else {
            return nil
        }
        return text.lowercased()
    }

    /// An answer that may have been lost after the server did what was asked: none after the request went, or a gateway's.
    static func lostAnswer(_ error: any Error) -> Bool {
        guard let error = error as? ApiError else { return false }
        if case .network(let sent) = error.kind { return sent }
        return error.status == 502 || error.status == 504 || (520...524).contains(error.status)
    }

    /// Done, but its answer could not be read.
    static func doneUnread(_ error: any Error) -> Bool { (error as? ApiError).map { (200..<300).contains($0.status) } ?? false }
}
