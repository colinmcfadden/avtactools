import CoreJS

// Mission packs, teams, invitations and finding people (docs/MISSION_PACKS.md): what the routes under `/api/packs`, `/api/teams`,
// `/api/invites` and `/api/users/search` answer, one type per body in `contracts/openapi.yaml` (Android's `PackDto.kt`).
//
// What an item holds and what an operation does are the web's JSON, carried as they came: a newer web release may add a field to
// either, and a pack is shared, so one person's app must not drop what another's wrote.

/// Who did something. `id` is nil once the account is deleted (the name stays as it was written) and for the server's own changes.
public struct PackPerson: ServerBody, Equatable, Hashable {
    public var id: Int?
    public var name: String

    public init(id: Int? = nil, name: String) {
        self.id = id
        self.name = name
    }

    public init(fields f: inout Fields) throws(BodyError) {
        id = try f.optionalInt("id")
        name = try f.string("name")
    }
}

/// The team a pack is shared with, and what its members may do there (`editor` or `viewer`).
public struct PackTeam: ServerBody, Equatable {
    public var id: Int
    public var name: String
    public var memberCount: Int
    public var role: String?

    public init(id: Int, name: String, memberCount: Int, role: String? = nil) {
        self.id = id
        self.name = name
        self.memberCount = memberCount
        self.role = role
    }

    public init(fields f: inout Fields) throws(BodyError) {
        id = try f.int("id")
        name = try f.string("name")
        memberCount = try f.int("member_count")
        role = try f.optionalString("role")
    }
}

/// Live items by kind; a kind a server does not count is 0.
public struct PackItemCounts: ServerBody, Equatable {
    public var counts: [String: Int]

    public init(_ counts: [String: Int] = [:]) { self.counts = counts }

    public subscript(kind: String) -> Int { counts[kind] ?? 0 }

    public init(fields f: inout Fields) throws(BodyError) {
        counts = [:]
        for kind in f.object.keys { counts[kind] = try f.int(kind) }
    }
}

/// A pack as a list shows it. `role` is the caller's; a `finished` pack is read-only for everyone until its owner reopens it.
public struct PackSummary: ServerBody, Equatable, Identifiable {
    public var uuid: String
    public var name: String
    public var description: String
    public var status: String
    public var role: String
    public var owner: PackPerson
    public var team: PackTeam?
    /// The number of the pack's latest event.
    public var headSeq: Int
    /// The newest event the caller has seen, on any of their devices; 0 if never.
    public var seenSeq: Int
    /// Members in their own right, not counting a shared team.
    public var memberCount: Int
    /// Everyone who can open the pack, each once: its members and its team's.
    public var audienceCount: Int
    public var itemCount: Int
    public var itemCounts: PackItemCounts
    public var finishedAt: String?
    public var finishedBy: PackPerson?
    public var createdAt: String
    public var updatedAt: String

    public var id: String { uuid }
    public var isFinished: Bool { status == "finished" }

    public init(fields f: inout Fields) throws(BodyError) {
        uuid = try f.string("uuid")
        name = try f.string("name")
        description = try f.string("description")
        status = try f.string("status")
        role = try f.string("role")
        owner = try f.body("owner")
        team = try f.optionalBody("team")
        headSeq = try f.int("head_seq")
        seenSeq = try f.int("seen_seq")
        memberCount = try f.int("member_count")
        audienceCount = try f.int("audience_count")
        itemCount = try f.int("item_count")
        itemCounts = try f.body("item_counts")
        finishedAt = try f.optionalString("finished_at")
        finishedBy = try f.optionalBody("finished_by")
        createdAt = try f.string("created_at")
        updatedAt = try f.string("updated_at")
    }
}

/// A pack whole: its members and every live item, exactly as after event `headSeq`.
public struct Pack: ServerBody {
    public var summary: PackSummary
    public var members: [PackMember]
    public var items: [PackItemDto]
    /// Where to open the live stream (`ws://` or `wss://`); nil where the deployment has none, and the client polls the log instead.
    public var liveUrl: String?

    public init(fields f: inout Fields) throws(BodyError) {
        summary = try PackSummary(fields: &f)
        members = try f.bodies("members")
        items = try f.bodies("items")
        liveUrl = try f.optionalString("live_url")
    }
}

/// Someone in a pack in their own right. `email` is their sign-in address; `seenAt` is when they last looked, nil if never.
public struct PackMember: ServerBody, Equatable, Identifiable {
    public var userId: Int
    public var name: String
    public var email: String
    public var role: String
    public var addedAt: String
    public var seenAt: String?

    public var id: Int { userId }

    public init(fields f: inout Fields) throws(BodyError) {
        userId = try f.int("user_id")
        name = try f.string("name")
        email = try f.string("email")
        role = try f.string("role")
        addedAt = try f.string("added_at")
        seenAt = try f.optionalString("seen_at")
    }
}

/// One item in a pack.
public struct PackItemDto: ServerBody {
    public var uuid: String
    public var kind: String
    public var name: String
    /// Bumped by every operation applied to it.
    public var revision: Int
    /// The event that last changed it.
    public var seq: Int
    public var createdBy: PackPerson?
    public var updatedBy: PackPerson?
    public var createdAt: String
    public var updatedAt: String
    /// Where a copy from someone's library came from; nil for an item made in the pack.
    public var source: PackItemSource?
    /// The library's JSON (a diagram, `{version, routes}`, or a list of points), present wherever the item is returned whole.
    public var data: JSONTree?

    public init(fields f: inout Fields) throws(BodyError) {
        uuid = try f.string("uuid")
        kind = try f.string("kind")
        name = try f.string("name")
        revision = try f.int("revision")
        seq = try f.int("seq")
        createdBy = try f.optionalBody("created_by")
        updatedBy = try f.optionalBody("updated_by")
        createdAt = try f.string("created_at")
        updatedAt = try f.string("updated_at")
        source = try f.optionalBody("source")
        data = f.tree("data")
    }
}

/// Where a copied item came from. How far the original and the copy have moved apart is told only to whoever copied it in, since the
/// original is their private record.
public struct PackItemSource: ServerBody, Equatable {
    public var kind: String
    /// The original's `client_uuid`; nil only for a copy made before copies named their original.
    public var uuid: String?
    public var revision: Int
    /// `same`, `changed` or `deleted`.
    public var original: String?
    public var originalUpdatedAt: String?
    /// While the original is `changed`: the edits made in the pack that updating from it would replace.
    public var packChanges: Int?
    public var lastPackChange: PackChange?

    public init(fields f: inout Fields) throws(BodyError) {
        kind = try f.string("kind")
        uuid = try f.optionalString("uuid")
        revision = try f.int("revision")
        original = try f.optionalString("original")
        originalUpdatedAt = try f.optionalString("original_updated_at")
        packChanges = try f.optionalInt("pack_changes")
        lastPackChange = try f.optionalBody("last_pack_change")
    }
}

public struct PackChange: ServerBody, Equatable {
    public var actor: PackPerson
    public var summary: String
    public var createdAt: String

    public init(fields f: inout Fields) throws(BodyError) {
        actor = try f.body("actor")
        summary = try f.string("summary")
        createdAt = try f.string("created_at")
    }
}

/// One line of a pack's log.
public struct PackEvent: ServerBody, Identifiable {
    public var seq: Int
    public var type: String
    public var item: String?
    public var actor: PackPerson
    /// The History panel's sentence.
    public var summary: String
    /// `applied` or `skipped`.
    public var status: String
    /// Why it was skipped (contracts/fixtures/packs/ops.json).
    public var reason: String?
    public var clientOpId: String?
    /// The operation as applied. A `null` in it means something (`value`, `after`), so it is kept as sent.
    public var op: JSONObject
    public var createdAt: String

    public var id: Int { seq }

    public init(fields f: inout Fields) throws(BodyError) {
        seq = try f.int("seq")
        type = try f.string("type")
        item = try f.optionalString("item")
        actor = try f.body("actor")
        summary = try f.string("summary")
        status = try f.string("status")
        reason = try f.optionalString("reason")
        clientOpId = try f.optionalString("client_op_id")
        op = try f.object("op")
        createdAt = try f.string("created_at")
    }
}

/// How one operation sent went: applied, or skipped and why.
public struct PackOpResult: ServerBody, Equatable {
    public var clientOpId: String
    public var seq: Int
    public var status: String
    public var reason: String?

    public init(fields f: inout Fields) throws(BodyError) {
        clientOpId = try f.string("client_op_id")
        seq = try f.int("seq")
        status = try f.string("status")
        reason = try f.optionalString("reason")
    }
}

/// The answer to a batch of operations: one result per operation, in order, and the events after `base_seq` when one was sent.
public struct PackOpsResult: ServerBody {
    public var headSeq: Int
    public var results: [PackOpResult]
    public var events: [PackEvent]
    public var hasMore: Bool

    public init(fields f: inout Fields) throws(BodyError) {
        headSeq = try f.int("head_seq")
        results = try f.bodies("results")
        events = try f.bodies("events")
        hasMore = try f.bool("has_more")
    }
}

/// A page of the log, oldest first. Send `cursor` back as `since` for the next.
public struct PackEventPage: ServerBody {
    public var events: [PackEvent]
    public var cursor: Int
    public var hasMore: Bool
    public var headSeq: Int

    public init(fields f: inout Fields) throws(BodyError) {
        events = try f.bodies("events")
        cursor = try f.int("cursor")
        hasMore = try f.bool("has_more")
        headSeq = try f.int("head_seq")
    }
}

/// How far the caller has looked in the pack. It never goes back.
public struct PackSeen: ServerBody, Equatable {
    public var seenSeq: Int
    public var seenAt: String

    public init(fields f: inout Fields) throws(BodyError) {
        seenSeq = try f.int("seen_seq")
        seenAt = try f.string("seen_at")
    }
}

/// An item after copying it in or updating it from its original, with the event that did it (nil for a copy asked for again).
public struct PackItemReply: ServerBody {
    public var item: PackItemDto
    public var event: PackEvent?
    public var headSeq: Int

    public init(fields f: inout Fields) throws(BodyError) {
        item = try f.body("item")
        event = try f.optionalBody("event")
        headSeq = try f.int("head_seq")
    }
}

/// A pack item saved to the caller's own library: a new record, which syncs like any other.
public struct LibraryCopy: ServerBody, Equatable {
    public var kind: String
    public var id: Int
    public var clientUuid: String
    public var name: String
    public var revision: Int

    public init(fields f: inout Fields) throws(BodyError) {
        kind = try f.string("kind")
        id = try f.int("id")
        clientUuid = try f.string("client_uuid")
        name = try f.string("name")
        revision = try f.int("revision")
    }
}

/// An invitation to a pack (role `editor` or `viewer`) or to a team (`member` or `admin`). `email` is nil for a team's single-use link.
public struct Invite: ServerBody, Equatable, Identifiable {
    public struct Pack: ServerBody, Equatable {
        public var uuid: String
        public var name: String
        public init(fields f: inout Fields) throws(BodyError) {
            uuid = try f.string("uuid")
            name = try f.string("name")
        }
    }

    public struct Team: ServerBody, Equatable {
        public var id: Int
        public var name: String
        public init(fields f: inout Fields) throws(BodyError) {
            id = try f.int("id")
            name = try f.string("name")
        }
    }

    public var id: Int
    public var email: String?
    public var role: String
    /// `pending`, `accepted`, `declined`, `revoked` or `expired`.
    public var status: String
    public var invitedBy: PackPerson?
    public var expiresAt: String
    public var createdAt: String
    public var pack: Pack?
    public var team: Team?

    public init(fields f: inout Fields) throws(BodyError) {
        id = try f.int("id")
        email = try f.optionalString("email")
        role = try f.string("role")
        status = try f.string("status")
        invitedBy = try f.optionalBody("invited_by")
        expiresAt = try f.string("expires_at")
        createdAt = try f.string("created_at")
        pack = try f.optionalBody("pack")
        team = try f.optionalBody("team")
    }
}

/// An invitation made or sent again. `emailSent` is there for an emailed one; `token` is a team link's, shown this once and never again.
public struct InviteReply: ServerBody {
    public var invite: Invite
    public var emailSent: Bool?
    public var token: String?

    public init(fields f: inout Fields) throws(BodyError) {
        invite = try f.body("invite")
        emailSent = try f.optionalBool("email_sent")
        token = try f.optionalString("token")
    }
}

/// What accepting an invitation joined: a pack or a team.
public struct InviteAccepted: ServerBody, Equatable {
    public var invite: Invite
    public var pack: PackSummary?
    public var team: TeamSummary?

    public init(fields f: inout Fields) throws(BodyError) {
        invite = try f.body("invite")
        pack = try f.optionalBody("pack")
        team = try f.optionalBody("team")
    }
}

/// A team the caller is in. `role` is theirs: `owner`, `admin` or `member`.
public struct TeamSummary: ServerBody, Equatable, Identifiable {
    public var id: Int
    public var name: String
    public var role: String
    public var memberCount: Int
    public var createdAt: String

    public init(fields f: inout Fields) throws(BodyError) {
        id = try f.int("id")
        name = try f.string("name")
        role = try f.string("role")
        memberCount = try f.int("member_count")
        createdAt = try f.string("created_at")
    }
}

public struct Team: ServerBody, Equatable, Identifiable {
    public var summary: TeamSummary
    public var members: [TeamMember]
    public var id: Int { summary.id }

    public init(fields f: inout Fields) throws(BodyError) {
        summary = try TeamSummary(fields: &f)
        members = try f.bodies("members")
    }
}

public struct TeamMember: ServerBody, Equatable, Identifiable {
    public var userId: Int
    public var name: String
    public var email: String
    public var role: String
    public var joinedAt: String
    public var id: Int { userId }

    public init(fields f: inout Fields) throws(BodyError) {
        userId = try f.int("user_id")
        name = try f.string("name")
        email = try f.string("email")
        role = try f.string("role")
        joinedAt = try f.string("joined_at")
    }
}

/// A teammate found by name or sign-in address. There is no open directory: nobody else is ever found.
public struct UserBrief: ServerBody, Equatable, Hashable, Identifiable {
    public var id: Int
    public var name: String
    public var email: String

    public init(fields f: inout Fields) throws(BodyError) {
        id = try f.int("id")
        name = try f.string("name")
        email = try f.string("email")
    }
}

/// A deletion or removal that was done (`deleted`, `removed`).
public struct StatusReply: ServerBody, Equatable {
    public var status: String
    public init(fields f: inout Fields) throws(BodyError) { status = try f.string("status") }
}

/// What the live service asks before it opens a socket. An app has no need of it; the type keeps its recording honest.
struct PackAccess: ServerBody {
    var role: String
    var status: String
    var headSeq: Int
    var user: PackPerson

    init(fields f: inout Fields) throws(BodyError) {
        role = try f.string("role")
        status = try f.string("status")
        headSeq = try f.int("head_seq")
        user = try f.body("user")
    }
}

/// One of the one-field answers (`{packs: [...]}`), and an item's.
struct PacksBody: ServerBody {
    var packs: [PackSummary]
    init(fields f: inout Fields) throws(BodyError) { packs = try f.bodies("packs") }
}
struct TeamsBody: ServerBody {
    var teams: [TeamSummary]
    init(fields f: inout Fields) throws(BodyError) { teams = try f.bodies("teams") }
}
struct InvitesBody: ServerBody {
    var invites: [Invite]
    init(fields f: inout Fields) throws(BodyError) { invites = try f.bodies("invites") }
}
struct UsersBody: ServerBody {
    var users: [UserBrief]
    init(fields f: inout Fields) throws(BodyError) { users = try f.bodies("users") }
}
struct MemberBody: ServerBody {
    var member: PackMember
    init(fields f: inout Fields) throws(BodyError) { member = try f.body("member") }
}
struct InviteBody: ServerBody {
    var invite: Invite
    init(fields f: inout Fields) throws(BodyError) { invite = try f.body("invite") }
}
struct ItemBody: ServerBody {
    var item: PackItemDto
    var headSeq: Int
    init(fields f: inout Fields) throws(BodyError) {
        item = try f.body("item")
        headSeq = try f.int("head_seq")
    }
}
