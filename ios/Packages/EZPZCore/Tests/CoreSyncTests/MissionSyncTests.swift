import CoreJS
import CoreNetwork
import CoreSync
import CoreSyncTesting
import Foundation
import Synchronization
import Testing

/// A server that is the fake but for the calls a test replaces.
struct Wrapped: SyncApi {
    let server: FakeServer
    var fetch: (@Sendable (RecordKind, Int) async throws -> Data)?
    var create: (@Sendable (LocalRecord) async throws -> Remote)?

    func create(_ record: LocalRecord, key: String, file: FilePart?) async throws -> Remote {
        if let create { return try await create(record) }
        return try await server.create(record, key: key, file: file)
    }
    func update(_ record: LocalRecord, baseRevision: Int, key: String, file: FilePart?) async throws -> Remote {
        try await server.update(record, baseRevision: baseRevision, key: key, file: file)
    }
    func delete(_ record: LocalRecord, baseRevision: Int?, key: String) async throws {
        try await server.delete(record, baseRevision: baseRevision, key: key)
    }
    func changes(since: Int) async throws -> ChangeFeed { try await server.changes(since: since) }
    func fetchFile(_ kind: RecordKind, serverId: Int) async throws -> Data {
        if let fetch { return try await fetch(kind, serverId) }
        return try await server.fetchFile(kind, serverId: serverId)
    }
    func copyFromConflict(_ kind: RecordKind, _ server: JSONObject) -> ServerCopy? { serverCopyOf(kind, server) }
}

/// What a mission's file adds to sync, beyond the scenarios every kind runs: Android's `MissionSyncTest`.
struct MissionSyncTests {
    let kind = RecordKind.mission
    let server = FakeServer()
    let store = InMemorySyncStore()
    let a: Device
    let b: Device

    init() {
        a = Device("A", api: server, store: store)
        b = Device("B", api: server)
    }

    func text(_ data: Data?) -> String? { data.map { String(decoding: $0, as: UTF8.self) } }

    @Test func aMissionGoesUpWithItsFileUnderTheNameItWasSentAs() async throws {
        try await a.make(kind, "GOAT", "one")
        await a.sync()
        let held = try #require(await server.live(kind).first)
        #expect(text(held.file) == "msnx:one")
        #expect(held.fileName == "one.msnx")
    }

    @Test func aCreateWhoseAnswerWasLostIsRepeatedWithTheSameFile() async throws {
        try await a.make(kind, "GOAT", "one")
        await server.set { $0.loseAnswers = 1 }
        await a.sync()
        await a.sync()
        #expect(await server.live(kind).count == 1)
        #expect(text(await server.live(kind).first?.file) == "msnx:one")
    }

    @Test func anEditWhileASendIsUnansweredGoesOnTopAfterwards() async throws {
        let made = try await a.make(kind, "GOAT", "one")
        await a.sync()
        try await a.change(kind, made.uuid, tag: "two")
        await server.set { $0.loseAnswers = 1 }
        await a.sync()
        try await a.change(kind, made.uuid, tag: "three")
        await a.sync()
        #expect(text(await server.live(kind).first?.file) == "msnx:three")
        #expect(await server.live(kind).count == 1)
        #expect(try await a.outbox().isEmpty)
        #expect(try await a.fileTag(kind, made.uuid) == "three")
    }

    @Test func aFileNothingRefersToIsLetGo() async throws {
        let made = try await a.make(kind, "GOAT", "one")
        let first = try #require(try await a.record(kind, made.uuid)?.file)
        await a.sync()
        try await a.change(kind, made.uuid, tag: "two")
        await a.sync()
        #expect(try await store.transaction { try $0.blob(first.id) } == nil)
        #expect(store.blobCount == 1)
    }

    @Test func deletingAMissionLetsItsFileGo() async throws {
        let made = try await a.make(kind, "GOAT", "one")
        await a.sync()
        try await a.repository.delete(kind, made.uuid)
        await a.sync()
        #expect(store.blobCount == 0)
    }

    @Test func aMissionHeldAtThatRevisionIsNotDownloadedAgain() async throws {
        try await a.make(kind, "GOAT", "one")
        await a.sync()
        await b.sync()
        #expect(await server.downloads == 1)
        await b.sync()
        await a.sync()  // A pulls its own record back: the same revision, so no file
        #expect(await server.downloads == 1)
    }

    @Test func aRecordWithChangesHereIsNotOverwrittenAndItsNewerFileIsNotFetched() async throws {
        let made = try await a.make(kind, "GOAT", "one")
        await a.sync()
        await b.sync()
        let before = await server.downloads
        try await b.change(kind, made.uuid, tag: "mine")
        await server.editElsewhere(kind, made.uuid, data: content(kind, "theirs"), file: Data("msnx:theirs".utf8))
        await server.set { $0.failName = ("GOAT", ApiError(status: 400, code: "refused", message: "refused")) }
        await b.sync()
        #expect(await server.downloads == before)
        #expect(try await b.fileTag(kind, made.uuid) == "mine")
    }

    @Test func aConflictBringsTheServersFileOntoTheRecordAndKeepsMineOnTheCopy() async throws {
        let made = try await a.make(kind, "GOAT", "start")
        await a.sync()
        await b.sync()
        try await a.change(kind, made.uuid, tag: "from A")
        await a.sync()
        try await b.change(kind, made.uuid, tag: "from B")
        let copy = try #require(await b.sync().conflicts.first).copy
        #expect(try await b.fileTag(kind, made.uuid) == "from A")
        #expect(try await b.fileTag(kind, copy) == "from B")
        await a.sync()
        #expect(try await a.fileTag(kind, copy) == "from B")  // the copy's file reached the server and the other device
    }

    @Test func aDownloadThatFailsOfflineStopsThePullAndTheNextSyncTriesAgain() async throws {
        try await a.make(kind, "GOAT", "one")
        await a.sync()
        let fail = Mutex(true)
        let server = self.server
        let flaky = Wrapped(
            server: server,
            fetch: { kind, id in
                if fail.withLock({ $0 }) { throw ApiError.network("dropped", requestMayHaveBeenSent: true) }
                return try await server.fetchFile(kind, serverId: id)
            })
        let c = Device("C", api: flaky)
        #expect(await c.sync().stopped == .offline)
        #expect(try await c.repository.records(kind).isEmpty, "the record is not held without its file")
        fail.withLock { $0 = false }
        #expect(await c.sync().stopped == nil)
        let uuid = try #require(try await c.repository.records(kind).first).uuid
        #expect(try await c.fileTag(kind, uuid) == "one")
    }

    @Test func aMissionGoneByTheTimeItsFileIsAskedForIsSkipped() async throws {
        try await a.make(kind, "GOAT", "one")
        try await a.make(.lz, "HAWK", "x")
        await a.sync()
        let c = Device("C", api: Wrapped(server: server, fetch: { _, _ in throw ApiError(status: 404, message: "Not found") }))
        #expect(await c.sync().stopped == nil)
        #expect(try await c.repository.records(kind).isEmpty)
        #expect(try await c.names(.lz) == ["HAWK"])
    }

    @Test func aMissionWhoseFileWentMissingWaitsForThePerson() async throws {
        let made = try await a.repository.create(
            kind, name: "GOAT", data: content(kind, "x"), file: FilePart(name: "x.msnx", bytes: Data("msnx:x".utf8)))
        try await a.store.transaction { tx in
            var record = try tx.record(.mission, made.uuid)!
            record.file = FileRef(id: String(repeating: "0", count: 64), name: "x.msnx")  // a file the store does not hold
            try tx.put(record)
        }
        let report = await a.sync()
        #expect(report.blocked.count == 1)
        #expect(report.blocked.first?.lastError?.contains("not on the device") == true)
    }

    @Test func aCreateAnswered404KeepsItsIdentityAndWaits() async throws {
        let c = Device("C", api: Wrapped(server: server, create: { _ in throw ApiError(status: 404, message: "Not found") }))
        try await c.make(.lz, "CROW", "y")
        let before = try await c.names(.lz)
        let first = await c.sync()
        #expect(first.stopped == .serverError(status: 404))
        await c.sync()
        await c.sync()
        #expect(try await c.names(.lz) == before)
        #expect(try await c.repository.records(.lz).count == 1)  // not one more each time
        #expect(try await c.outbox().count == 1)
        #expect(first.recreated.isEmpty)
    }
}
