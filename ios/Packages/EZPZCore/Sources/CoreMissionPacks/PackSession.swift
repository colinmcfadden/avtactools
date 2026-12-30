import CoreJS
import CoreModel
import Foundation

/// Where an edit made here stands: waiting, in the batch out, or taken by the server with its event not seen yet.
public enum PendingState: String, Sendable { case queued, sent, acked }

/// An edit made here that the server has not confirmed. `op` carries the `client_op_id` it is sent under. `seq` is only an acked one's:
/// the event number its result named, nil if it named none.
public struct PendingOp: Sendable {
    public var op: JSONObject
    public var state: PendingState
    public var seq: Int?

    public init(op: JSONObject, state: PendingState, seq: Int? = nil) {
        self.op = op
        self.state = state
        self.seq = seq
    }

    /// The name it is sent under.
    public var id: String? { op.text("client_op_id") }
}

/// An edit the pack will never take, and why (`pack_finished`, `read_only`, `gone`, or what a refused batch was named).
public struct DroppedOp: Sendable {
    public var op: JSONObject
    public var reason: String

    public init(op: JSONObject, reason: String) {
        self.op = op
        self.reason = reason
    }

    public var id: String? { op.text("client_op_id") }
}

/// One open mission pack as this device holds it: the web's session (packSession.js; docs/MISSION_PACKS.md §5). What the server has
/// confirmed (`confirmed`, as of event `seq`), the edits made here it has not confirmed yet (`pending`), and what the person sees
/// (`view`: the pending edits applied over the confirmed items, in order).
///
/// `pack` is the GET body less its items and members, kept current by pack events; `members` as the server listed them; `info` each live
/// confirmed item's body less its data; `order` the confirmed items in the order they were added. All of it is JSON as the server sent
/// it, never decoded into the server's types and written out again.
///
/// Every function in `PackSessions` returns a new session and changes nothing given, making new objects only where it changes something:
/// an item no event touched keeps its instance, so a caller can tell cheaply what changed (and a store rewrite only that).
public struct PackSession: Sendable {
    public var me: Int
    public var pack: JSONObject
    public var members: JSONArray
    public var confirmed: PackItems
    public var info: OrderedMap<JSONObject>
    public var order: [String]
    /// The number of the last event applied here.
    public var seq: Int
    public var pending: [PendingOp]
    public var dropped: [DroppedOp]
    /// Finished, or this person may only view it.
    public var readOnly: Bool
    /// Why the pack is not there for this person any more: `removed`, `not_found` or `forbidden`; nil while it is.
    public var gone: String?
    /// An event the server applied could not be applied here: this copy is wrong, and is loaded again.
    public var diverged: Bool
    public var view: PackItems

    public init(
        me: Int, pack: JSONObject, members: JSONArray, confirmed: PackItems, info: OrderedMap<JSONObject>, order: [String], seq: Int,
        pending: [PendingOp] = [], dropped: [DroppedOp] = [], readOnly: Bool, gone: String? = nil, diverged: Bool = false, view: PackItems
    ) {
        self.me = me
        self.pack = pack
        self.members = members
        self.confirmed = confirmed
        self.info = info
        self.order = order
        self.seq = seq
        self.pending = pending
        self.dropped = dropped
        self.readOnly = readOnly
        self.gone = gone
        self.diverged = diverged
        self.view = view
    }

    public var uuid: String? { pack.text("uuid") }
    public var name: String? { pack.text("name") }
    /// Where the pack's live stream is, when the deployment has one.
    public var liveUrl: String? { pack.text("live_url") }

    /// Whether some edit has not been taken: queued, or in the batch out.
    public var hasUntaken: Bool { pending.contains { $0.state != .acked } }
}

/// This person's own version of an item a pack would not take their edits to.
public struct ItemVersion: Sendable {
    public var uuid: String
    public var kind: String
    public var name: String
    public var data: JSONTree
}

/// The web's packSession.js, function by function, held to every scenario of `contracts/fixtures/packs/session.json`.
///
/// The server's order is the truth. An edit made here shows at once; when the server's events arrive they are applied to the confirmed
/// items in their order, our own among them, and whatever is still pending is applied again on top. Two people moving the same thing
/// therefore both see the later one in the end.
public enum PackSessions {
    public static let maxBatch = 200

    /// A pack's body that is not one.
    public struct Unreadable: Error { public init() {} }

    // Events that change an item. Everything else in the log is about the pack itself.
    private static let itemEvents: Set<String> = [
        "item.create", "item.delete", "item.rename", "item.replace", "set", "patch", "upsert", "insert", "remove",
    ]

    /// A session from GET /api/packs/<uuid> (the web's openSession). `me` is the signed-in user's id.
    public static func open(_ pack: JSONObject, me: Int) throws(Unreadable) -> PackSession {
        guard let items = pack["items"]?.arrayValue else { throw Unreadable() }
        var confirmed: [(String, PackItemState)] = []
        var info: [(String, JSONObject)] = []
        var order: [String] = []
        for item in items {
            guard let item = item.objectValue, let uuid = item.text("uuid") else { throw Unreadable() }
            confirmed.append(
                (uuid, PackItemState(kind: item.text("kind") ?? "", name: item.text("name") ?? "", data: item["data"] ?? .null)))
            info.append((uuid, item.removing("data")))
            order.append(uuid)
        }
        let known = PackItems(confirmed)
        return withView(
            PackSession(
                me: me, pack: pack.removing("items").removing("members"), members: pack["members"]?.arrayValue ?? JSONArray(),
                confirmed: known, info: OrderedMap(info), order: order, seq: seqOf(pack["head_seq"]) ?? 0,
                readOnly: readOnly(role: pack["role"], status: pack["status"]), view: known))
    }

    /// The server's copy again (after a gap too long to replay, or if this copy ever disagreed with the server), with the edits still
    /// pending kept on top. The copy holds every edit the server took up to its head_seq, ours among them, so an acked one it has
    /// reached is done. A copy that is read-only is settled as an event that made it so would be.
    public static func reload(_ session: PackSession, _ pack: JSONObject) throws(Unreadable) -> PackSession {
        var fresh = try open(pack, me: session.me)
        fresh.pending = session.pending
        fresh.dropped = session.dropped
        return settle(withoutReached(fresh))
    }

    /// Edits made here: shown at once, sent in order. `refused` is why nothing was taken: a pack that is gone or read-only, or a
    /// malformed operation, which is a bug in the caller. `newId` names each operation taken, in order, and is not called for a refused
    /// edit.
    public static func edit(_ session: PackSession, _ ops: [JSONTree], newId: () -> String) -> (session: PackSession, refused: String?) {
        if session.gone != nil { return (session, "gone") }
        // A read-only pack still takes an edit to a brief, and nothing else (the web's `typeof op === "object"` is a list's too).
        if session.readOnly, ops.isEmpty || !ops.allSatisfy({ $0.objectValue != nil || $0.arrayValue != nil }) || !allOnBriefs(session, ops)
        {
            return (session, "read_only")
        }
        for op in ops {
            if let invalid = PackOps.validate(op) { return (session, invalid) }
            guard let type = op.objectValue?.text("type"), PackOps.clientOpTypes.contains(type) else { return (session, "unknown_type") }
        }
        var next = session
        next.pending += ops.compactMap(\.objectValue).map { PendingOp(op: $0.setting("client_op_id", .string(newId())), state: .queued) }
        return (withView(next), nil)
    }

    /// The next batch to send, or nil while one is out or nothing waits. Edits to briefs go in batches of their own, as the server takes
    /// them in a read-only pack only alone: the longest run of queued edits, from the oldest, that are all on briefs or all on anything
    /// else, in the order they were made.
    public static func nextBatch(_ session: PackSession) -> (session: PackSession, batch: JSONObject)? {
        if session.pending.contains(where: { $0.state == .sent }) { return nil }
        let waiting = session.pending.indices.filter { session.pending[$0].state == .queued }
        guard let first = waiting.first else { return nil }
        let brief = onBrief(session, session.pending[first])
        let queued = waiting.prefix { onBrief(session, session.pending[$0]) == brief }.prefix(maxBatch)
        var next = session
        // The view does not change: the same edits are pending, only their state is.
        for index in queued { next.pending[index].state = .sent }
        let batch = JSONObject([
            ("ops", .array(queued.map { .object(session.pending[$0].op) })), ("base_seq", .number(Double(session.seq))),
        ])
        return (next, batch)
    }

    /// Events from the server (the live stream, a catch-up, a batch's answer), oldest first. An event without a number is passed over.
    /// `gap` means an event is missing before one given, and the caller fetches from `session.seq`.
    public static func receive(_ session: PackSession, _ events: [JSONObject]) -> (session: PackSession, gap: Bool) {
        var next = session
        for event in events {
            guard let seq = seqOf(event["seq"]), seq > next.seq else { continue }  // no number, or already here
            if seq > next.seq + 1 { return (settle(withHead(next)), true) }
            next = itemEvents.contains(event.text("type") ?? "") ? applyItemEvent(next, event) : applyPackEvent(next, event)
            next.seq = seq
            let id = event["client_op_id"]
            if Js.truthy(id) { next.pending.removeAll { Js.strictEquals($0.op["client_op_id"], id) } }
        }
        return (settle(withHead(next)), false)
    }

    /// The answer to a batch (POST …/ops's 200 body): its events, everything after base_seq, are applied. `catchUp` means fetch events
    /// from `session.seq`.
    public static func batchAnswered(_ session: PackSession, _ answer: JSONObject) -> (session: PackSession, catchUp: Bool) {
        // What the results say the server took is acked before the page is read, so nothing on it (a finish or a removal, on a page that
        // ends there: has_more) can drop it.
        let received = receive(acked(session, answer["results"]), objects(answer["events"]))
        let after = withoutReached(received.session)
        let catchUp = received.gap || Js.truthy(answer["has_more"]) || after.pending.contains { $0.state == .acked }
        return (withView(after), catchUp)
    }

    /// A batch the server did not take. `failure` is what the refusal said, or status 0 when nothing came back: sent again later,
    /// unchanged, which the server recognises by each operation's client_op_id. Only what the server has not said it took is dropped.
    ///
    /// A batch whose answer was lost may have been taken. Sent again, it can be refused (the pack was finished, I was made a viewer, or
    /// what was added to it is too large), and the refusal's `taken` names what of it the pack has: that is acked, as an answer's results
    /// are, and only the rest is dropped.
    public static func batchFailed(_ given: PackSession, _ failure: PackFailure) -> PackSession {
        let status = failure.status
        // Read whatever the status (the server sends it on 403 pack_read_only, 413 and 423). One a reload has passed is the pack's
        // already, and its event will not come again.
        var session = withoutReached(acked(given, failure.taken))

        // Sent again as it was, and the next answer decides: none came (the server may have taken it), or it was refused before it was
        // looked at (a 401 waits for the person to sign in again). Not settled here, in a pack seen read-only either: the batch may have
        // been taken, and only the server can say.
        if status == 0 || status == 401 || status == 429 || status >= 500 {
            for index in session.pending.indices where session.pending[index].state == .sent { session.pending[index].state = .queued }
            return withView(session)
        }
        // From here the pack takes nothing more of ours, but what it took already (acked) stays.
        if status == 423 {
            let keep = briefStillQueued(session)
            session.pack = session.pack.setting("status", .string("finished"))
            // Each the body has, null too: whoever finished it may have deleted their account since, and when still holds.
            if let by = failure.finishedBy { session.pack = session.pack.setting("finished_by", by) }
            if let at = failure.finishedAt { session.pack = session.pack.setting("finished_at", at) }
            session.readOnly = true
            return dropUntaken(session, "pack_finished", keep: keep)
        }
        if status == 403, failure.code == "pack_read_only" {
            let keep = briefStillQueued(session)
            session.pack = session.pack.setting("role", .string("viewer"))
            session.readOnly = true
            return dropUntaken(session, "read_only", keep: keep)
        }
        if status == 404 || status == 403 {
            session.gone = status == 404 ? "not_found" : "forbidden"
            return dropUntaken(session, "gone")
        }
        // 400 (a malformed operation: our bug) or 413 (too large): this batch is not taken; the rest still goes, unless the pack turned
        // read-only while it was out, when the rest is dropped behind it, in order.
        let reason = Js.filled(failure.reason) ?? Js.filled(failure.code) ?? "http_\(status)"
        session.dropped += session.pending.filter { $0.state == .sent }.map { DroppedOp(op: $0.op, reason: reason) }
        session.pending.removeAll { $0.state == .sent }
        return settle(session)
    }

    /// Every edit not yet taken given up for `reason`. Taken ones stay.
    public static func abandon(_ session: PackSession, reason: String) -> PackSession {
        session.hasUntaken ? dropUntaken(session, reason) : session
    }

    /// What the person sees: live items in the order they were added, then the ones made here in the order JavaScript lists the view's
    /// keys, each with what the pack knows about it. `data` is the view's own instance.
    public static func visible(_ session: PackSession) -> [PackItemView] {
        let listed = Set(session.order.map(UTF16Key.init))
        let uuids = session.order + Js.orderedKeys(session.view.keys).filter { !listed.contains(UTF16Key($0)) }
        return uuids.compactMap { uuid in
            guard let item = session.view[uuid], !item.deleted else { return nil }
            let info = session.info[uuid]
            return PackItemView(uuid: uuid, kind: item.kind, name: item.name, data: item.data, info: info, pendingCreate: info == nil)
        }
    }

    /// `visible` as the web lists it, each item an object (the fixtures' shape).
    static func visibleItems(_ session: PackSession) -> [JSONObject] {
        visible(session).map { item in
            (item.info ?? JSONObject([("uuid", .string(item.uuid)), ("pendingCreate", .bool(true))]))
                .merging(
                    JSONObject([
                        ("kind", .string(item.kind)), ("name", .string(item.name)), ("data", item.data), ("deleted", .bool(false)),
                        ("uuid", .string(item.uuid)),
                    ]))
        }
    }

    /// The edits this person made that the pack did not take, as their own version of each item they touched: the pack's confirmed item
    /// with those edits applied in order. What cannot apply any more (its target gone) is left out, as the pack would have left it. In
    /// the order the items were first touched.
    public static func droppedVersions(_ session: PackSession) -> [ItemVersion] {
        var versions = OrderedMap<PackItemState?>()
        for dropped in session.dropped {
            guard let uuid = Js.filled(dropped.op.text("item")) else { continue }
            if !versions.has(uuid) { versions[uuid] = .some(session.confirmed[uuid].flatMap { $0.deleted ? nil : $0 }) }
            // An item made here and never taken starts from its own item.create.
            let result = PackOps.apply(PackItems((versions[uuid] ?? nil).map { [(uuid, $0)] } ?? []), .object(dropped.op))
            if result.status == .applied { versions[uuid] = .some(result.items[uuid]) }
        }
        return versions.entries.compactMap { uuid, item in
            guard let item, !item.deleted else { return nil }
            return ItemVersion(uuid: uuid, kind: item.kind, name: item.name, data: item.data)
        }
    }

    // MARK: - The apps' own: the web holds a session only in memory

    /// Whether a session read back from the device had a batch out (sent) or edits the server took (acked) when the app stopped. Ask it
    /// of the stored session itself, before `restored`. When it is true, the engine first catches up from the stored `seq` with
    /// `receive`, before any reload: the log has the batch's own events ahead of a finish or a role change, and they confirm it. A
    /// reload first, into a pack that has turned read-only since, would drop an edit the pack has as if it had never gone.
    public static func hasSentOrAcked(_ session: PackSession) -> Bool { session.pending.contains { $0.state != .queued } }

    /// A session read back from the device, ready to send: the batch that was out when the app stopped got no answer here, so it goes
    /// again, unchanged (the server answers a repeat from its log). Applied only just before that resend, after the catch-up
    /// `hasSentOrAcked` asks for.
    public static func restored(_ session: PackSession) -> PackSession { batchFailed(session, PackFailure(status: 0)) }

    /// The session with its `view` worked out again: the pending edits applied over the confirmed items, in order (with none, the view
    /// is the confirmed items themselves), and nothing else changed.
    public static func withView(_ session: PackSession) -> PackSession {
        var next = session
        next.view = session.pending.reduce(session.confirmed) { items, entry in PackOps.apply(items, .object(entry.op)).items }
        return next
    }

    /// The session without the dropped edits named by their client_op_id, once they have been kept in the library or let go.
    public static func withoutDropped(_ session: PackSession, _ ids: Set<String>) -> PackSession {
        var next = session
        next.dropped.removeAll { $0.id.map(ids.contains) ?? false }
        return next
    }

    /// The whole session as JSON, as packs/session.json writes it.
    public static func json(_ session: PackSession) -> JSONObject {
        func whole(_ value: Int) -> JSONTree { .number(Double(value)) }
        func items(_ items: PackItems) -> JSONTree {
            .object(
                JSONObject(
                    items.entries.map { uuid, item in
                        (
                            uuid,
                            .object([
                                "kind": .string(item.kind), "name": .string(item.name), "data": item.data, "deleted": .bool(item.deleted),
                            ])
                        )
                    }))
        }
        return JSONObject([
            ("me", whole(session.me)), ("pack", .object(session.pack)), ("members", .array(session.members)),
            ("confirmed", items(session.confirmed)),
            ("info", .object(JSONObject(session.info.entries.map { ($0.key, .object($0.value)) }))),
            ("order", .array(session.order.map(JSONTree.string))), ("seq", whole(session.seq)),
            (
                "pending",
                .array(
                    session.pending.map { entry in
                        let fields = JSONObject([("op", .object(entry.op)), ("state", .string(entry.state.rawValue))])
                        return .object(entry.state == .acked ? fields.setting("seq", entry.seq.map(whole) ?? .null) : fields)
                    })
            ),
            ("dropped", .array(session.dropped.map { .object(["op": .object($0.op), "reason": .string($0.reason)]) })),
            ("readOnly", .bool(session.readOnly)), ("gone", session.gone.map(JSONTree.string) ?? .null),
            ("diverged", .bool(session.diverged)), ("view", items(session.view)),
        ])
    }

    // MARK: - How it is done

    // An event number: a whole number, as the server writes every one.
    static func seqOf(_ value: JSONTree?) -> Int? {
        guard let number = Js.numberOf(value), number.isFinite, number == number.rounded(), abs(number) < 9_007_199_254_740_992 else {
            return nil
        }
        return Int(number)
    }

    static func objects(_ value: JSONTree?) -> [JSONObject] { value?.arrayValue?.compactMap(\.objectValue) ?? [] }

    private static func readOnly(role: JSONTree?, status: JSONTree?) -> Bool {
        status?.stringValue == "finished" || role?.stringValue == "viewer"
    }

    // `count + 1` for a count the server sends as an integer. Anything else counts as 0, as null does.
    private static func increment(_ value: JSONTree?) -> JSONTree { .number((Js.numberOf(value) ?? 0) + 1) }

    private static func applyPackEvent(_ session: PackSession, _ event: JSONObject) -> PackSession {
        let op = event["op"]?.objectValue ?? JSONObject()
        let me = JSONTree.number(Double(session.me))
        var next = session
        var pack = session.pack
        let user = op["user_id"]
        let type = event.text("type") ?? ""
        func isMember(_ member: JSONTree) -> Bool { Js.strictEquals(member.objectValue?["user_id"], user) }
        func with(role: JSONTree?, _ member: JSONTree) -> JSONTree { .object((member.objectValue ?? JSONObject()).assigning("role", role)) }
        switch type {
        case "pack.update":
            for key in ["name", "description"] { if let value = op[key] { pack = pack.setting(key, value) } }
        case "pack.share":
            if let team = op["team_id"], !team.isNull {
                // A team that is not an object (the server's always is, or null) is no team to keep the name and size of.
                let known = pack["team"]?.objectValue ?? JSONObject()
                pack = pack.setting("team", .object(known.setting("id", team).assigning("role", op["team_role"])))
            } else {
                pack = pack.setting("team", .null)
            }
        case "pack.finish":
            pack = pack.setting("status", .string("finished")).assigning("finished_at", event["created_at"])
                .assigning("finished_by", event["actor"])
        case "pack.reopen":
            pack = pack.setting("status", .string("active")).setting("finished_at", .null).setting("finished_by", .null)
        case "pack.transfer":
            pack = pack.setting("owner", .object(JSONObject().assigning("id", user).assigning("name", op["name"])))
            next.members = JSONArray(
                session.members.map { member in
                    if isMember(member) { return with(role: .string("owner"), member) }
                    return member.objectValue?.text("role") == "owner" ? with(role: .string("editor"), member) : member
                })
            if Js.strictEquals(user, me) {
                pack = pack.setting("role", .string("owner"))
            } else if pack.text("role") == "owner" {
                pack = pack.setting("role", .string("editor"))
            }
        case "member.add", "member.join":
            if !session.members.contains(where: isMember) {
                let added = JSONObject().assigning("user_id", user).assigning("name", op["name"]).setting("email", .string(""))
                    .assigning("role", op["role"]).assigning("added_at", event["created_at"])
                next.members = JSONArray(session.members.elements + [.object(added)])
                pack = pack.setting("member_count", increment(pack["member_count"]))
            }
        case "member.role":
            next.members = JSONArray(session.members.map { isMember($0) ? with(role: op["role"], $0) : $0 })
            if Js.strictEquals(user, me) { pack = pack.assigning("role", op["role"]) }
        case "member.remove":
            next.members = JSONArray(session.members.filter { !isMember($0) })
            let count = Js.truthy(pack["member_count"]) ? Js.numberOf(pack["member_count"]) ?? 1 : 1
            pack = pack.setting("member_count", .number(max(0, count - 1)))
            // Still in the pack through a shared team, perhaps; the next request says.
            if Js.strictEquals(user, me), !Js.truthy(pack["team"]) { next.gone = "removed" }
        default: break  // pack.create, invites, and types this version does not know
        }
        if ["pack.finish", "pack.reopen", "member.role", "pack.transfer"].contains(type) {
            next.readOnly = readOnly(role: pack["role"], status: pack["status"])
        }
        next.pack = pack
        return next
    }

    // An item.replace is an update from the original, which the server lets only whoever copied the item in make, and only of a copy
    // that names its original. Afterwards the source says what the server would then say: to them the original is the same again, with
    // nothing an update would replace; when it last changed is not known here until the pack is loaded again. Everyone else is never
    // told anything about another person's original: all four are null.
    private static func replacedSource(_ session: PackSession, _ source: JSONTree?, _ event: JSONObject) -> JSONTree? {
        guard Js.truthy(source) else { return source }
        let fields = source?.objectValue ?? JSONObject()
        let mine =
            Js.strictEquals(event["actor"]?.objectValue?["id"], .number(Double(session.me))) && Js.truthy(source?.objectValue?["uuid"])
        return .object(
            fields.assigning("revision", event["op"]?.objectValue?["source_revision"]).setting("original", mine ? .string("same") : .null)
                .setting("original_updated_at", .null).setting("pack_changes", .null).setting("last_pack_change", .null))
    }

    private static func applyItemEvent(_ session: PackSession, _ event: JSONObject) -> PackSession {
        guard event.text("status") == "applied" else { return session }
        var next = session
        let result = PackOps.apply(session.confirmed, event["op"] ?? .null)
        // It applied, so it is a well-formed operation on this item.
        guard result.status == .applied, let op = event["op"]?.objectValue, let uuid = op.text("item"), let item = result.items[uuid] else {
            next.diverged = true
            return next
        }
        next.confirmed = result.items
        switch event.text("type") {
        case "item.create":
            let given = op["source"]
            let source: JSONTree =
                Js.truthy(given) ? .object((given?.objectValue ?? JSONObject()).setting("original", .null)) : .null
            next.info[uuid] = JSONObject([
                ("uuid", .string(uuid)), ("kind", .string(item.kind)), ("name", .string(item.name)), ("revision", .number(1)),
            ])
            .assigning("seq", event["seq"]).assigning("created_by", event["actor"]).assigning("updated_by", event["actor"])
            .assigning("created_at", event["created_at"]).assigning("updated_at", event["created_at"]).setting("source", source)
            next.order.append(uuid)
        case "item.delete":
            next.info = next.info.removing(uuid)
            next.order.removeAll { Js.same($0, uuid) }
        default:
            if let before = session.info[uuid] {
                let replaced = event.text("type") == "item.replace"
                next.info[uuid] = before.setting("name", .string(item.name)).setting("revision", increment(before["revision"]))
                    .assigning("seq", event["seq"]).assigning("updated_by", event["actor"]).assigning("updated_at", event["created_at"])
                    .assigning("source", replaced ? replacedSource(session, before["source"], event) : before["source"])
            }
        }
        return next
    }

    // The pack's head_seq follows the newest event applied here, so what is keyed on it (the History) keeps up.
    private static func withHead(_ session: PackSession) -> PackSession {
        let head = session.pack["head_seq"]
        let known = head == nil || head?.isNull == true ? 0 : Js.numberOf(head) ?? .nan
        guard Double(session.seq) > known else { return session }
        var next = session
        next.pack = session.pack.setting("head_seq", .number(Double(session.seq)))
        return next
    }

    // Dropped in the order they were made (pending's order), all at once: droppedVersions applies them in that order. What `keep` says
    // stays. One the server took (acked) is the pack's, whatever happens to the pack after, so it is never offered back.
    private static func dropUntaken(_ session: PackSession, _ reason: String, keep: (PendingOp) -> Bool = { _ in false }) -> PackSession {
        var next = session
        let drops = session.pending.map { $0.state != .acked && !keep($0) }
        next.pending = zip(session.pending, drops).filter { !$0.1 }.map(\.0)
        next.dropped += zip(session.pending, drops).filter(\.1).map { DroppedOp(op: $0.0.op, reason: reason) }
        return withView(next)
    }

    // A brief (docs/MISSION_BRIEF.md §3) is open to every member in every state of the pack: a read-only pack still takes edits to it,
    // and nothing else. An operation is on a brief when the item it names is one, as this device knows the items, or when an item.create
    // before it in the same edit makes one.
    private static func allOnBriefs(_ session: PackSession, _ ops: [JSONTree]) -> Bool {
        var made: [UTF16Key: String?] = [:]
        return ops.allSatisfy { op in
            let item = Js.text(Js.prop(op, "item"))
            let key = UTF16Key(item)
            var kind = made[key] ?? session.view[item]?.kind ?? session.confirmed[item]?.kind
            if kind == nil, Js.prop(op, "type")?.stringValue == "item.create" {
                kind = Js.prop(op, "kind")?.stringValue
                made[key] = .some(kind)
            }
            return kind == "brief"
        }
    }

    private static func onBrief(_ session: PackSession, _ entry: PendingOp) -> Bool { allOnBriefs(session, [.object(entry.op)]) }

    // What a pack that turned read-only still takes: a brief edit still queued (one sent was in a batch the pack refused).
    private static func briefStillQueued(_ session: PackSession) -> (PendingOp) -> Bool {
        { entry in entry.state == .queued && onBrief(session, entry) }
    }

    // A pack that turned read-only (finished, or our role lowered) takes nothing more, so what is queued is dropped. Not while a batch is
    // out: the server decides only when the batch reaches the pack, so it may take it yet. Its answer settles it: a refusal drops it with
    // what is queued behind it, a 200 acks it and what is queued is dropped then. Dropping the queued edits first would put them before
    // older ones in `dropped`, and my version would end on the older value. A pack that is gone drops the batch out too: the client
    // stops, and nothing hears its answer.
    private static func settle(_ session: PackSession) -> PackSession {
        let waiting = session.pending.contains { $0.state == .sent }
        if session.gone == nil, !session.readOnly || waiting { return withView(session) }
        guard session.hasUntaken else { return withView(session) }
        if session.gone != nil { return dropUntaken(session, "gone") }
        return dropUntaken(
            session, session.pack.text("status") == "finished" ? "pack_finished" : "read_only", keep: briefStillQueued(session))
    }

    // An edit the server took is in `confirmed` once seq has reached the event its result named, whether or not that event was applied
    // here: a reload, or events that came before the batch's answer, can move seq past it. Left pending it would wait for an event that
    // never comes and be applied over the view for good. One whose result named no seq waits for its event.
    private static func withoutReached(_ session: PackSession) -> PackSession {
        var next = session
        next.pending.removeAll { entry in entry.state == .acked && entry.seq.map { $0 <= session.seq } ?? false }
        return next
    }

    // What the server says it took of the batch out (an answer's results, or a refusal's `taken`) is acked: held until its event comes or
    // seq reaches the event it names (a skipped one too: its event changes nothing), and never sent again or dropped. Only the batch out
    // ("sent") is read. Anything but a list says nothing.
    private static func acked(_ session: PackSession, _ results: JSONTree?) -> PackSession {
        // By client_op_id, the last result for one winning, as a JavaScript Map built from the list does.
        var said: [UTF16Key: JSONObject] = [:]
        for result in objects(results) { if let id = result.text("client_op_id") { said[UTF16Key(id)] = result } }
        guard !said.isEmpty else { return session }
        var next = session
        for index in next.pending.indices where next.pending[index].state == .sent {
            guard let id = next.pending[index].id, let result = said[UTF16Key(id)] else { continue }
            next.pending[index].state = .acked
            next.pending[index].seq = seqOf(result["seq"])
        }
        return next
    }
}
