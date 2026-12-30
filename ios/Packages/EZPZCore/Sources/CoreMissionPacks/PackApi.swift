import CoreJS
import CoreNetwork

/// What the pack client asks the server, and nothing else: the pack whole, a page of its log, a batch of edits, and the live stream.
/// The answers are the server's JSON as it wrote it. A refusal is an `ApiError`, which `PackFailure` reads.
///
/// Every call names the account it is made for (`asUser`): under anyone else's session it is refused before anything is sent, so edits
/// queued on this device never go up as someone else.
public protocol PackApi: Sendable {
    /// `GET /api/packs/<uuid>`: the pack's items as of its `head_seq`, its members and its `live_url`.
    func getPack(_ uuid: String, asUser: Int) async throws -> JSONObject
    /// `GET …/events?since=&limit=`: `{events, cursor, has_more, head_seq}`. A fetch nobody is waiting on passes `background`.
    func events(_ uuid: String, since: Int, limit: Int, background: Bool, asUser: Int) async throws -> JSONObject
    /// `POST …/ops` with `{ops, base_seq}`: `{head_seq, results, events, has_more}`.
    func sendOps(_ uuid: String, _ batch: JSONObject, asUser: Int) async throws -> JSONObject
    /// The pack's live stream; nil when it cannot be opened for `asUser`.
    func openLive(_ liveUrl: String, _ uuid: String, asUser: Int) async -> (any PackLiveConnection)?
}

/// `PackApi` over the app's `ApiClient`.
public struct ApiPackApi: PackApi {
    private let client: ApiClient

    public init(_ client: ApiClient) { self.client = client }

    public func getPack(_ uuid: String, asUser: Int) async throws -> JSONObject { try await client.packDocument(uuid, asUser: asUser) }

    public func events(_ uuid: String, since: Int, limit: Int, background: Bool, asUser: Int) async throws -> JSONObject {
        try await client.packEventsDocument(uuid, since: since, limit: limit, background: background, asUser: asUser)
    }

    public func sendOps(_ uuid: String, _ batch: JSONObject, asUser: Int) async throws -> JSONObject {
        try await client.sendPackOps(uuid, batch: batch, asUser: asUser)
    }

    public func openLive(_ liveUrl: String, _ uuid: String, asUser: Int) async -> (any PackLiveConnection)? {
        await client.openPackLive(liveUrl, pack: uuid, asUser: asUser)
    }
}

/// Saves a person's own version of pack items to their library, as new records: what is kept of edits a pack would not take. Nothing a
/// person made is lost silently: once their pack is not open, such edits are kept here without asking (owner decision, 2026-10-08).
public protocol PackKeeper: Sendable {
    /// Saves each of `versions` (from `pack`) to the library, and says what became of each by its key. Keeping one again under the same
    /// key changes nothing and answers as the first time. A version left out of the answer is not kept and is offered again later; a
    /// failure that keeps nothing throws.
    func keep(_ pack: String, _ versions: [KeptVersion]) async throws -> [KeptOutcome]
}

/// One item's version to keep. `key` names it for good (`pack:item:first dropped client_op_id`), so keeping it twice makes one record.
/// `name` is already the kept name; `data` is the item's data as the pack holds that kind.
public struct KeptVersion: Sendable {
    public var key: String
    public var kind: String
    public var name: String
    public var data: JSONTree
    /// Kept as it is, as the server's own save to the library keeps a pack's item (a copy saved on purpose); else in the library's form
    /// for its kind (`PackActions.libraryData`), as the web keeps what a pack refused.
    public var asIs: Bool

    public init(key: String, kind: String, name: String, data: JSONTree, asIs: Bool = false) {
        self.key = key
        self.kind = kind
        self.name = name
        self.data = data
        self.asIs = asIs
    }
}

/// What became of a `KeptVersion`.
public enum KeptOutcome: Sendable, Equatable {
    public struct Saved: Sendable, Equatable {
        public var key: String
        public var kind: String
        public var libraryUuid: String
        public var name: String

        public init(key: String, kind: String, libraryUuid: String, name: String) {
            self.key = key
            self.kind = kind
            self.libraryUuid = libraryUuid
            self.name = name
        }
    }

    case saved(Saved)
    /// Nothing to save (`reason`: `empty_point_set`, a set with no points, which the library cannot hold).
    case nothingToKeep(key: String, reason: String)

    public var key: String {
        switch self {
        case .saved(let saved): saved.key
        case .nothingToKeep(let key, _): key
        }
    }
}

/// Where the device keeps every mission pack this account has open or owes edits to, so a pack can be read and edited with no signal and
/// nothing made here is lost when the system ends the app. GRDB's in the app (CoreDatabase), `InMemoryPackStore` in tests.
///
/// Every session is stored for one account (`write`'s `me`), and is never read back for another: one person's queued edits must never be
/// sent as someone else's.
public protocol PackStore: Sendable {
    /// The session last written for `pack`, as it was written: a batch that was out is still sent, edits the server took are still acked,
    /// what the pack refused is still dropped, in its order. A store that keeps the view out of its rows gives it back as
    /// `PackSessions.withView` works it out, and does nothing else to the session. Nil when there is none, or it is another account's.
    func load(_ pack: String, me: Int) async throws -> PackSession?
    /// Stores `after`, which the client made from `before` (nil: a fresh copy of the pack, which replaces whatever is stored for it,
    /// another account's included), in one transaction, as `me`'s. A session keeps the instance of everything that did not change, so a
    /// store need only rewrite what is not the same instance as in `before`.
    func write(_ before: PackSession?, _ after: PackSession, me: Int) async throws
    /// Forgets `pack` entirely, its own fields included.
    func forget(_ pack: String) async throws
    /// The packs with edits of `me`'s not yet sent, or sent with no answer yet: what a drain has to deliver.
    func owed(_ me: Int) async throws -> [String]
    /// The packs holding edits of `me`'s that the pack refused and that have not been kept or let go.
    func withDropped(_ me: Int) async throws -> [String]
    /// How many of `me`'s edits have not reached a pack (queued or sent) or were refused and are not kept yet.
    func unsentCount(_ me: Int) async throws -> Int
    /// Notes that `pack` was opened at `at` (milliseconds), which `prune` keeps the latest of.
    func touch(_ pack: String, at: Int) async throws
    /// Forgets `me`'s packs beyond the `keep` most recently opened that have no edit of any kind left in them.
    func prune(_ me: Int, keep: Int) async throws
    /// This person's own fields for an item of a pack, which are never sent; nil if none.
    func own(_ pack: String, item: String) async throws -> JSONObject?
    func putOwn(_ pack: String, item: String, _ own: JSONObject) async throws
}

/// A `PackStore` in memory, for tests.
@MainActor
public final class InMemoryPackStore: PackStore {
    private struct Stored {
        var me: Int
        var session: PackSession
        var openedAt: Int
    }

    private var packs: [(uuid: String, stored: Stored)] = []
    private var owns: [String: [String: JSONObject]] = [:]
    /// How many times anything was written: a test of what is durable when looks at it.
    public private(set) var writes = 0
    /// Set by a test to make the next writes fail, as a full disk does.
    public var failing = false

    public struct Full: Error {}

    public init() {}

    private func index(_ pack: String) -> Int? { packs.firstIndex { $0.uuid == pack } }

    public func load(_ pack: String, me: Int) -> PackSession? {
        index(pack).map { packs[$0].stored }.flatMap { $0.me == me ? $0.session : nil }
    }

    public func write(_: PackSession?, _ after: PackSession, me: Int) throws {
        if failing { throw Full() }
        guard let uuid = after.uuid else { throw PackSessions.Unreadable() }
        if let at = index(uuid) {
            packs[at].stored.me = me
            packs[at].stored.session = after
        } else {
            packs.append((uuid, Stored(me: me, session: after, openedAt: 0)))
        }
        writes += 1
    }

    public func forget(_ pack: String) {
        packs.removeAll { $0.uuid == pack }
        owns[pack] = nil
    }

    private func mine(_ me: Int, _ keep: (PackSession) -> Bool) -> [String] {
        packs.filter { $0.stored.me == me && keep($0.stored.session) }.map(\.uuid)
    }

    public func owed(_ me: Int) -> [String] { mine(me) { $0.hasUntaken } }

    public func withDropped(_ me: Int) -> [String] { mine(me) { !$0.dropped.isEmpty } }

    public func unsentCount(_ me: Int) -> Int {
        packs.filter { $0.stored.me == me }.reduce(0) { sum, pack in
            sum + pack.stored.session.pending.count { $0.state != .acked } + pack.stored.session.dropped.count
        }
    }

    public func touch(_ pack: String, at: Int) { if let index = index(pack) { packs[index].stored.openedAt = at } }

    public func prune(_ me: Int, keep: Int) {
        let sorted = packs.filter { $0.stored.me == me }.sorted { $0.stored.openedAt > $1.stored.openedAt }
        for pack in sorted.dropFirst(keep) where pack.stored.session.pending.isEmpty && pack.stored.session.dropped.isEmpty {
            forget(pack.uuid)
        }
    }

    public func own(_ pack: String, item: String) -> JSONObject? { owns[pack]?[item] }

    public func putOwn(_ pack: String, item: String, _ own: JSONObject) { owns[pack, default: [:]][item] = own }
}
