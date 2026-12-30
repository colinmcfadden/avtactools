import CoreJS
import CoreMissionPacks
import CoreModel
import CoreNetwork
import Foundation

/// An in-memory mission-pack server with the real one's rules (`backend/routes/pack_routes.py`: `get_pack`, `list_events`,
/// `apply_ops`), for trying the client against failures the real one will not produce on demand (Android's `FakePackServer`): an answer
/// lost after the server applied the batch, a refusal, a pack finished or a person removed while edits were on their way.
///
/// Its operation stream checks a batch as the server does and in the same order, answers an operation it has already logged from the log,
/// applies the rest with `PackOps` as `pack_ops.py` does, rolls the whole batch back with a 413 when an item grows past `maxItemBytes`,
/// and pages the log at `pageSize`. Refusals are the errors CoreNetwork raises, with the body the server writes.
@MainActor
public final class FakePackServer: PackApi {
    /// Which call, for `failNext` and `onCall`.
    public enum Call: Sendable { case pack, events, ops }

    private struct Item {
        var kind: String
        var name: String
        var data: JSONTree
        var deleted = false
        var revision = 0
        var seq = 0
        let createdBy: Int
        var updatedBy: Int
        let createdAt: String
        var updatedAt: String
    }

    private final class Stored {
        let uuid: String
        let name: String
        let owner: Int
        let createdAt: String
        var status = "active"
        var finishedAt: String?
        var finishedBy: Int?
        var deleted = false
        var members: [(user: Int, role: String)] = []
        var items = OrderedMap<Item>()
        var events: [JSONObject] = []
        var headSeq = 0
        var updatedAt: String

        init(_ uuid: String, _ name: String, _ owner: Int, _ at: String) {
            self.uuid = uuid
            self.name = name
            self.owner = owner
            createdAt = at
            updatedAt = at
        }

        func role(_ user: Int) -> String? { members.first { $0.user == user }?.role }
    }

    private var names: [Int: String] = [:]
    private var featureOff: Set<Int> = []
    private var packs: [String: Stored] = [:]
    private var failures: [Call: [any Error]] = [:]
    private var clock = 0
    private var othersOps = 0

    /// Where the pack's live stream is said to be, when there is one.
    public let liveUrl: String?
    /// The account the device is signed in as; a call made for anyone else is refused before it is sent. Nil: whoever asks.
    public var signedIn: Int?
    /// Nobody is signed in on the device: every call ends the session.
    public var signedOut = false
    /// No connection: every call fails before it leaves the device.
    public var offline = false
    /// Apply the next N batches, then lose the answer: the server took them and the device never heard.
    public var loseAnswers = 0
    /// The most events one page of the log, or one answer, carries (the server's MAX_PAGE).
    public var pageSize = 500
    /// The largest an item may grow to, as compact JSON (the server's 5 MB).
    public var maxItemBytes = 5 * 1024 * 1024
    /// Pass every event to the open streams that have been welcomed, as the live service does.
    public var announces = true
    /// Runs when a call reaches the server, before it is answered: to hold a call in flight, or change things meanwhile.
    public var onCall: (@MainActor (Call) async -> Void)?
    /// Runs once the server has done what a call asks, before it answers.
    public var onAnswer: (@MainActor (Call) async throws -> Void)?
    /// Every call that reached the server: `pack p-1`, `events p-1 since=3 background`, `ops p-1 base=3 [op-1]`.
    public var calls: [String] = []
    /// Every call made, those refused on the device included.
    public var attempts: [String] = []
    /// Every batch that reached the server, as it was sent.
    public var batches: [JSONObject] = []
    /// Every live stream opened, in order.
    public var sockets: [FakeLive] = []

    public init(liveUrl: String? = nil) { self.liveUrl = liveUrl }

    // MARK: - Setting the scene

    public func person(_ id: Int, _ name: String, missionPacks: Bool = true) {
        names[id] = name
        setFeature(id, missionPacks)
    }

    /// Mission Packs turned on or off for `id`, as an admin does: off, every pack call is refused with 403 `feature_disabled`.
    public func setFeature(_ id: Int, _ on: Bool) { if on { featureOff.remove(id) } else { featureOff.insert(id) } }

    /// A new pack owned by `owner`, with `members` beside them, logged as the server logs it.
    public func createPack(_ uuid: String, _ name: String, owner: Int, members: [(Int, String)] = []) {
        let pack = Stored(uuid, name, owner, now())
        packs[uuid] = pack
        pack.members.append((owner, "owner"))
        append(
            pack, owner, obj(("type", .string("pack.create")), ("name", .string(name)), ("team_id", .null)),
            "\(who(owner)) created the pack.")
        for (user, role) in members { addMember(uuid, user, role, by: owner) }
    }

    /// `ops` made by `actor` from another device, as their client sends them: refused as the server would refuse them.
    @discardableResult
    public func elsewhere(_ pack: String, _ actor: Int, _ ops: [JSONObject]) throws -> JSONObject {
        let sent = ops.map { op in
            othersOps += 1
            return op.setting("client_op_id", .string("u\(actor)-op-\(othersOps)"))
        }
        return try apply(visible(pack, actor), actor, sent, baseSeq: nil)
    }

    public func finish(_ pack: String, by: Int) {
        let pack = packs[pack]!
        pack.status = "finished"
        let event = append(pack, by, obj(("type", .string("pack.finish"))), "\(who(by)) finished the pack.")
        pack.finishedAt = event["created_at"]?.stringValue
        pack.finishedBy = by
        announce(pack, [event])
    }

    public func reopen(_ pack: String, by: Int) {
        let pack = packs[pack]!
        pack.status = "active"
        pack.finishedAt = nil
        pack.finishedBy = nil
        announce(pack, [append(pack, by, obj(("type", .string("pack.reopen"))), "\(who(by)) reopened the pack.")])
    }

    private func member(_ type: String, _ user: Int, _ role: String?) -> JSONObject {
        obj(("type", .string(type)), ("user_id", whole(user)), ("name", .string(who(user)))).withRole(role)
    }

    public func addMember(_ pack: String, _ user: Int, _ role: String, by: Int) {
        let pack = packs[pack]!
        pack.members.append((user, role))
        announce(pack, [append(pack, by, member("member.add", user, role), "\(who(by)) added \(who(user)).")])
    }

    public func setRole(_ pack: String, _ user: Int, _ role: String, by: Int) {
        let pack = packs[pack]!
        if let at = pack.members.firstIndex(where: { $0.user == user }) { pack.members[at].role = role }
        announce(pack, [append(pack, by, member("member.role", user, role), "\(who(by)) made \(who(user)) \(role).")])
    }

    /// `user` taken out of the pack; the live service then closes their streams with 4404.
    public func remove(_ uuid: String, _ user: Int, by: Int) {
        let pack = packs[uuid]!
        pack.members.removeAll { $0.user == user }
        announce(pack, [append(pack, by, member("member.remove", user, nil), "\(who(by)) removed \(who(user)).")])
        for socket in sockets where socket.pack == uuid && socket.user == user { socket.drop(4404) }
    }

    /// The pack deleted: a 404 for everyone, and its streams closed with 4410.
    public func deletePack(_ uuid: String) {
        packs[uuid]!.deleted = true
        for socket in sockets where socket.pack == uuid { socket.drop(4410) }
    }

    /// The next call of `call` fails with `error` once it has reached the server, before the server does anything.
    public func failNext(_ call: Call, _ error: any Error) { failures[call, default: []].append(error) }

    /// A refusal as CoreNetwork raises it: `status`, `code` and the server's body, with `extra` beside them.
    public func refusal(_ status: Int, _ code: String, _ extra: [(String, JSONTree)] = []) -> ApiError {
        ApiError(
            status: status, code: code, message: "Refused (\(code)).",
            body: JSONObject([("error", .string("Refused (\(code)).")), ("code", .string(code))] + extra))
    }

    // MARK: - Looking at it

    public func headSeq(_ pack: String) -> Int { packs[pack]!.headSeq }
    /// The pack's log, oldest first, as `GET …/events` gives it.
    public func log(_ pack: String) -> [JSONObject] { packs[pack]!.events }
    /// An item's data as the server holds it; nil if it has none or it was deleted.
    public func data(_ pack: String, _ item: String) -> JSONTree? { packs[pack]!.items[item].flatMap { $0.deleted ? nil : $0.data } }
    public func name(_ pack: String, _ item: String) -> String? { packs[pack]!.items[item].flatMap { $0.deleted ? nil : $0.name } }

    // MARK: - The routes

    public func getPack(_ uuid: String, asUser: Int) async throws -> JSONObject {
        try await reach(.pack, asUser, "pack \(uuid)")
        let answer = body(try visible(uuid, asUser), asUser)
        try await onAnswer?(.pack)
        return answer
    }

    public func events(_ uuid: String, since: Int, limit: Int, background: Bool, asUser: Int) async throws -> JSONObject {
        try await reach(.events, asUser, "events \(uuid) since=\(since)" + (background ? " background" : ""))
        let pack = try visible(uuid, asUser)
        if since < 0 || limit < 1 { throw refusal(400, "invalid_cursor") }
        let cap = min(limit, pageSize)
        let after = pack.events.filter { seq($0) > since }
        let page = Array(after.prefix(cap))
        let answer = obj(
            ("events", list(page)), ("cursor", whole(page.last.map(seq) ?? since)), ("has_more", .bool(after.count > cap)),
            ("head_seq", whole(pack.headSeq)))
        try await onAnswer?(.events)
        return answer
    }

    public func sendOps(_ uuid: String, _ batch: JSONObject, asUser: Int) async throws -> JSONObject {
        let ids = batch["ops"]?.arrayValue?.map { $0["client_op_id"]?.stringValue ?? "?" } ?? []
        let base = batch["base_seq"]?.numberValue.map { Int($0.value) }
        try await reach(.ops, asUser, "ops \(uuid) base=\(base.map(String.init) ?? "none") [\(ids.joined(separator: ", "))]", batch)
        guard let ops = batch["ops"]?.arrayValue, (1...200).contains(ops.count), base.map({ $0 >= 0 }) ?? true else {
            throw refusal(400, "invalid_batch")
        }
        var seen: Set<String> = []
        for (index, op) in ops.enumerated() {
            func malformed(_ reason: String) -> ApiError {
                refusal(400, "invalid_op", [("index", whole(index)), ("reason", .string(reason))])
            }
            guard let fields = op.objectValue else { throw malformed("bad_op") }
            guard let id = fields["client_op_id"]?.stringValue, (1...64).contains(id.utf8.count),
                id.utf8.allSatisfy({ (0x21...0x7E).contains($0) }),
                seen.insert(id).inserted
            else { throw malformed("bad_client_op_id") }
            guard let type = fields["type"]?.stringValue, PackOps.clientOpTypes.contains(type) else { throw malformed("unknown_type") }
            if let invalid = PackOps.validate(op) { throw malformed(invalid) }
            // The server makes a document and a map layer, from a file it checked.
            if type == "item.create", ["document", "maplayer"].contains(fields["kind"]?.stringValue) { throw malformed("bad_kind") }
            if let summary = fields["summary"], summary.stringValue == nil { throw malformed("bad_summary") }
        }
        let answer = try apply(visible(uuid, asUser), asUser, ops.compactMap(\.objectValue), baseSeq: base)
        try await onAnswer?(.ops)
        if loseAnswers > 0 {
            loseAnswers -= 1
            throw ApiError.network("connection reset", requestMayHaveBeenSent: true)
        }
        return answer
    }

    public func openLive(_ liveUrl: String, _ uuid: String, asUser: Int) async -> (any PackLiveConnection)? {
        if signedOut || signedIn.map({ $0 != asUser }) ?? false { return nil }
        let socket = FakeLive(pack: uuid, url: liveUrl, user: asUser)
        sockets.append(socket)
        // What the service does before its welcome: it asks the API whether this person may see the pack.
        let pack = packs[uuid]
        if offline {
            socket.drop(1006)
        } else if featureOff.contains(asUser) {
            socket.drop(4403)
        } else if pack == nil || pack?.deleted == true || pack?.role(asUser) == nil {
            socket.drop(4404)
        }
        return socket
    }

    // MARK: - How it is done

    private func reach(_ call: Call, _ asUser: Int, _ line: String, _ batch: JSONObject? = nil) async throws {
        attempts.append(line)
        // Refused on the device, before anything is sent.
        if offline { throw ApiError.network("offline", requestMayHaveBeenSent: false) }
        if signedOut { throw ApiError.sessionEnded(.sessionEnded, code: nil, message: "Signed out.") }
        if let signedIn, signedIn != asUser {
            throw ApiError(.otherAccount, status: 0, code: "other_account", message: "Signed in as someone else.")
        }
        calls.append(line)
        if let batch { batches.append(batch) }
        await onCall?(call)
        if failures[call]?.isEmpty == false { throw failures[call]!.removeFirst() }
        if featureOff.contains(asUser) { throw refusal(403, "feature_disabled") }
    }

    private func visible(_ uuid: String, _ asUser: Int) throws -> Stored {
        guard let pack = packs[uuid], !pack.deleted, pack.role(asUser) != nil else { throw refusal(404, "pack_not_found") }
        return pack
    }

    // pack_routes._only_briefs: every operation is on a brief item, one stored as a brief (deleted items too) or one an earlier
    // item.create of the batch makes as a brief.
    private func onlyBriefs(_ pack: Stored, _ ops: [JSONObject]) -> Bool {
        var kinds = Dictionary(uniqueKeysWithValues: pack.items.entries.map { ($0.key, $0.value.kind) })
        return ops.allSatisfy { op in
            guard let item = op["item"]?.stringValue else { return false }
            if kinds[item] == nil, op["type"]?.stringValue == "item.create" { kinds[item] = op["kind"]?.stringValue }
            return kinds[item] == "brief"
        }
    }

    // pack_routes.apply_ops, under the pack's lock.
    private func apply(_ pack: Stored, _ actor: Int, _ ops: [JSONObject], baseSeq: Int?) throws -> JSONObject {
        let ids = Set(ops.compactMap { $0["client_op_id"]?.stringValue })
        let done = pack.events.filter { $0["client_op_id"]?.stringValue.map(ids.contains) ?? false }
        let taken: [(String, JSONTree)] = [("taken", list(done.filter { actorOf($0) == actor }.map(result)))]
        // A document's content is the files the server checked: a client renames and removes one, never edits what it names.
        for (index, op) in ops.enumerated() {
            let kind = op["item"]?.stringValue.flatMap { pack.items[$0]?.kind }
            if ["document", "maplayer"].contains(kind), !["item.rename", "item.delete"].contains(op["type"]?.stringValue) {
                throw refusal(400, "invalid_op", [("index", whole(index)), ("reason", .string("bad_kind"))])
            }
        }
        let briefs = onlyBriefs(pack, ops)
        if !["owner", "editor"].contains(pack.role(actor)), !briefs { throw refusal(403, "pack_read_only", taken) }
        if pack.status == "finished", !briefs {
            throw refusal(
                423, "pack_finished",
                [
                    ("finished_at", pack.finishedAt.map(JSONTree.string) ?? .null),
                    ("finished_by", pack.finishedBy.map { .object(person($0)) } ?? .null),
                ] + taken)
        }
        let headBefore = pack.headSeq
        let logged = pack.events.count
        var state = pack.items.mapValues { PackItemState(kind: $0.kind, name: $0.name, data: $0.data, deleted: $0.deleted) }
        var results: [JSONObject] = []
        var created: [JSONObject] = []
        var applied: [(item: String, count: Int, seq: Int)] = []
        for op in ops {
            if let event = done.first(where: { $0["client_op_id"] == op["client_op_id"] }) {
                results.append(result(event))
                continue
            }
            let payload = op.removing("client_op_id").removing("summary")
            let item = op["item"]?.stringValue ?? ""
            let before = state[item]?.name
            let outcome = PackOps.apply(state, .object(payload))
            let went = outcome.status == .applied
            state = outcome.items
            let said = op["summary"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)
            let event = append(
                pack, actor, payload, said.flatMap { $0.isEmpty ? nil : String($0) } ?? sentence(actor, payload, before), item: item,
                id: op["client_op_id"]?.stringValue, status: went ? "applied" : "skipped", reason: outcome.reason)
            if went {
                if let at = applied.firstIndex(where: { $0.item == item }) {
                    applied[at] = (item, applied[at].count + 1, pack.headSeq)
                } else {
                    applied.append((item, 1, pack.headSeq))
                }
            }
            results.append(result(event))
            created.append(event)
        }
        for change in applied {
            guard let after = state[change.item], !after.deleted, after.data.serialized.utf8.count > maxItemBytes else { continue }
            pack.headSeq = headBefore
            pack.events.removeLast(pack.events.count - logged)
            throw refusal(413, "item_too_large", [("item", .string(change.item))] + taken)
        }
        let at = now()
        for change in applied {
            let after = state[change.item]!
            var row =
                pack.items[change.item]
                ?? Item(
                    kind: after.kind, name: after.name, data: after.data, createdBy: actor, updatedBy: actor, createdAt: at, updatedAt: at)
            row.name = after.name
            row.data = after.data
            row.deleted = after.deleted
            row.revision += change.count
            row.seq = change.seq
            row.updatedBy = actor
            row.updatedAt = at
            pack.items[change.item] = row
        }
        pack.updatedAt = at
        announce(pack, created)
        let after = baseSeq.map { base in pack.events.filter { seq($0) > base } }
        return obj(
            ("head_seq", whole(pack.headSeq)), ("results", list(results)),
            ("events", list(after.map { Array($0.prefix(pageSize)) } ?? created)),
            ("has_more", .bool((after?.count ?? 0) > pageSize)))
    }

    @discardableResult
    private func append(
        _ pack: Stored, _ actor: Int, _ payload: JSONObject, _ summary: String, item: String? = nil, id: String? = nil,
        status: String = "applied", reason: String? = nil
    ) -> JSONObject {
        pack.headSeq += 1
        func text(_ value: String?) -> JSONTree { value.map(JSONTree.string) ?? .null }
        let event = obj(
            ("seq", whole(pack.headSeq)), ("type", payload["type"]!), ("item", text(item)), ("actor", .object(person(actor))),
            ("summary", .string(summary)), ("status", .string(status)), ("reason", text(reason)), ("client_op_id", text(id)),
            ("op", .object(payload)), ("created_at", .string(now())))
        pack.events.append(event)
        return event
    }

    private func announce(_ pack: Stored, _ events: [JSONObject]) {
        guard announces else { return }
        for socket in sockets where socket.pack == pack.uuid && socket.welcomed && socket.isOpen {
            for event in events { socket.event(seq(event), event) }
        }
    }

    // pack_support.pack_full, for the person asking.
    private func body(_ pack: Stored, _ asUser: Int) -> JSONObject {
        let items = pack.items.entries.filter { !$0.value.deleted }
        let counts = ["lz", "route", "pointset", "threatset", "document"].map { kind in (kind, whole(items.count { $0.value.kind == kind }))
        }
        return obj(
            ("uuid", .string(pack.uuid)), ("name", .string(pack.name)), ("description", .string("")), ("status", .string(pack.status)),
            ("role", .string(pack.role(asUser) ?? "")), ("owner", .object(person(pack.owner))), ("team", .null),
            ("head_seq", whole(pack.headSeq)), ("seen_seq", whole(0)), ("member_count", whole(pack.members.count)),
            ("audience_count", whole(pack.members.count)), ("item_count", whole(items.count { $0.value.kind != "brief" })),
            ("item_counts", .object(JSONObject(counts))), ("finished_at", pack.finishedAt.map(JSONTree.string) ?? .null),
            ("finished_by", pack.finishedBy.map { .object(person($0)) } ?? .null), ("created_at", .string(pack.createdAt)),
            ("updated_at", .string(pack.updatedAt)),
            (
                "members",
                list(
                    pack.members.map { member in
                        obj(
                            ("user_id", whole(member.user)), ("name", .string(who(member.user))), ("email", .string("")),
                            ("role", .string(member.role)), ("added_at", .string(pack.createdAt)), ("seen_at", .null))
                    })
            ),
            (
                "items",
                list(
                    items.map { uuid, item in
                        obj(
                            ("uuid", .string(uuid)), ("kind", .string(item.kind)), ("name", .string(item.name)),
                            ("revision", whole(item.revision)),
                            ("seq", whole(item.seq)), ("created_by", .object(person(item.createdBy))),
                            ("updated_by", .object(person(item.updatedBy))), ("created_at", .string(item.createdAt)),
                            ("updated_at", .string(item.updatedAt)), ("source", .null), ("data", item.data))
                    })
            ), ("live_url", liveUrl.map(JSONTree.string) ?? .null))
    }

    // pack_routes._default_summary: what the log says when a client sends no sentence.
    private func sentence(_ actor: Int, _ op: JSONObject, _ before: String?) -> String {
        let words = ["lz": "LZ", "route": "routes", "pointset": "points", "threatset": "threats", "brief": "brief", "document": "document"]
        let name = before ?? "an item"
        return switch op["type"]?.stringValue {
        case "item.create": "\(who(actor)) added the \(words[op["kind"]?.stringValue ?? ""] ?? "") \"\(op["name"]?.stringValue ?? "")\"."
        case "item.delete": "\(who(actor)) removed \"\(name)\"."
        case "item.rename": "\(who(actor)) renamed \"\(name)\" to \"\(op["name"]?.stringValue ?? "")\"."
        default: "\(who(actor)) edited \"\(name)\"."
        }
    }

    private func result(_ event: JSONObject) -> JSONObject {
        JSONObject(["client_op_id", "seq", "status", "reason"].map { ($0, event[$0] ?? .null) })
    }

    private func person(_ user: Int) -> JSONObject { obj(("id", whole(user)), ("name", .string(who(user)))) }
    private func who(_ user: Int) -> String { names[user] ?? "User \(user)" }
    private func actorOf(_ event: JSONObject) -> Int? { event["actor"]?["id"]?.numberValue.map { Int($0.value) } }
    private func seq(_ event: JSONObject) -> Int { event["seq"]?.numberValue.map { Int($0.value) } ?? 0 }
    private func list(_ values: [JSONObject]) -> JSONTree { .array(values.map(JSONTree.object)) }

    // A second of the pack's day for each thing that happens, so times differ and never depend on the clock.
    private func now() -> String {
        defer { clock += 1 }
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : String(n) }
        return "2026-10-05T12:\(two(clock / 60 % 60)):\(two(clock % 60))"
    }
}

extension JSONObject { fileprivate func withRole(_ role: String?) -> JSONObject { role.map { setting("role", .string($0)) } ?? self } }

func obj(_ fields: (String, JSONTree)...) -> JSONObject { JSONObject(fields) }
func whole(_ value: Int) -> JSONTree { .number(Double(value)) }

/// A pack's live stream whose service side the test plays: it says what the service would and closes it with any code (`drop`). Like the
/// real one, it ends with one `closed`, whoever ended it, and sends no presence before the welcome or over 1 KB.
@MainActor
public final class FakeLive: PackLiveConnection {
    public nonisolated let messages: AsyncStream<LiveMessage>
    private let out: AsyncStream<LiveMessage>.Continuation
    public let pack: String
    public let url: String
    public let user: Int
    public private(set) var welcomed = false
    public private(set) var isOpen = true
    /// The code the client closed it with, if it was the client.
    public private(set) var closedWith: Int?
    /// Every focus the client sent, in order.
    public private(set) var presenceSent: [JSONObject?] = []

    public init(pack: String, url: String, user: Int) {
        self.pack = pack
        self.url = url
        self.user = user
        (messages, out) = AsyncStream.makeStream()
    }

    // The client is on the main actor, as everything here is.
    @discardableResult
    public nonisolated func presence(_ focus: JSONObject?) -> Bool {
        MainActor.assumeIsolated {
            guard welcomed, isOpen, focus.map({ JSONTree.object($0).serialized.count <= 1024 }) ?? true else { return false }
            presenceSent.append(focus)
            return true
        }
    }

    public nonisolated func close(_ code: Int) {
        MainActor.assumeIsolated {
            guard isOpen else { return }
            closedWith = code
            end(LiveClosed(code))
        }
    }

    public func welcome(_ headSeq: Int) {
        welcomed = true
        say(.welcome(headSeq: headSeq))
    }

    public func event(_ seq: Int, _ event: JSONObject) { say(.event(seq: seq, event)) }
    public func head(_ seq: Int) { say(.head(seq: seq)) }
    public func resync() { say(.resync) }
    public func people(_ people: [JSONObject]) { say(.presence(people)) }

    /// The service closed it, or the connection dropped (1006).
    public func drop(_ code: Int, _ reason: String? = nil) { end(LiveClosed(code, reason)) }

    private func say(_ message: LiveMessage) { if isOpen { out.yield(message) } }

    private func end(_ closed: LiveClosed) {
        guard isOpen else { return }
        isOpen = false
        out.yield(.closed(closed))
        out.finish()
    }
}

/// A library that records what it is asked to keep, as the real keeper keeps it: once per key, and a point set with no points kept as
/// nothing. `failNext` makes the next calls fail whole, as a library that cannot be written would.
@MainActor
public final class RecordingKeeper: PackKeeper {
    public struct Record: Sendable {
        public let pack: String
        public let version: KeptVersion
        public let libraryUuid: String
    }

    public struct Failed: Error {}

    /// Every call, in order: the pack and the versions asked for.
    public private(set) var calls: [(pack: String, versions: [KeptVersion])] = []
    public var failNext = 0
    /// What is in the library, one record per key, in the order they were first kept.
    public private(set) var records: [Record] = []

    public init() {}

    public func keep(_ pack: String, _ versions: [KeptVersion]) throws -> [KeptOutcome] {
        calls.append((pack, versions))
        if failNext > 0 {
            failNext -= 1
            throw Failed()
        }
        return versions.map { version in
            if version.kind == "pointset", version.data.arrayValue?.isEmpty ?? true {
                return .nothingToKeep(key: version.key, reason: "empty_point_set")
            }
            let record: Record
            if let known = records.first(where: { $0.version.key == version.key }) {
                record = known
            } else {
                record = Record(pack: pack, version: version, libraryUuid: "kept-\(records.count + 1)")
                records.append(record)
            }
            return .saved(.init(key: version.key, kind: version.kind, libraryUuid: record.libraryUuid, name: record.version.name))
        }
    }
}
