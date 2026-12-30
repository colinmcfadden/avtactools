import CoreJS
import CoreMissionPacks
import CoreSyncTesting

/// What every `PackStore` must do, as plain functions any runner can run (Android's `PackStoreContract`): each case is given a new, empty
/// store.
///
/// The first is the one the client leans on hardest: a session comes back as it was written. The client asks a session read back whether
/// a batch was out or edits were taken before anything else, and puts that batch back in the queue only after a catch-up has said what of
/// it the server took. A store that did either itself would have the client drop as never sent, or send again, edits the pack has.
public enum PackStoreContract {
    /// One rule, run against a new, empty store.
    public struct Case: Sendable, CustomStringConvertible {
        public let name: String
        public let run: @Sendable (any PackStore) async throws -> Void
        public var description: String { name }
    }

    private static let colin = 1
    private static let sam = 2

    public static let cases: [Case] = [
        Case(name: "a session comes back as it was written: sent, acked, refused, and every flag") { store in
            let written = try Sessions().all()
            for session in written { try await store.write(nil, session, me: sam) }
            for session in written { try await comesBack(session, store.load(session.uuid!, me: sam)) }
        },
        Case(name: "each change written over the last comes back whole, as the client writes them") { store in
            let made = Sessions()
            var before: PackSession?
            func write(_ after: PackSession) async throws {
                try await store.write(before, after, me: sam)
                try await comesBack(after, store.load("p-1", me: sam))
                before = after
            }
            var session = try PackSessions.open(made.body("p-1"), me: sam)
            try await write(session)
            session = try made.edit(session, made.heading(90))
            try await write(session)
            session = PackSessions.nextBatch(session)!.session
            try await write(session)
            // Someone else changes one item and adds another: one item rewritten, one added.
            session =
                PackSessions.receive(
                    session, [made.event(4, made.note("lz-2", "dry"), colin), made.event(5, made.create("lz-3", "LZ DOVE"), colin)]
                ).session
            try await write(session)
            // The answer: the batch confirmed by its own event, and nothing pending.
            let taken = JSONTree.object(made.event(6, made.heading(90), sam, id: "op-1")).serialized
            session =
                PackSessions.batchAnswered(
                    session,
                    json(
                        """
                        {"head_seq": 6, "results": [{"client_op_id": "op-1", "seq": 6, "status": "applied", "reason": null}],
                         "events": [\(taken)], "has_more": false}
                        """)
                ).session
            try await write(session)
            try expect(session.pending.isEmpty, "confirmed")
            // A batch the server refuses as too large: dropped, then kept and let go.
            session = try made.edit(session, made.note("lz-1", String(repeating: "x", count: 40)))
            session = PackSessions.batchFailed(
                PackSessions.nextBatch(session)!.session, PackFailure(status: 413, code: "item_too_large", item: "lz-1"))
            try await write(session)
            session = PackSessions.withoutDropped(session, ["op-2"])
            try await write(session)
            // The server's copy again, which no longer has LZ CROW at all: gone from the store too.
            session = try PackSessions.reload(session, made.body("p-1", head: 9, items: ["lz-1", "lz-3"]))
            try await write(session)
            try expectEqual(["lz-1", "lz-3"], try await store.load("p-1", me: sam)?.confirmed.keys.sorted())
        },
        Case(name: "a copy is never read back for another account, and a fresh copy for another replaces it whole") { store in
            let made = Sessions()
            let colins = try made.edit(PackSessions.open(made.body("p-1", role: "owner"), me: colin), made.heading(90))
            try await store.write(nil, colins, me: colin)
            try expect(try await store.load("p-1", me: sam) == nil, "not Sam's")
            try await comesBack(colins, store.load("p-1", me: colin))

            let sams = try PackSessions.open(made.body("p-1"), me: sam)
            try await store.write(nil, sams, me: sam)
            try await comesBack(sams, store.load("p-1", me: sam))  // nothing of Colin's in it: his edit is not Sam's to send
            try expect(try await store.load("p-1", me: colin) == nil, "no longer Colin's")
            try expectEqual([], try await store.owed(colin))
            try expectEqual(0, try await store.unsentCount(colin))
        },
        Case(name: "what a drain has to deliver, what waits to be kept, and how many edits have not reached a pack") { store in
            let made = Sessions()
            let all = try made.all()
            for session in all { try await store.write(nil, session, me: sam) }
            let colins = try made.edit(PackSessions.open(made.body("p-colin", role: "owner"), me: colin), made.heading(90))
            try await store.write(nil, colins, me: colin)

            // Queued or sent: the batch out, and edits a read-only pack holds for the server's answer.
            try expectEqual(["p-sent", "p-held-sent", "p-held-queued", "p-diverged"], Set(try await store.owed(sam)))
            try expectEqual(["p-refused", "p-gone"], Set(try await store.withDropped(sam)))
            // Taken ones are the pack's; the rest count, dropped ones until they are kept.
            let expected = all.reduce(0) { $0 + $1.pending.count { $0.state != .acked } + $1.dropped.count }
            try expectEqual(expected, try await store.unsentCount(sam))
            try expectEqual(["p-colin"], try await store.owed(colin))
            try expectEqual(1, try await store.unsentCount(colin))
        },
        Case(name: "pruning forgets the packs opened longest ago that hold nothing of the person's, and never one that does") { store in
            let made = Sessions()
            for n in 1...13 {
                let opened = try PackSessions.open(made.body("p-\(n)"), me: sam)
                // A queued edit in the first, one the server took (its event not seen yet) in the second.
                let session = try n == 1 ? made.edit(opened, made.heading(90)) : n == 2 ? made.acked(opened) : opened
                try await store.write(nil, session, me: sam)
                try await store.touch("p-\(n)", at: n * 1000)
            }
            try await store.write(nil, PackSessions.open(made.body("p-colin", role: "owner"), me: colin), me: colin)
            try await store.putOwn("p-3", item: "lz-1", json(#"{"view": {"baseMap": "topo"}}"#))

            try await store.prune(sam, keep: 10)

            for n in [1, 2] + Array(4...13) { try expect(try await store.load("p-\(n)", me: sam) != nil, "p-\(n) is kept") }
            try expect(try await store.load("p-3", me: sam) == nil, "p-3 is forgotten")
            try expect(try await store.own("p-3", item: "lz-1") == nil, "its own fields go with it")
            try expect(try await store.load("p-colin", me: colin) != nil, "another account's is not this one's to prune")
        },
        Case(name: "each person's own fields are kept per item, and forgetting a pack forgets them and nothing else") { store in
            let made = Sessions()
            for pack in ["p-1", "p-2"] { try await store.write(nil, PackSessions.open(made.body(pack), me: sam), me: sam) }
            let view = json(#"{"view": {"baseMap": "topo", "zoom": 17.0}}"#)
            let hidden = json(#"{"hidden": ["r-2", "r-1"]}"#)
            try await store.putOwn("p-1", item: "lz-1", view)
            try await store.putOwn("p-2", item: "rs-1", hidden)
            try expectEqual(text(view), text(try await store.own("p-1", item: "lz-1")))
            try expect(try await store.own("p-1", item: "lz-2") == nil, "none for another item")
            try await store.forget("p-1")
            try expect(try await store.load("p-1", me: sam) == nil, "forgotten")
            try expect(try await store.own("p-1", item: "lz-1") == nil, "with its own fields")
            try expect(try await store.load("p-2", me: sam) != nil, "and nothing else")
            try expectEqual(text(hidden), text(try await store.own("p-2", item: "rs-1")))
        },
    ]

    private static func text(_ object: JSONObject?) -> String? { object.map { JSONTree.object($0).serialized } }

    /// `loaded` is `written` as a store must give it back: the whole session as text, numbers as written and every key in its order, but
    /// for the order of the items in the three maps keyed by item, which nothing reads; and what the person sees, in the order they see it.
    public static func comesBack(_ written: PackSession, _ loaded: PackSession?) throws {
        let loaded = try required(loaded, "\(written.uuid ?? "?") as stored")
        func whole(_ session: PackSession) -> String? {
            var json = PackSessions.json(session)
            for key in ["confirmed", "info", "view"] {
                guard let items = json[key]?.objectValue else { continue }
                json = json.setting(key, .object(JSONObject(items.entries.map { ($0.0, $0.1) }.sorted { $0.0 < $1.0 })))
            }
            return text(json)
        }
        try expectEqual(whole(written), whole(loaded), "\(written.uuid!) came back changed:")
        func seen(_ session: PackSession) -> [String] {
            PackSessions.visible(session).map { "\($0.uuid) \($0.kind) \($0.name) \($0.data.serialized)" }
        }
        try expectEqual(seen(written), seen(loaded), "\(written.uuid!) shows something else:")
    }

    private static func json(_ text: String) -> JSONObject { PackScenarioBook.op(text) }

    /// Sessions as the client makes them, each in a state a store must keep. Operations are named op-1, op-2, … in the order made.
    private final class Sessions {
        private var ids = 0

        // OP DK at event 3: LZ HAWK and LZ CROW, with numbers written as a person's device wrote them and keys in no sorted order.
        func body(_ uuid: String, head: Int = 3, role: String = "editor", items: [String] = ["lz-1", "lz-2"]) -> JSONObject {
            let all = [
                "lz-1": """
                {"uuid": "lz-1", "kind": "lz", "name": "LZ HAWK", "revision": 2, "seq": 2, "source": null,
                 "data": {"schemaVersion": 2, "flightData": {"landingHeading": 270, "speed": 1.0, "ratio": 2.50}, "b": true, "a": null}}
                """,
                "lz-2": """
                {"uuid": "lz-2", "kind": "lz", "name": "LZ CROW", "revision": 1, "seq": 3, "source": null,
                 "data": {"z": [1, "x", {"y": 0.10}], "notes": ""}}
                """,
                "lz-3": #"{"uuid": "lz-3", "kind": "lz", "name": "LZ DOVE", "revision": 1, "seq": 5, "source": null, "data": {"k": 1.50}}"#,
            ]
            return json(
                """
                {"uuid": "\(uuid)", "name": "OP DK", "description": "", "status": "active", "role": "\(role)", "head_seq": \(head),
                 "live_url": null, "finished_at": null, "finished_by": null, "team": null,
                 "members": [{"user_id": 1, "name": "Colin", "email": "", "role": "owner", "seen_at": null},
                             {"user_id": 2, "name": "Sam", "email": "", "role": "editor", "seen_at": null}],
                 "items": [\(items.map { all[$0]! }.joined(separator: ", "))]}
                """)
        }

        func heading(_ value: Int) -> JSONObject {
            json("{\"type\": \"set\", \"item\": \"lz-1\", \"path\": [\"flightData\", \"landingHeading\"], \"value\": \(value)}")
        }

        func note(_ item: String, _ value: String) -> JSONObject {
            json("{\"type\": \"set\", \"item\": \"\(item)\", \"path\": [\"notes\"], \"value\": \"\(value)\"}")
        }

        func create(_ item: String, _ name: String) -> JSONObject {
            json("{\"type\": \"item.create\", \"item\": \"\(item)\", \"kind\": \"lz\", \"name\": \"\(name)\", \"data\": {\"k\": 1.50}}")
        }

        func edit(_ session: PackSession, _ ops: JSONObject...) throws -> PackSession {
            let edited = PackSessions.edit(session, ops.map(JSONTree.object)) {
                ids += 1
                return "op-\(ids)"
            }
            try expectEqual(nil, edited.refused)
            return edited.session
        }

        // An event of the pack's log, as the server writes one.
        func event(_ seq: Int, _ op: JSONObject, _ actor: Int, id: String? = nil) -> JSONObject {
            JSONObject([
                ("seq", whole(seq)), ("type", op["type"]!), ("item", op["item"] ?? .null),
                ("actor", .object(json("{\"id\": \(actor), \"name\": \"\(actor == colin ? "Colin" : "Sam")\"}"))),
                ("summary", .string("Someone changed something.")), ("status", .string("applied")), ("reason", .null),
                ("client_op_id", id.map(JSONTree.string) ?? .null), ("op", .object(op)),
                ("created_at", .string("2026-10-05T12:00:\(seq < 10 ? "0" : "")\(seq)")),
            ])
        }

        // An edit the server took (its result says so) whose event has not come: acked, waiting at the seq it named.
        func acked(_ opened: PackSession) throws -> PackSession {
            let sent = PackSessions.nextBatch(try edit(opened, heading(100)))!.session
            return PackSessions.batchAnswered(
                sent,
                json(
                    """
                    {"head_seq": 5, "results": [{"client_op_id": "\(sent.pending[0].id!)", "seq": 5, "status": "applied", "reason": null}],
                     "events": [], "has_more": true}
                    """)
            ).session
        }

        private func states(_ session: PackSession) -> [String] { session.pending.map { "\($0.state) \($0.seq.map(String.init) ?? "-")" } }
        private func out(_ pack: String, _ ops: JSONObject...) throws -> PackSession {
            var session = try PackSessions.open(body(pack), me: sam)
            for op in ops { session = try edit(session, op) }
            return PackSessions.nextBatch(session)!.session
        }
        private var finish: JSONObject { json(#"{"type": "pack.finish"}"#) }

        /// One of each state a store must keep, each its own pack, and each checked to be in that state as it is made.
        func all() throws -> [PackSession] {
            // A batch out, an edit queued behind it, and an item made here the server has not confirmed yet.
            let sent = try edit(out("p-sent", heading(90)), create("lz-9", "LZ OWL"))
            try expectEqual(["sent -", "queued -"], states(sent))
            try expect(sent.view["lz-9"] != nil && sent.confirmed["lz-9"] == nil, "seen, not confirmed")

            // Two edits the server took whose events have not come: one waiting at the seq its result named, one whose result named none.
            let two = try out("p-acked", heading(100), note("lz-2", "wet"))
            let acked = PackSessions.batchAnswered(
                two,
                json(
                    """
                    {"head_seq": 6, "events": [], "has_more": true, "results": [
                        {"client_op_id": "\(two.pending[0].id!)", "seq": 5, "status": "applied", "reason": null},
                        {"client_op_id": "\(two.pending[1].id!)", "seq": null, "status": "applied", "reason": null}]}
                    """)
            ).session
            try expectEqual(["acked 5", "acked -"], states(acked))

            // Refused for two reasons, in the order the refusals came, and then finished: read-only.
            var refused = try edit(out("p-refused", heading(110)), heading(120))
            refused = PackSessions.batchFailed(refused, PackFailure(status: 400, code: "invalid_op", reason: "bad_value"))
            refused = try edit(PackSessions.nextBatch(refused)!.session, heading(130))
            refused = PackSessions.batchFailed(
                refused,
                PackFailure(
                    status: 423, code: "pack_finished", finishedBy: .object(json(#"{"id": 1, "name": "Colin"}"#)),
                    finishedAt: .string("2026-10-05T12:00:09")))
            try expect(refused.readOnly && refused.pending.isEmpty, "read-only, nothing waits")
            try expectEqual(["bad_value", "pack_finished", "pack_finished"], refused.dropped.map(\.reason))

            // Deleted, or not this person's any more: gone, with what waited dropped as gone.
            let gone = PackSessions.batchFailed(
                try edit(out("p-gone", heading(140)), note("lz-2", "mud")), PackFailure(status: 404, code: "pack_not_found"))
            try expect(gone.gone == "not_found" && gone.pending.isEmpty && gone.dropped.map(\.reason) == ["gone", "gone"], "gone")

            // Finished while a batch was out: read-only, the batch and what is queued behind it held for the server's answer.
            let heldSent = PackSessions.receive(try edit(out("p-held-sent", heading(150)), heading(155)), [event(4, finish, colin)]).session
            try expect(heldSent.readOnly && states(heldSent) == ["sent -", "queued -"] && heldSent.dropped.isEmpty, "held, sent")

            // The same after the batch's answer was lost: everything queued again, still held.
            let heldQueued = PackSessions.batchFailed(
                PackSessions.receive(try edit(out("p-held-queued", heading(160)), heading(165)), [event(4, finish, colin)]).session,
                PackFailure(status: 0))
            try expect(heldQueued.readOnly && states(heldQueued) == ["queued -", "queued -"] && heldQueued.dropped.isEmpty, "held, queued")

            // A copy that disagreed with the server (an event it could not apply), with an item deleted since and an edit queued.
            let received = PackSessions.receive(
                try PackSessions.open(body("p-diverged"), me: sam),
                [event(4, note("lz-7", "ghost"), colin), event(5, json(#"{"type": "item.delete", "item": "lz-2"}"#), colin)]
            ).session
            let diverged = try edit(received, heading(170))
            try expect(diverged.diverged && diverged.seq == 5 && diverged.confirmed["lz-2"]?.deleted == true, "diverged")
            try expect(!diverged.order.contains("lz-2") && states(diverged) == ["queued -"], "and an edit queued")
            return [sent, acked, refused, gone, heldSent, heldQueued, diverged]
        }
    }
}
