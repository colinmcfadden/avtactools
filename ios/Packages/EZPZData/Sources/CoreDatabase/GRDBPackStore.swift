import CoreJS
import CoreMissionPacks
import CoreModel
import CoreSync
import Foundation
import GRDB

/// Every mission pack this device holds, in four tables of their own (Android's `RoomPackStore`), so a pack can be read and edited with
/// no signal and nothing made here is lost when the system ends the app. Held to `PackStoreContract`, as the in-memory store is.
///
/// A session keeps the instance of everything that did not change, so `write` rewrites only what is not the same instance as in `before`:
/// an event someone else made rewrites one item row, not the pack, and an item can be megabytes. Each write is one transaction, so the
/// copy's place in the log, its confirmed items and the edits those confirm always agree.
public struct GRDBPackStore: PackStore {
    let writer: any DatabaseWriter

    init(_ writer: any DatabaseWriter) { self.writer = writer }

    private static let dropped = "dropped"

    public func load(_ pack: String, me: Int) async throws -> PackSession? {
        try await writer.read { db -> PackSession? in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM pack WHERE uuid = ? AND userId = ?", arguments: [pack, me]) else {
                return nil
            }
            var confirmed: [(String, PackItemState)] = []
            var info: [(String, JSONObject)] = []
            for item in try Row.fetchAll(db, sql: "SELECT * FROM pack_item WHERE packUuid = ? ORDER BY rowid", arguments: [pack]) {
                let uuid: String = item["uuid"]
                confirmed.append(
                    (uuid, PackItemState(kind: item["kind"], name: item["name"], data: try tree(item["data"]), deleted: item["deleted"])))
                if let text = item["info"] as String? { info.append((uuid, try object(text))) }
            }
            var pending: [PendingOp] = []
            var dropped: [(order: Int, op: DroppedOp)] = []
            for read in try Row.fetchAll(db, sql: "SELECT * FROM pack_op_outbox WHERE packUuid = ? ORDER BY localSeq", arguments: [pack]) {
                let op = try object(read["op"])
                let state: String = read["state"]
                if state == Self.dropped {
                    guard let reason = read["reason"] as String? else { throw StoreError("a refused edit without its reason") }
                    dropped.append((read["dropOrder"] ?? 0, DroppedOp(op: op, reason: reason)))
                } else {
                    guard let state = PendingState(rawValue: state) else { throw StoreError("an edit in no state: \(state)") }
                    pending.append(PendingOp(op: op, state: state, seq: state == .acked ? read["seq"] : nil))
                }
            }
            // As written: a batch out stays sent and taken edits acked, for the client to settle after its catch-up. Only the view, which
            // is not stored, is worked out again.
            return PackSessions.withView(
                PackSession(
                    me: me, pack: try object(row["meta"]), members: try array(row["members"]), confirmed: PackItems(confirmed),
                    info: OrderedMap(info), order: try array(row["itemOrder"]).compactMap(\.stringValue), seq: row["seq"],
                    pending: pending, dropped: dropped.sorted { $0.order < $1.order }.map(\.op), readOnly: row["readOnly"],
                    gone: row["gone"], diverged: row["diverged"], view: PackItems([])))
        }
    }

    public func write(_ before: PackSession?, _ after: PackSession, me: Int) async throws {
        guard let uuid = after.uuid else { throw PackSessions.Unreadable() }
        try await writer.write { db in
            let stored = try Row.fetchOne(db, sql: "SELECT userId, openedAt FROM pack WHERE uuid = ?", arguments: [uuid])
            let owner: Int? = stored?["userId"]
            // Compared with `before` only when that is what is stored: this person's copy, written before. Otherwise the session is
            // written whole over whatever is there, another account's copy included (its own fields too, which are not this person's).
            let since = owner == me ? before : nil
            if since == nil, stored != nil {
                try db.execute(sql: "DELETE FROM pack_item WHERE packUuid = ?", arguments: [uuid])
                try db.execute(sql: "DELETE FROM pack_op_outbox WHERE packUuid = ?", arguments: [uuid])
                if owner != me { try db.execute(sql: "DELETE FROM pack_own WHERE packUuid = ?", arguments: [uuid]) }
            }
            if since.map({ packChanged($0, after) }) ?? true {
                // In place, never `REPLACE`, which would delete the row and insert it again: `prune` reads the order packs were stored in.
                try db.execute(
                    sql: """
                        INSERT INTO pack (uuid, userId, meta, members, itemOrder, seq, readOnly, gone, diverged, openedAt)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
                        ON CONFLICT(uuid) DO UPDATE SET userId = excluded.userId, meta = excluded.meta, members = excluded.members,
                        itemOrder = excluded.itemOrder, seq = excluded.seq, readOnly = excluded.readOnly, gone = excluded.gone,
                        diverged = excluded.diverged
                        """,
                    arguments: [
                        uuid, me, JSONTree.object(after.pack).serialized, JSONTree.array(after.members).serialized,
                        JSONTree.array(JSONArray(after.order.map(JSONTree.string))).serialized, after.seq, after.readOnly, after.gone,
                        after.diverged,
                    ])
            }
            try writeItems(db, uuid, since, after)
            try writeOps(db, uuid, me, since, after)
        }
    }

    public func forget(_ pack: String) async throws { try await writer.write { db in try forgetIn(db, pack) } }

    public func owed(_ me: Int) async throws -> [String] {
        try await writer.read { db in
            try String.fetchAll(
                db, sql: "SELECT DISTINCT packUuid FROM pack_op_outbox WHERE userId = ? AND state IN ('queued', 'sent')", arguments: [me])
        }
    }

    public func withDropped(_ me: Int) async throws -> [String] {
        try await writer.read { db in
            try String.fetchAll(
                db, sql: "SELECT DISTINCT packUuid FROM pack_op_outbox WHERE userId = ? AND state = 'dropped'", arguments: [me])
        }
    }

    public func unsentCount(_ me: Int) async throws -> Int {
        try await writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pack_op_outbox WHERE userId = ? AND state != 'acked'", arguments: [me]) ?? 0
        }
    }

    public func touch(_ pack: String, at: Int) async throws {
        try await writer.write { db in try db.execute(sql: "UPDATE pack SET openedAt = ? WHERE uuid = ?", arguments: [at, pack]) }
    }

    public func prune(_ me: Int, keep: Int) async throws {
        try await writer.write { db in
            // The one opened last first; packs opened at the same moment in the order they were first stored.
            let mine = try String.fetchAll(
                db, sql: "SELECT uuid FROM pack WHERE userId = ? ORDER BY openedAt DESC, rowid", arguments: [me])
            for pack in mine.dropFirst(keep) {
                let edits = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pack_op_outbox WHERE packUuid = ?", arguments: [pack])
                if edits == 0 { try forgetIn(db, pack) }
            }
            // Own fields carry no account: those of a pack no longer held (written as it was forgotten) are let go here, so a copy
            // stored later, perhaps another account's, does not start with them. The engine prunes only with no pack open.
            try db.execute(sql: "DELETE FROM pack_own WHERE packUuid NOT IN (SELECT uuid FROM pack)")
        }
    }

    public func own(_ pack: String, item: String) async throws -> JSONObject? {
        try await writer.read { db in
            try String.fetchOne(db, sql: "SELECT own FROM pack_own WHERE packUuid = ? AND itemUuid = ?", arguments: [pack, item]).map(
                object)
        }
    }

    public func putOwn(_ pack: String, item: String, _ own: JSONObject) async throws {
        try await writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO pack_own (packUuid, itemUuid, own) VALUES (?, ?, ?)
                    ON CONFLICT(packUuid, itemUuid) DO UPDATE SET own = excluded.own
                    """, arguments: [pack, item, JSONTree.object(own).serialized])
        }
    }

    private func forgetIn(_ db: Database, _ pack: String) throws {
        try db.execute(sql: "DELETE FROM pack WHERE uuid = ?", arguments: [pack])
        for table in ["pack_item", "pack_op_outbox", "pack_own"] {
            try db.execute(sql: "DELETE FROM \(table) WHERE packUuid = ?", arguments: [pack])
        }
    }

    private func packChanged(_ before: PackSession, _ after: PackSession) -> Bool {
        before.pack !== after.pack || before.members !== after.members || before.order != after.order || before.seq != after.seq
            || before.readOnly != after.readOnly || before.gone != after.gone || before.diverged != after.diverged
    }

    /// Each confirmed item that is not the instance `since` had, or is not stored at all; and away with those the session no longer has
    /// (only a reload drops one: a deleted item otherwise stays, marked deleted).
    private func writeItems(_ db: Database, _ pack: String, _ since: PackSession?, _ after: PackSession) throws {
        var stored: Set<String> = []
        if since != nil {
            stored = Set(try String.fetchAll(db, sql: "SELECT uuid FROM pack_item WHERE packUuid = ?", arguments: [pack]))
        }
        for (uuid, item) in after.confirmed.entries.map({ ($0.key, $0.value) }) {
            let info = after.info[uuid]
            if let since, stored.contains(uuid), since.info[uuid] === info, item.isIdentical(to: since.confirmed[uuid]) { continue }
            try db.execute(
                sql: """
                    INSERT INTO pack_item (packUuid, uuid, kind, name, data, deleted, info) VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(packUuid, uuid) DO UPDATE SET kind = excluded.kind, name = excluded.name, data = excluded.data,
                    deleted = excluded.deleted, info = excluded.info
                    """,
                arguments: [
                    pack, uuid, item.kind, item.name, item.data.serialized, item.deleted, info.map { JSONTree.object($0).serialized },
                ])
        }
        for uuid in stored.subtracting(after.confirmed.keys) {
            try db.execute(sql: "DELETE FROM pack_item WHERE packUuid = ? AND uuid = ?", arguments: [pack, uuid])
        }
    }

    private struct Place: Equatable {
        var state: String
        var reason: String?
        var dropOrder: Int?
        var seq: Int?
    }

    /// Every edit by its client_op_id: those no longer anywhere in the session (confirmed by their event, or kept, or let go) deleted, new
    /// ones inserted in the order they were made (pending's order, which only ever grows at its end, so localSeq keeps it), and one that
    /// moved (sent, acked, refused) changed where it stands, without writing the operation again: it never changes once made, and can
    /// carry a whole item.
    private func writeOps(_ db: Database, _ pack: String, _ me: Int, _ since: PackSession?, _ after: PackSession) throws {
        var stored: [String: Place] = [:]
        if since != nil {
            let rows = try Row.fetchAll(
                db, sql: "SELECT clientOpId, state, reason, dropOrder, seq FROM pack_op_outbox WHERE packUuid = ?", arguments: [pack])
            for row in rows {
                stored[row["clientOpId"]] = Place(state: row["state"], reason: row["reason"], dropOrder: row["dropOrder"], seq: row["seq"])
            }
        }
        // Refused ones in the order they were refused, which is not the order they were made in.
        let wanted =
            after.pending.map { ($0.id, $0.op, Place(state: $0.state.rawValue, seq: $0.state == .acked ? $0.seq : nil)) }
            + after.dropped.enumerated().map { ($1.id, $1.op, Place(state: Self.dropped, reason: $1.reason, dropOrder: $0)) }
        for id in Set(stored.keys).subtracting(wanted.compactMap(\.0)) {
            try db.execute(sql: "DELETE FROM pack_op_outbox WHERE packUuid = ? AND clientOpId = ?", arguments: [pack, id])
        }
        for (id, op, place) in wanted {
            guard let id else { throw StoreError("an edit without its client_op_id") }
            if stored[id] == nil {
                // Two edits of one name break the table's unique index, so the whole write is refused rather than one of them lost.
                try db.execute(
                    sql: """
                        INSERT INTO pack_op_outbox (packUuid, userId, clientOpId, op, state, reason, dropOrder, seq)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [pack, me, id, JSONTree.object(op).serialized, place.state, place.reason, place.dropOrder, place.seq])
            } else if stored[id] != place {
                try db.execute(
                    sql: "UPDATE pack_op_outbox SET state = ?, reason = ?, dropOrder = ?, seq = ? WHERE packUuid = ? AND clientOpId = ?",
                    arguments: [place.state, place.reason, place.dropOrder, place.seq, pack, id])
            }
        }
    }
}

// JSON text as the session holds it: a number exactly as it was written, every object's keys in order.
private func tree(_ text: String) throws -> JSONTree { try JSONTree.parse(text) }
private func object(_ text: String) throws -> JSONObject {
    guard let object = try tree(text).objectValue else { throw StoreError("not a JSON object") }
    return object
}
private func array(_ text: String) throws -> JSONArray {
    guard let array = try tree(text).arrayValue else { throw StoreError("not a JSON list") }
    return array
}
