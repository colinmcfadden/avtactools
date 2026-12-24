import CoreJS
import CoreNetwork
import CoreSyncTesting
import Foundation
import Synchronization
import Testing

@testable import CoreSync

/// What the real server will not do on demand: lose an answer after applying the write, refuse one record for good, end the session
/// in the middle of a queue, land an edit while a push is in flight. Android's `SyncFailureTest`.
struct SyncFailureTests {
    let kind = RecordKind.lz
    func lz(_ tag: String) -> JSONObject { content(.lz, tag) }

    let server = FakeServer()
    let a: Device
    let b: Device

    init() {
        a = Device("A", api: server)
        b = Device("B", api: server)
    }

    func note(_ r: FakeServer.Rec?) -> String? { r?.data["note"]?.stringValue }
    func liveOne() async throws -> FakeServer.Rec { try #require(await server.live(kind).first) }

    /// A hook that runs once.
    func once(_ op: String, _ work: @escaping @Sendable () async -> Void) async {
        let done = Mutex(false)
        await server.set {
            $0.onWrite = { got in
                guard got == op,
                    !done.withLock({
                        let was = $0; $0 = true; return was
                    })
                else { return }
                await work()
            }
        }
    }

    // MARK: Sending only

    @Test func sendingOnlyPushesAndLearnsNothingNewAndWaitsItsTurn() async throws {
        try await b.repository.create(kind, name: "CROW", data: lz("elsewhere"))
        await b.sync()
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        let before = await server.log.count
        let report = await a.engine.send()
        #expect(report.pushed == 1)
        #expect(await server.log.dropFirst(before).allSatisfy { !$0.hasPrefix("changes") }, "nothing pulled")
        #expect(try await a.record(kind, made.uuid)?.status == .synced)
        #expect(try await a.names(kind) == ["HAWK"])  // CROW is not brought down

        let held = AsyncStream<Void>.makeStream()
        try await a.repository.edit(kind, made.uuid, name: "HAWK 2")
        await server.set { $0.onWrite = { _ in for await _ in held.stream { break } } }
        let syncing = Task { await a.sync() }
        while await !server.log.contains(where: { $0.hasPrefix("update") }) { await Task.yield() }
        #expect(await a.engine.send().skipped)
        await server.set { $0.onWrite = nil }
        held.continuation.yield()
        _ = await syncing.value
    }

    // MARK: No signal

    @Test func noSignalKeepsTheQueueAndTheNextSyncSendsIt() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await server.set { $0.offlineWrites = 1 }
        let report = await a.sync()
        #expect(report.stopped == .offline)
        #expect(await server.log.allSatisfy { !$0.hasPrefix("changes") }, "no signal: no pull is tried")
        #expect(try await a.outbox().count == 1)
        #expect(try await a.outbox().first?.attempts == 0)  // it never left, so it is not counted as tried
        #expect(try await a.record(kind, made.uuid)?.status == .pending)

        #expect(await a.sync().stopped == nil)
        #expect(try await a.outbox().isEmpty)
        #expect(await server.live(kind).map(\.name) == ["HAWK"])
    }

    @Test func aRecordMadeAndDeletedWithNoSignalIsThrownAway() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await server.set { $0.offlineWrites = 3 }
        await a.sync()
        await a.sync()
        try await a.repository.delete(kind, made.uuid)
        #expect(try await a.outbox().isEmpty)
        await a.sync()
        #expect(await server.records.isEmpty)
    }

    // MARK: An answer that never arrived

    @Test func aCreateWhoseAnswerWasLostIsRepeatedAndMakesOneRecord() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await server.set { $0.loseAnswers = 1 }
        #expect(await a.sync().stopped == .offline)
        #expect(await server.records.count == 1)  // it reached the server
        #expect(try await a.outbox().first?.attempts == 1)  // and this device knows it may have

        #expect(await a.sync().stopped == nil)
        #expect(await server.live(kind).count == 1)
        #expect(try await a.record(kind, made.uuid)?.serverId != nil)
        #expect(try await a.record(kind, made.uuid)?.status == .synced)
        let creates = await server.log.filter { $0.hasPrefix("create") }
        #expect(creates.count == 2)
        #expect(creates[0] == creates[1])  // the same key: the same write, not a second
    }

    @Test func afterALostCreateAnswerTheNewerContentGoesUp() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("first"))
        await server.set { $0.loseAnswers = 1 }
        await a.sync()
        try await a.repository.edit(kind, made.uuid, data: lz("second"))
        await a.sync()
        #expect(note(try await liveOne()) == "second")
        #expect(try await a.outbox().isEmpty)
        let writes = await server.log.filter { $0.hasPrefix("create") || $0.hasPrefix("update") }
        #expect(writes.count == 3)
        #expect(writes[0] == writes[1])  // the repeat is the same create
        #expect(writes[2].hasPrefix("update"))
    }

    @Test func anUpdateWhoseAnswerWasLostIsRepeatedUnderTheSameKey() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "HAWK 2")
        await server.set { $0.loseAnswers = 1 }
        #expect(await a.sync().stopped == .offline)
        #expect(await a.sync().stopped == nil)
        #expect(try await liveOne().revision == 2)  // one bump
        let updates = await server.log.filter { $0.hasPrefix("update") }
        #expect(updates.count == 2)
        #expect(updates[0] == updates[1])
        #expect(try await a.record(kind, made.uuid)?.status == .synced)
    }

    @Test func aDeleteWhoseAnswerWasLostIsRepeatedAndTheRecordDoesNotComeBack() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await a.sync()
        try await a.repository.delete(kind, made.uuid)
        await server.set { $0.loseAnswers = 1 }
        await a.sync()
        await a.sync()
        #expect(await server.live(kind).isEmpty)
        #expect(try await a.store.transaction { try $0.record(.lz, made.uuid) } == nil)
        await b.sync()
        #expect(try await b.names(kind).isEmpty)
    }

    @Test func aRecordDeletedWhileItsCreateMayBeOnTheServerDoesNotComeBack() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await server.set { $0.loseAnswers = 1 }
        await a.sync()
        try await a.repository.delete(kind, made.uuid)
        #expect(try await a.outbox().map(\.operation) == [.create, .delete])
        #expect(try await a.record(kind, made.uuid) == nil)  // hidden at once
        await a.sync()
        #expect(await server.live(kind).isEmpty)
        #expect(try await a.store.transaction { try $0.record(.lz, made.uuid) } == nil)
        await b.sync()
        #expect(try await b.names(kind).isEmpty)
    }

    @Test func afterALostUpdateAnswerTheFirstWriteIsSettledBeforeTheSecond() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "v2")
        await server.set { $0.loseAnswers = 1 }
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "v3")

        let report = await a.sync()
        #expect(report.conflicts.isEmpty, "this device must not conflict with its own earlier write")
        #expect(await server.live(kind).map(\.name) == ["v3"])
        #expect(try await liveOne().revision == 3)
        let updates = await server.log.filter { $0.hasPrefix("update") }.map { $0.split(separator: " ") }
        #expect(updates.count == 3)
        #expect(updates[0] == updates[1])
        #expect(updates[1][3] == "base=1")
        #expect(updates[1][4] != updates[2][4], "different content must not reuse a key")
        #expect(updates[2][3] == "base=2")
        #expect(try await a.record(kind, made.uuid)?.status == .synced)
    }

    @Test func aDeleteAfterALostUpdateAnswerSettlesTheUpdateFirst() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "v2")
        await server.set { $0.loseAnswers = 1 }
        await a.sync()
        try await a.repository.delete(kind, made.uuid)
        #expect(try await a.outbox().map(\.operation) == [.update, .delete])
        let report = await a.sync()
        #expect(report.restored.isEmpty)
        #expect(await server.live(kind).isEmpty)
        #expect(try await a.store.transaction { try $0.record(.lz, made.uuid) } == nil)
    }

    @Test func aCreateThatFindsTheRecordEditedOnTheServerKeepsTheConflict() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("mine"))
        await server.set { $0.loseAnswers = 1 }
        await a.sync()  // applied, answer lost
        await server.editElsewhere(kind, made.uuid, name: "WEB EDIT", data: lz("web"))
        let report = await a.sync()
        #expect(report.conflicts.count == 1)
        #expect(try await a.record(kind, made.uuid)?.name == "WEB EDIT")
        #expect(await server.live(kind).count == 2)  // the web's version, and mine kept beside it
    }

    // MARK: Edits that land while a push is in flight

    @Test func anEditMadeWhileAPushIsInFlightIsNotLost() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        let a = self.a
        let kind = self.kind
        await once("create") { _ = try? await a.repository.edit(kind, made.uuid, data: content(.lz, "while sending")) }
        await a.sync()
        #expect(tagOf(kind, try await a.record(kind, made.uuid)) == "while sending")
        #expect(note(try await liveOne()) == "while sending")
        #expect(try await liveOne().revision == 2)
        #expect(try await a.record(kind, made.uuid)?.status == .synced)
        #expect(try await a.outbox().isEmpty)
    }

    @Test func anUpdateThatFinishesAfterAnotherEditLeavesTheNewerEditQueued() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "v2")
        let a = self.a
        let kind = self.kind
        await once("update") { _ = try? await a.repository.edit(kind, made.uuid, name: "v3") }
        await a.sync()
        #expect(try await a.record(kind, made.uuid)?.name == "v3")
        #expect(try await a.record(kind, made.uuid)?.status == .synced)  // the loop sent v3 as well
        #expect(try await liveOne().name == "v3")
        #expect(try await liveOne().revision == 3)
    }

    @Test func aRecordDeletedWhileItsUpdateIsInFlightStaysDeleted() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "v2")
        let a = self.a
        let kind = self.kind
        await once("update") { try? await a.repository.delete(kind, made.uuid) }
        await a.sync()
        #expect(try await a.record(kind, made.uuid) == nil)
        #expect(await server.live(kind).isEmpty)
    }

    // MARK: Refusals and failures

    @Test func aRecordRefusedForGoodWaitsAndTheRestOfTheQueueGoesOn() async throws {
        try await a.repository.create(kind, name: "BAD", data: lz("x"))
        try await a.repository.create(kind, name: "GOOD", data: lz("y"))
        try await a.repository.create(kind, name: "ALSO GOOD", data: lz("z"))
        await server.set { $0.failName = ("BAD", ApiError(status: 400, code: "invalid", message: "That is not allowed.")) }
        let report = await a.sync()
        #expect(report.stopped == nil)
        #expect(report.pushed == 2)
        #expect(Set(await server.live(kind).map(\.name)) == ["GOOD", "ALSO GOOD"])
        #expect(report.blocked.count == 1)
        #expect(report.blocked.first?.lastError == "That is not allowed.")
        #expect(report.blocked.first?.blocked == true)

        // It is not sent again until the person (or a fix) releases it.
        let creates = await server.log.count { $0.hasPrefix("create") }
        await a.sync()
        #expect(await server.log.count { $0.hasPrefix("create") } == creates)
        #expect(try await a.outbox().count == 1)
        await server.set { $0.failName = nil }
        #expect(try await a.engine.retryBlocked() == 1)
        await a.sync()
        #expect(await server.live(kind).count == 3)
        #expect(try await a.outbox().isEmpty)
    }

    @Test func aBlockedEditHoldsBackLaterEditsToTheSameRecordOnly() async throws {
        let bad = try await a.repository.create(kind, name: "BAD", data: lz("x"))
        let good = try await a.repository.create(kind, name: "GOOD", data: lz("y"))
        await a.sync()
        try await a.repository.edit(kind, bad.uuid, name: "BAD 2")
        try await a.repository.edit(kind, good.uuid, name: "GOOD 2")
        await server.set { $0.failName = ("BAD 2", ApiError(status: 400, code: "invalid", message: "no")) }
        await a.sync()
        #expect(await server.byUuid(kind, good.uuid).name == "GOOD 2")
        #expect(await server.byUuid(kind, bad.uuid).name == "BAD")
    }

    @Test func anEndedSessionStopsTheSyncWithNothingLost() async throws {
        try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await server.set {
            $0.failAll = .sessionEnded(.sessionEnded, code: "refresh_reuse_detected", message: "This session has expired.")
        }
        let report = await a.sync()
        #expect(report.stopped == .sessionEnded(code: "refresh_reuse_detected"))
        #expect(await server.log.allSatisfy { !$0.hasPrefix("changes") })
        #expect(try await a.outbox().count == 1)
        #expect(try await a.outbox().first?.attempts == 0)
        await server.set { $0.failAll = nil }
        #expect(await a.sync().stopped == nil)  // after signing in again
        #expect(await server.live(kind).count == 1)
    }

    @Test func tooManyRequestsAndAnUnclearedGateStopTheSyncAndSayWhy() async throws {
        try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await server.set { $0.failAll = ApiError(.rateLimited(retryAfterSeconds: 30), status: 429, message: "Slow down.") }
        #expect(await a.sync().stopped == .rateLimited(retryAfterSeconds: 30))
        await server.set { $0.failAll = ApiError(.affiliationRequired, status: 403, code: "affiliation_required", message: "Required.") }
        #expect(await a.sync().stopped == .affiliationRequired)
        #expect(try await a.outbox().count == 1)
        #expect(try await a.outbox().first?.attempts == 0)  // refused before being looked at: not an attempt
    }

    @Test func aServerErrorStopsThePushButThePullStillRuns() async throws {
        await server.createElsewhere(kind, "web-1", name: "FROM THE WEB", data: lz("w"))
        try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await server.set { $0.failName = ("HAWK", ApiError(status: 503, message: "Service Unavailable")) }
        let report = await a.sync()
        #expect(report.stopped == .serverError(status: 503))
        #expect(try await a.outbox().count == 1)
        #expect(report.pulled == 1)
        #expect(try await a.names(kind).contains("FROM THE WEB"))
    }

    @Test func aCreateThatNeverLeftIsSentAsTheRecordIsNow() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("first"))
        await server.set { $0.offlineWrites = 1 }
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "HAWK 2", data: lz("second"))
        await a.sync()
        let only = try await liveOne()
        #expect(only.name == "HAWK 2")
        #expect(only.revision == 1)  // one write, with the newer content
    }

    @Test func editingARecordTheServerHasNotSeenLeavesOneCreate() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("first"))
        try await a.repository.edit(kind, made.uuid, name: "HAWK 2")
        try await a.repository.edit(kind, made.uuid, name: "HAWK 3")
        #expect(try await a.outbox().map(\.operation) == [.create])
        await a.sync()
        #expect(try await liveOne().name == "HAWK 3")
        #expect(try await liveOne().revision == 1)
    }

    @Test func aRecordTheServerRefusedToCreateCanSimplyBeDeleted() async throws {
        let made = try await a.repository.create(kind, name: "BAD", data: lz("x"))
        await server.set { $0.failName = ("BAD", ApiError(status: 400, code: "invalid", message: "That is not allowed.")) }
        #expect(await a.sync().blocked.count == 1)
        try await a.repository.delete(kind, made.uuid)
        #expect(try await a.outbox().isEmpty)
        #expect(try await a.store.transaction { try $0.record(.lz, made.uuid) } == nil)
        await server.set { $0.failName = nil }
        await a.sync()
        #expect(await server.records.isEmpty)
    }

    @Test func aFeedEntryOlderThanWhatThisDeviceHasDoesNotRollBack() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "HAWK 2")
        await a.sync()
        #expect(try await a.record(kind, made.uuid)?.baseRevision == 2)
        await server.editElsewhere(kind, made.uuid)
        await server.set {
            $0.feedTransform = { page in
                page.map {
                    var c = $0
                    c.revision = 1
                    c.name = "OLD NAME"
                    return c
                }
            }
        }
        await a.sync()
        #expect(try await a.record(kind, made.uuid)?.name == "HAWK 2")
        #expect(try await a.record(kind, made.uuid)?.baseRevision == 2)
    }

    @Test func editedHereAndDeletedThereIsFoundByAPullToo() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("start"))
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "mine", data: lz("mine"))
        await server.deleteElsewhere(kind, made.uuid)
        await server.set { $0.failName = ("mine", ApiError(status: 503, message: "down")) }  // the push cannot go: the pull finds out
        let report = await a.sync()
        let fresh = try #require(report.recreated[made.uuid])
        #expect(try await a.record(kind, made.uuid) == nil)
        #expect(try await a.record(kind, fresh)?.name == "mine")
        #expect(try await a.outbox().count == 1)
        await server.set { $0.failName = nil }
        await a.sync()
        #expect(await server.live(kind).map(\.name) == ["mine"])
    }

    // MARK: Pulling

    @Test func aPullNeverOverwritesARecordWithChangesOfItsOwn() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("start"))
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "mine", data: lz("mine"))
        await server.editElsewhere(kind, made.uuid, name: "theirs", data: lz("theirs"))
        await server.set { $0.failName = ("mine", ApiError(status: 503, message: "down")) }
        await a.sync()
        let kept = try #require(try await a.record(kind, made.uuid))
        #expect(kept.name == "mine")
        #expect(tagOf(kind, kept) == "mine")
        #expect(kept.baseRevision == 1)  // still based on what it was edited from

        await server.set { $0.failName = nil }  // the server comes back: the conflict is found and kept
        let report = await a.sync()
        #expect(report.conflicts.count == 1)
        #expect(try await a.record(kind, made.uuid)?.name == "theirs")
    }

    @Test func aLongFeedIsReadPageByPage() async throws {
        await server.set { $0.pageSize = 2 }
        for i in 0..<5 { await server.createElsewhere(kind, "web-\(i)", name: "LZ \(i)", data: lz("\(i)")) }
        let report = await b.sync()
        #expect(report.pulled == 5)
        #expect(try await b.names(kind).count == 5)
        #expect(await server.log.filter { $0.hasPrefix("changes") } == ["changes 0", "changes 2", "changes 4"])
        #expect(await b.sync().pulled == 0)
    }

    @Test func aChangeOfAKindThisEngineDoesNotHandleIsPassedOver() async throws {
        await server.addForeignChange(type: "route", kind: "mission")  // a mission with no file this engine could fetch
        await server.addForeignChange(type: "a-collection-from-a-newer-server")
        await server.createElsewhere(kind, "web-1", name: "LZ", data: lz("x"))
        let report = await b.sync()
        #expect(try await b.names(kind) == ["LZ"])
        #expect(try await b.names(.route).isEmpty)
        #expect(report.pulled == 3)
        #expect(await b.sync().pulled == 0)
    }

    @Test func aPointSetMadeOnTheWebArrivesAsABareListAndIsHeldAsADocument() async throws {
        let points = JSONTree.array([
            .object(
                JSONObject([
                    ("id", .string("lps-0")), ("name", .string("BLUE 1")), ("lat", .number(34.5)), ("lon", .number(-84.2)),
                    ("aFieldFromANewerRelease", .bool(true)),
                ]))
        ])
        await server.createElsewhere(.pointSet, "web-p1", name: "NORTH GA", data: JSONObject([("points", points)]))
        await b.sync()
        #expect(try await b.names(.pointSet) == ["NORTH GA"])
        #expect(try await b.record(.pointSet, "web-p1")?.data["points"] == points)
    }

    @Test func anOwnChangeComingBackInTheFeedIsNotAppliedTwice() async throws {
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await a.sync()
        try await a.repository.edit(kind, made.uuid, name: "HAWK 2")
        await a.sync()
        let record = try #require(try await a.record(kind, made.uuid))
        #expect(record.baseRevision == 2)
        #expect(record.status == .synced)
        #expect(await a.sync().pushed == 0)
    }

    @Test func aDeletionOfARecordNeverSeenHereIsNothing() async throws {
        await server.createElsewhere(kind, "web-1", name: "LZ", data: lz("x"))
        await server.deleteElsewhere(kind, "web-1")
        #expect(await a.sync().pulled == 1)
        #expect(try await a.names(kind).isEmpty)
    }

    // MARK: Running

    @Test func onlyOneSyncRunsAtATime() async throws {
        try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        let inFlight = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        await server.set {
            $0.onWrite = { _ in
                inFlight.continuation.yield()
                for await _ in release.stream { break }
            }
        }
        let first = Task { await a.sync() }
        for await _ in inFlight.stream { break }
        let second = await a.sync()
        #expect(second.skipped)
        #expect(second.pushed == 0)
        release.continuation.yield()
        #expect(await first.value.pushed == 1)
        #expect(!(await a.sync().skipped))
    }

    @Test func changesArePushedInTheOrderTheyWereMade() async throws {
        for name in ["ONE", "TWO", "THREE"] { try await a.repository.create(kind, name: name, data: lz(name)) }
        await a.sync()
        #expect(await server.records.sorted { $0.serverId < $1.serverId }.map(\.name) == ["ONE", "TWO", "THREE"])
    }

    // MARK: The repository and the store

    @Test func aRecordThatIsNotThereCannotBeEditedAndDeletingNothingIsNothing() async throws {
        await #expect(throws: StoreError.self) { try await a.repository.edit(kind, "nope", name: "x") }
        try await a.repository.delete(kind, "nope")
        let made = try await a.repository.create(kind, name: "HAWK", data: lz("one"))
        await a.sync()
        try await a.repository.delete(kind, made.uuid)
        await #expect(throws: StoreError.self) { try await a.repository.edit(kind, made.uuid, name: "x") }
    }

    @Test func theStoreUndoesATransactionThatFails() async throws {
        let store = InMemorySyncStore()
        try await store.transaction { tx in
            try tx.put(LocalRecord(kind: .lz, uuid: "one", serverId: nil, baseRevision: nil, name: "one", data: JSONObject()))
            try tx.setCursor(5)
        }
        await #expect(throws: StoreError.self) {
            try await store.transaction { tx in
                try tx.remove(.lz, "one")
                try tx.put(LocalRecord(kind: .lz, uuid: "two", serverId: nil, baseRevision: nil, name: "two", data: JSONObject()))
                try tx.enqueue(OutboxEntry(kind: .lz, uuid: "two", operation: .create))
                try tx.setCursor(9)
                throw StoreError("half way")
            }
        }
        let (uuids, outbox, cursor) = try await store.transaction { tx in
            (try tx.records(.lz).map(\.uuid), try tx.outbox().count, try tx.cursor())
        }
        #expect(uuids == ["one"])
        #expect(outbox == 0)
        #expect(cursor == 5)
    }

    @Test func aConflictCopysNameFitsTheServersColumn() async throws {
        let engine = SyncEngine(api: server, store: InMemorySyncStore(), deviceLabel: "iPhone", now: { Device.fixedNow }, zone: .gmt)
        let name = engine.copyName(String(repeating: "W", count: 98) + "😀😀")
        #expect(name.unicodeScalars.count == maxName)
        #expect(name.hasSuffix(" (from iPhone, 14:32)"))
    }

    @Test func retriesBackOffFromFiveSecondsToFifteenMinutes() {
        #expect(RetryPolicy.delaySeconds(failures: 0) == 5)
        #expect(RetryPolicy.delaySeconds(failures: 1) == 10)
        #expect(RetryPolicy.delaySeconds(failures: 2) == 20)
        #expect(RetryPolicy.delaySeconds(failures: 20) == 900)
        #expect(RetryPolicy.delaySeconds(failures: 1_000) == 900)
        #expect(RetryPolicy.delaySeconds(failures: 0, jitter: 1) == 6)
        #expect(RetryPolicy.delaySeconds(failures: 0, jitter: -3) == 5)
    }
}
