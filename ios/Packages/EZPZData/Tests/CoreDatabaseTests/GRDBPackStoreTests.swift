import CoreJS
import CoreMissionPacks
import CoreMissionPacksTesting
import CoreSync
import GRDB
import Testing

@testable import CoreDatabase

/// Mission packs with every device's copy in SQLite: the rules every store keeps, and how packs behave between people and devices.
@MainActor @Suite struct GRDBPackStoreTests {
    @Test(arguments: PackStoreContract.cases) func theStoreKeepsTheContract(_ rule: PackStoreContract.Case) async throws {
        try await rule.run(AppDatabase().packStore)
    }

    @Test(arguments: PackScenarioBook.all) func scenario(_ scenario: PackScenario) async throws {
        try await scenario.run(FakePackEnv(stores: { try AppDatabase().packStore }))
    }

    private func session(_ note: String) throws -> PackSession {
        let body = """
            {"uuid": "p-1", "name": "OP DK", "role": "owner", "status": "active", "head_seq": 3, "members": [], "items": [
              {"uuid": "lz-1", "kind": "lz", "name": "LZ HAWK", "data": {"n": 2.50, "note": "\(note)"}},
              {"uuid": "lz-2", "kind": "lz", "name": "LZ DOVE", "data": {"b": 1, "a": null}}]}
            """
        return try PackSessions.open(JSONTree.parse(body).objectValue!, me: 1)
    }

    @Test func onlyWhatChangedIsWritten() async throws {
        let database = try AppDatabase()
        let first = try session("dry")
        try await database.packStore.write(nil, first, me: 1)
        // A row this store does not know was changed stands: it is not rewritten because another one was.
        try await database.writer.write { try $0.execute(sql: "UPDATE pack_item SET name = 'UNTOUCHED' WHERE uuid = 'lz-2'") }
        let event = try JSONTree.parse(
            """
            {"seq": 4, "type": "patch", "item": "lz-1", "path": [], "value": {"note": "wet"}, "status": "applied", "actor": {"id": 2}}
            """
        ).objectValue!
        let after = PackSessions.receive(first, [event]).session
        #expect(after.seq == 4)
        try await database.packStore.write(first, after, me: 1)
        let back = try #require(try await database.packStore.load("p-1", me: 1))
        #expect(back.seq == 4 && back.confirmed["lz-2"]?.name == "UNTOUCHED")
        #expect(back.confirmed["lz-1"]?.data.serialized == after.confirmed["lz-1"]?.data.serialized)
        #expect(back.confirmed["lz-2"]?.data.serialized == #"{"b":1,"a":null}"#)
    }

    @Test func anItemOfSeveralMegabytesComesBack() async throws {
        let store = try AppDatabase().packStore
        let big = String(repeating: "é", count: 3_000_000)
        try await store.write(nil, session(big), me: 1)
        #expect(try await store.load("p-1", me: 1)?.confirmed["lz-1"]?.data["note"]?.stringValue?.utf16.count == 3_000_000)
    }

    @Test func anotherAccountIsToldOfPackEditsAndAWipeTakesThem() async throws {
        let database = try AppDatabase()
        try await database.accountScope.claim(1)
        let op = try JSONTree.parse(#"{"type": "patch", "item": "lz-1", "path": [], "value": {"a": 1}, "client_op_id": "op-1"}"#)
            .objectValue!
        var edited = try session("dry")
        edited.pending = [PendingOp(op: op, state: .queued)]
        try await database.packStore.write(nil, edited, me: 1)
        #expect(try await database.accountScope.ownership(2) == .someoneElses(unsyncedChanges: 1))
        try await database.accountScope.wipe()
        #expect(try await database.packStore.load("p-1", me: 1) == nil)
        #expect(try await database.packStore.unsentCount(1) == 0)
    }

    /// A database made before mission packs is brought up to date where it stands.
    @Test func aDatabaseFromBeforePacksIsMigrated() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "sync")
        try queue.write { try $0.execute(sql: "INSERT INTO sync_state (`key`, value) VALUES ('cursor', 7)") }
        try AppDatabase.migrator.migrate(queue, upTo: "packs")
        #expect(try queue.read { try Int.fetchOne($0, sql: "SELECT value FROM sync_state") } == 7)
        try AppDatabase.migrator.migrate(queue)
        let (cursor, packs) = try queue.read { db in
            (
                try Int.fetchOne(db, sql: "SELECT value FROM sync_state WHERE `key` = 'cursor'"),
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pack")
            )
        }
        // The documents' migration forgets the cursor, so the documents passed over before it are pulled.
        #expect(cursor == nil && packs == 0)
    }
}
