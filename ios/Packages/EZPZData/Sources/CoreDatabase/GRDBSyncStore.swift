import CoreJS
import CoreSync
import Foundation
import GRDB

/// The sync engine's store in SQLite: Android's `RoomSyncStore`. A transaction is one GRDB write, so it is atomic and excludes every
/// other; a file no record and no send in progress refers to is dropped as it ends.
public struct GRDBSyncStore: SyncStore {
    let writer: any DatabaseWriter

    init(_ writer: any DatabaseWriter) { self.writer = writer }

    public func transaction<T: Sendable>(_ block: @Sendable (any SyncTransaction) throws -> T) async throws -> T {
        try await writer.write { db in
            let result = try block(Tx(db: db))
            try db.execute(
                sql: """
                    DELETE FROM blob WHERE id NOT IN (SELECT fileId FROM record WHERE fileId IS NOT NULL)
                    AND id NOT IN (SELECT sentFileId FROM outbox WHERE sentFileId IS NOT NULL)
                    """)
            return result
        }
    }

    static let recordColumns =
        "kind, uuid, serverId, baseRevision, name, data, dirty, deleted, localVersion, conflictOf, fileId, fileName, updatedAt"
    static let outboxColumns =
        "seq, kind, uuid, operation, sentKey, sentVersion, sentBaseRevision, sentName, sentData, sentFileId, sentFileName, attempts, lastError, blocked"

    struct Tx: SyncTransaction {
        let db: Database

        func record(_ kind: RecordKind, _ uuid: String) throws -> LocalRecord? {
            try Row.fetchOne(db, sql: "SELECT \(recordColumns) FROM record WHERE kind = ? AND uuid = ?", arguments: [kind.rawValue, uuid])
                .map(Self.record)
        }

        func records(_ kind: RecordKind) throws -> [LocalRecord] {
            try Row.fetchAll(db, sql: "SELECT \(recordColumns) FROM record WHERE kind = ? ORDER BY rowid", arguments: [kind.rawValue])
                .map(Self.record)
        }

        /// Insert or update **in place**: a `REPLACE` would delete the row and insert a new one, moving an edited record to the end.
        func put(_ r: LocalRecord) throws {
            try db.execute(
                sql: """
                    INSERT INTO record (\(recordColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(kind, uuid) DO UPDATE SET serverId = excluded.serverId, baseRevision = excluded.baseRevision,
                    name = excluded.name, data = excluded.data, dirty = excluded.dirty, deleted = excluded.deleted,
                    localVersion = excluded.localVersion, conflictOf = excluded.conflictOf, fileId = excluded.fileId,
                    fileName = excluded.fileName, updatedAt = excluded.updatedAt
                    """,
                arguments: [
                    r.kind.rawValue, r.uuid, r.serverId, r.baseRevision, r.name, JSONTree.object(r.data).serialized, r.dirty, r.deleted,
                    r.localVersion, r.conflictOf, r.file?.id, r.file?.name, r.updatedAt,
                ])
        }

        func remove(_ kind: RecordKind, _ uuid: String) throws {
            try db.execute(sql: "DELETE FROM record WHERE kind = ? AND uuid = ?", arguments: [kind.rawValue, uuid])
        }

        func outbox() throws -> [OutboxEntry] {
            try Row.fetchAll(db, sql: "SELECT \(outboxColumns) FROM outbox ORDER BY seq").map(Self.entry)
        }

        func entryFor(_ kind: RecordKind, _ uuid: String, _ operation: SyncOperation) throws -> OutboxEntry? {
            try Row.fetchOne(
                db, sql: "SELECT \(outboxColumns) FROM outbox WHERE kind = ? AND uuid = ? AND operation = ?",
                arguments: [kind.rawValue, uuid, operation.rawValue]
            ).map(Self.entry)
        }

        func enqueue(_ entry: OutboxEntry) throws -> OutboxEntry {
            // AUTOINCREMENT: a number once used is never given again, even after its entry is gone.
            try db.execute(
                sql: """
                    INSERT INTO outbox (kind, uuid, operation, sentKey, sentVersion, sentBaseRevision, sentName, sentData, sentFileId,
                    sentFileName, attempts, lastError, blocked) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: Self.arguments(entry))
            var added = entry
            added.seq = db.lastInsertedRowID
            return added
        }

        func update(_ entry: OutboxEntry) throws {
            var args = Self.arguments(entry)
            args += [entry.seq]
            try db.execute(
                sql: """
                    UPDATE outbox SET kind = ?, uuid = ?, operation = ?, sentKey = ?, sentVersion = ?, sentBaseRevision = ?, sentName = ?,
                    sentData = ?, sentFileId = ?, sentFileName = ?, attempts = ?, lastError = ?, blocked = ? WHERE seq = ?
                    """, arguments: args)
            if db.changesCount == 0 { throw StoreError("no such entry") }
        }

        func dequeue(_ seq: Int64) throws { try db.execute(sql: "DELETE FROM outbox WHERE seq = ?", arguments: [seq]) }

        func cursor() throws -> Int { try Int.fetchOne(db, sql: "SELECT value FROM sync_state WHERE `key` = 'cursor'") ?? 0 }

        func setCursor(_ cursor: Int) throws {
            try db.execute(sql: "INSERT OR REPLACE INTO sync_state (`key`, value) VALUES ('cursor', ?)", arguments: [cursor])
        }

        func blob(_ id: String) throws -> Data? { try Data.fetchOne(db, sql: "SELECT bytes FROM blob WHERE id = ?", arguments: [id]) }

        func putBlob(_ id: String, _ bytes: Data) throws {
            try db.execute(sql: "INSERT OR IGNORE INTO blob (id, bytes) VALUES (?, ?)", arguments: [id, bytes])
        }

        static func arguments(_ e: OutboxEntry) -> StatementArguments {
            [
                e.kind.rawValue, e.uuid, e.operation.rawValue, e.sent?.key, e.sent?.version, e.sent?.baseRevision, e.sent?.name,
                e.sent.map { JSONTree.object($0.data).serialized }, e.sent?.file?.id, e.sent?.file?.name, e.attempts, e.lastError,
                e.blocked,
            ]
        }

        static func object(_ text: String?) throws -> JSONObject {
            guard let text, let object = try JSONTree.parse(utf8: Data(text.utf8)).objectValue else {
                throw StoreError("a stored document is not a JSON object")
            }
            return object
        }

        static func record(_ row: Row) throws -> LocalRecord {
            guard let kind = RecordKind(rawValue: row["kind"]) else { throw StoreError("a stored record of an unknown kind") }
            let fileId: String? = row["fileId"]
            return LocalRecord(
                kind: kind, uuid: row["uuid"], serverId: row["serverId"], baseRevision: row["baseRevision"], name: row["name"],
                data: try object(row["data"]), dirty: row["dirty"], deleted: row["deleted"], localVersion: row["localVersion"],
                conflictOf: row["conflictOf"], file: fileId.map { FileRef(id: $0, name: row["fileName"] ?? "") },
                updatedAt: row["updatedAt"])
        }

        static func entry(_ row: Row) throws -> OutboxEntry {
            guard let kind = RecordKind(rawValue: row["kind"]), let operation = SyncOperation(rawValue: row["operation"]) else {
                throw StoreError("a stored change of an unknown kind")
            }
            let key: String? = row["sentKey"]
            let fileId: String? = row["sentFileId"]
            let sent = try key.map { key in
                Attempt(
                    key: key, version: row["sentVersion"] ?? 0, baseRevision: row["sentBaseRevision"], name: row["sentName"] ?? "",
                    data: try object(row["sentData"]), file: fileId.map { FileRef(id: $0, name: row["sentFileName"] ?? "") })
            }
            return OutboxEntry(
                seq: row["seq"], kind: kind, uuid: row["uuid"], operation: operation, sent: sent, attempts: row["attempts"],
                lastError: row["lastError"], blocked: row["blocked"])
        }
    }
}

/// Whose plans the database holds: the `owner` row of `sync_state`, as Room's `AccountScope`.
public struct GRDBAccountScope: AccountScope {
    let writer: any DatabaseWriter
    init(_ writer: any DatabaseWriter) { self.writer = writer }

    public func ownership(_ userId: Int) async throws -> Ownership {
        try await writer.read { db in
            guard let owner = try Int.fetchOne(db, sql: "SELECT value FROM sync_state WHERE `key` = 'owner'") else { return .unclaimed }
            if owner == userId { return .yours }
            // What wiping would lose: the library's changes not sent, and pack edits no pack has taken.
            let changes = "SELECT (SELECT COUNT(*) FROM outbox) + (SELECT COUNT(*) FROM pack_op_outbox WHERE state != 'acked')"
            return .someoneElses(unsyncedChanges: try Int.fetchOne(db, sql: changes) ?? 0)
        }
    }

    public func claim(_ userId: Int) async throws {
        try await writer.write { db in
            let owner = try Int.fetchOne(db, sql: "SELECT value FROM sync_state WHERE `key` = 'owner'")
            guard owner == nil || owner == userId else { throw StoreError("this device's data belongs to another account; wipe it first") }
            try db.execute(sql: "INSERT OR REPLACE INTO sync_state (`key`, value) VALUES ('owner', ?)", arguments: [userId])
        }
    }

    public func wipe() async throws {
        try await writer.write { db in
            for table in ["record", "outbox", "blob", "sync_state", "pack", "pack_item", "pack_op_outbox", "pack_own"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
        }
    }
}
