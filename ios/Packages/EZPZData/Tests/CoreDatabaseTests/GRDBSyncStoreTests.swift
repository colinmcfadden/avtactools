import CoreJS
import CoreSync
import CoreSyncTesting
import CoreTesting
import Foundation
import GRDB
import Testing

@testable import CoreDatabase

/// The tables are Room's: the same names, columns, types, keys and indexes as `android/core-data/schemas/.../5.json` says Android's
/// are, compared through SQLite's own description of each (`PRAGMA table_info`, `index_list`, `index_info`), not by text.
struct SchemaTests {
    func describe(_ db: Database, _ table: String) throws -> [String] {
        var out = try Row.fetchAll(db, sql: "PRAGMA table_info(`\(table)`)").map { row -> String in
            let name: String = row["name"]
            let type: String = row["type"]
            let notNull: Int = row["notnull"]
            let pk: Int = row["pk"]
            return "column \(name) \(type) notnull=\(notNull) pk=\(pk)"
        }
        for index in try Row.fetchAll(db, sql: "PRAGMA index_list(`\(table)`)") {
            let name: String = index["name"]
            let unique: Int = index["unique"]
            let columns = try Row.fetchAll(db, sql: "PRAGMA index_info(`\(name)`)").map { $0["name"] as String }
            out.append("index \(name.hasPrefix("sqlite_autoindex") ? "(key)" : name) unique=\(unique) \(columns)")
        }
        return out.sorted()
    }

    @Test func theTablesAreRooms() throws {
        let schema = try Fixtures.repositoryBytes("android/core-data/schemas/app.ezpztac.data.EzpzDatabase/5.json")
        let entities = try JSONTree.parse(utf8: schema)["database"]!["entities"]!.arrayValue!
        let room = try DatabaseQueue()
        let tables = ["record", "outbox", "sync_state", "blob", "pack", "pack_item", "pack_op_outbox", "pack_own"]
        try room.write { db in
            for entity in entities {
                let name = entity["tableName"]!.stringValue!
                guard tables.contains(name) else { continue }
                try db.execute(sql: entity["createSql"]!.stringValue!.replacingOccurrences(of: "${TABLE_NAME}", with: name))
                for index in entity["indices"]?.arrayValue ?? JSONArray() {
                    try db.execute(sql: index["createSql"]!.stringValue!.replacingOccurrences(of: "${TABLE_NAME}", with: name))
                }
            }
        }
        let ours = try AppDatabase()
        for table in tables {
            let theirs = try room.read { try describe($0, table) }
            let mine = try ours.writer.read { try describe($0, table) }
            #expect(!theirs.isEmpty, "Room has no \(table)")
            #expect(mine == theirs, "\(table)")
        }
    }
}

/// The scenarios with every device's records in GRDB, against the fake server: what shows the GRDB store and the in-memory one agree.
struct GRDBScenarios {
    @Test(arguments: ScenarioBook.cases)
    func scenario(_ c: ScenarioCase) async throws {
        try await c.run(FakeEnv(store: { try! AppDatabase().syncStore }))
    }
}

/// Why the scenarios agree: Android's `RoomSyncStoreTest`.
struct GRDBSyncStoreTests {
    let database: AppDatabase
    var store: GRDBSyncStore { database.syncStore }
    init() throws { database = try AppDatabase() }

    func record(_ uuid: String, _ name: String = "x", data: JSONObject = JSONObject()) -> LocalRecord {
        LocalRecord(kind: .lz, uuid: uuid, serverId: nil, baseRevision: nil, name: name, data: data)
    }

    @Test func recordsKeepTheOrderTheyWereMadeInThroughAnEdit() async throws {
        try await store.transaction { tx in
            for uuid in ["c", "a", "b"] { try tx.put(record(uuid)) }
            try tx.put(record("c", "edited"))
        }
        #expect(try await store.transaction { try $0.records(.lz).map(\.uuid) } == ["c", "a", "b"])
        #expect(try await store.transaction { try $0.record(.lz, "c")?.name } == "edited")
    }

    @Test func aTransactionThatFailsChangesNothing() async throws {
        try await store.transaction { tx in
            try tx.put(record("one"))
            try tx.setCursor(5)
        }
        await #expect(throws: StoreError.self) {
            try await store.transaction { tx in
                try tx.remove(.lz, "one")
                try tx.put(record("two"))
                try tx.enqueue(OutboxEntry(kind: .lz, uuid: "two", operation: .create))
                try tx.setCursor(9)
                throw StoreError("half way")
            }
        }
        let state = try await store.transaction { tx in (try tx.records(.lz).map(\.uuid), try tx.outbox().count, try tx.cursor()) }
        #expect(state.0 == ["one"])
        #expect(state.1 == 0)
        #expect(state.2 == 5)
    }

    @Test func anOutboxNumberIsNeverGivenTwice() async throws {
        let first = try await store.transaction { try $0.enqueue(OutboxEntry(kind: .lz, uuid: "a", operation: .create)) }
        try await store.transaction { try $0.dequeue(first.seq) }
        let second = try await store.transaction { try $0.enqueue(OutboxEntry(kind: .lz, uuid: "b", operation: .create)) }
        #expect(second.seq > first.seq)
    }

    @Test func aDocumentComesBackExactlyAsItWasWritten() async throws {
        let text = #"{"schema":2,"rotor":14.0,"big":12345678901234567890,"nested":{"é":[1,null,"x"]},"0":true}"#
        let data = try #require(try JSONTree.parse(utf8: Data(text.utf8)).objectValue)
        try await store.transaction { try $0.put(record("a", data: data)) }
        let back = try #require(try await store.transaction { try $0.record(.lz, "a") })
        #expect(JSONTree.object(back.data).serialized == JSONTree.object(data).serialized)
        #expect(JSONTree.object(back.data).serialized.contains("14.0"))  // a literal keeps its text
    }

    @Test func aSendInProgressIsKeptWhole() async throws {
        let attempt = Attempt(
            key: "k", version: 3, baseRevision: 2, name: "HAWK", data: JSONObject([("note", .string("sent"))]),
            file: FileRef(id: "abc", name: "a.msnx"))
        let entry = try await store.transaction { tx in
            try tx.putBlob("abc", Data("bytes".utf8))
            return try tx.enqueue(OutboxEntry(kind: .mission, uuid: "m", operation: .update, sent: attempt, attempts: 2, lastError: "e"))
        }
        let back = try #require(try await store.transaction { try $0.outbox().first })
        #expect(back == entry)
        #expect(try await store.transaction { try $0.blob("abc") } == Data("bytes".utf8))  // a send in progress keeps its file
    }

    @Test func aFileNothingRefersToIsDroppedAsTheTransactionEnds() async throws {
        try await store.transaction { tx in
            try tx.putBlob("kept", Data("1".utf8))
            try tx.putBlob("loose", Data("2".utf8))
            var r = record("a")
            r.file = FileRef(id: "kept", name: "a.msnx")
            try tx.put(r)
        }
        #expect(try await store.transaction { try $0.blob("kept") } != nil)
        #expect(try await store.transaction { try $0.blob("loose") } == nil)
    }

    @Test func updatingAnEntryThatIsGoneIsRefused() async throws {
        await #expect(throws: StoreError.self) {
            try await store.transaction { try $0.update(OutboxEntry(seq: 99, kind: .lz, uuid: "x", operation: .create)) }
        }
    }

    @Test func theDeviceBelongsToOneAccount() async throws {
        let scope = database.accountScope
        #expect(try await scope.ownership(7) == .unclaimed)
        try await scope.claim(7)
        #expect(try await scope.ownership(7) == .yours)
        try await SyncRepository(store: store).create(.lz, name: "HAWK", data: JSONObject())
        #expect(try await scope.ownership(8) == .someoneElses(unsyncedChanges: 1))
        await #expect(throws: StoreError.self) { try await scope.claim(8) }
        try await scope.wipe()
        #expect(try await scope.ownership(8) == .unclaimed)
        #expect(try await store.transaction { try $0.records(.lz) }.isEmpty)
        try await scope.claim(8)
        #expect(try await scope.ownership(8) == .yours)
    }

    @Test func aDatabaseOnDiskOpensAgainWithWhatItHeld() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ezpz-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "ezpz.sqlite").path
        try await AppDatabase(path: path).syncStore.transaction { try $0.put(record("kept")) }
        #expect(try await AppDatabase(path: path).syncStore.transaction { try $0.record(.lz, "kept") } != nil)
    }
}
