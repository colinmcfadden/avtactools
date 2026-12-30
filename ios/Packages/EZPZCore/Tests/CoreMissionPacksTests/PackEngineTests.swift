import CoreJS
import CoreMissionPacksTesting
import CoreNetwork
import Testing

@testable import CoreMissionPacks

/// Each pack has one LZ/PZ: LZ HAWK (lz-1, 270) in OP DK (p-1), LZ CROW (lz-2, 180) in OP EAGLE (p-2). Both are Colin's, Sam an editor.
private func set(_ pack: String, _ value: Int) -> JSONObject {
    setHeading(value).setting("item", .string("lz-" + pack.dropFirst(2)))
}

@MainActor
private final class EngineRig {
    let time = HandClock()
    let server: FakePackServer
    let store = GatedStore()
    let library = GatedKeeper()
    var notices: [PackNotice] = []
    var syncs = 0
    private var ids = 0

    init(live: String? = nil) throws {
        server = FakePackServer(liveUrl: live)
        server.person(colin.id, colin.name)
        server.person(sam.id, sam.name)
        for (pack, name, lz, heading) in [("p-1", "OP DK", "LZ HAWK", 270), ("p-2", "OP EAGLE", "LZ CROW", 180)] {
            server.createPack(pack, name, owner: colin.id, members: [(sam.id, "editor")])
            try server.elsewhere(
                pack, colin.id,
                [
                    op(
                        """
                        {"type": "item.create", "item": "lz-\(pack.dropFirst(2))", "kind": "lz", "name": "\(lz)",
                         "data": {"flightData": {"landingHeading": \(heading)}}}
                        """)
                ])
        }
    }

    /// An engine as the app makes one (once per process), over the device's copy and library.
    func engine() -> PackEngine {
        let engine = PackEngine(
            api: server, store: store, keeper: library, requestBackgroundDrain: { self.syncs += 1 }, clock: time.clock,
            newId: {
                self.ids += 1
                return "op-\(self.ids)"
            })
        let said = engine.notices.values()
        Task { [weak self] in for await notice in said { self?.notices.append(notice) } }
        return engine
    }

    /// An engine for Sam with `pack` open and in step.
    func open(_ pack: String = "p-1") async throws -> PackEngine {
        let engine = engine()
        try await engine.enable(sam)
        await engine.openPack(pack)
        await time.settle()
        return engine
    }

    func edit(_ engine: PackEngine, _ pack: String, _ value: Int) async throws {
        #expect(try await engine.edit(pack, [set(pack, value)]) == nil)
        await time.settle()
    }

    func holdNext(_ call: FakePackServer.Call) -> Gate {
        let gate = Gate()
        var waiting = true
        server.onCall = {
            guard $0 == call, waiting else { return }
            waiting = false
            await gate.wait()
        }
        return gate
    }

    func release(_ gate: Gate) async {
        gate.open()
        await time.settle()
    }

    func stored(_ pack: String) -> PackSession? { store.load(pack, me: sam.id) }
    func onServer(_ pack: String) -> Int? { heading(server.data(pack, "lz-\(pack.dropFirst(2))")) }
    func calls(_ start: String) -> Int { server.calls.count { $0.hasPrefix(start) } }

    /// Sam's device holds both packs, with `edits` made there with no signal, and then the app was ended.
    func waiting(_ edits: (String, Int)...) async throws {
        let engine = try await open("p-1")
        await engine.openPack("p-2")
        await time.settle()
        server.offline = true
        for (pack, value) in edits {
            await engine.openPack(pack)
            await time.settle()
            try await edit(engine, pack, value)
        }
        await engine.disable()
        server.offline = false
        await time.advance(1_000)
        syncs = 0
        server.calls = []
        server.attempts = []
    }

    /// A pack of Sam's on the device that the server need not know, opened at `at`.
    func onDevice(_ uuid: String, at: Int, edited: Bool = false) async throws {
        let body = op(
            """
            {"uuid": "\(uuid)", "name": "\(uuid)", "status": "active", "role": "editor", "head_seq": 0, "members": [], "items": []}
            """)
        var session = try PackSessions.open(body, me: sam.id)
        if edited { session = PackSessions.edit(session, [.object(createLz)]) { "q-op" }.session }
        try await store.write(nil, session, me: sam.id)
        store.touch(uuid, at: at)
    }
}

extension PackEngine {
    fileprivate var status: PackStatus? { open.value?.status }
    fileprivate var heading: Int? { CoreMissionPacksTests.heading(open.value?.items.first?.data) }
}

@MainActor @Suite struct PackEngineOpenPack {
    @Test func isWhatTheScreensSeeUntilItIsClosed() async throws {
        let r = try EngineRig()
        let engine = r.engine()
        try await engine.enable(sam)
        await engine.openPack("p-1")
        #expect(engine.open.value?.uuid == "p-1")
        await r.time.settle()
        #expect(engine.status == .polling && engine.open.value?.items.map(\.name) == ["LZ HAWK"])
        await engine.closePack()
        #expect(engine.open.value == nil)
        await r.time.settle()
        #expect(engine.open.value == nil)
    }

    @Test func showsAnEditTheMomentItIsOnTheDevice() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        #expect(try await engine.edit("p-1", [set("p-1", 90)]) == nil)
        #expect(engine.heading == 90)  // what an editor reads straight after its edit returns
    }

    @Test func takesEditsOnlyForItselfAndOnlyWhileSomeoneIsSignedIn() async throws {
        let r = try EngineRig()
        let engine = r.engine()
        await engine.openPack("p-1")
        #expect(engine.open.value == nil)  // nobody signed in for packs: nothing opens
        #expect(try await engine.edit("p-1", [set("p-1", 90)]) == "closed")
        try await engine.enable(sam)
        await engine.openPack("p-1")
        await r.time.settle()
        #expect(try await engine.edit("p-2", [set("p-2", 90)]) == "closed")
        await engine.closePack()
        #expect(try await engine.edit("p-1", [set("p-1", 90)]) == "closed")
        #expect(r.calls("ops ") == 0)
    }

    @Test func openingAnotherClosesItAndItSendsWhatWaits() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        let answer = r.holdNext(.ops)
        try await r.edit(engine, "p-1", 90)
        try await r.edit(engine, "p-1", 95)  // queued behind the batch in flight
        await engine.openPack("p-2")
        await r.time.settle()
        #expect(engine.open.value?.uuid == "p-2")
        #expect(try await engine.edit("p-1", [set("p-1", 99)]) == "closed")
        await r.release(answer)
        #expect(r.onServer("p-1") == 95 && r.stored("p-1")?.pending.isEmpty == true)
        #expect(engine.open.value?.items.map(\.name) == ["LZ CROW"])  // what p-1 did since never shows over it
        r.server.calls = []
        await r.time.advance(60_000)
        #expect(!r.server.calls.contains { $0.contains("p-1") })
        #expect(r.calls("events p-2") > 0)
    }

    @Test func openedAgainWhileStillSendingIsTheSameClient() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        let answer = r.holdNext(.ops)
        try await r.edit(engine, "p-1", 90)
        await engine.closePack()
        await r.time.settle()
        await engine.openPack("p-1")
        await r.time.settle()
        #expect(engine.heading == 90)
        try await r.edit(engine, "p-1", 95)  // behind the batch still in flight, not beside it
        #expect(r.server.batches.count == 1)
        await r.release(answer)
        #expect(r.server.batches.count == 2 && r.onServer("p-1") == 95 && r.calls("pack p-1") == 1)
        #expect(engine.status == .polling && engine.heading == 95)
        r.server.calls = []
        await r.time.advance(3_000)  // and followed again: closing stopped its polls
        #expect(r.server.calls.contains { $0.hasPrefix("events p-1") && $0.hasSuffix("background") })
    }

    @Test func whatIsOpenAndWhereTheyPointAreSaidTogether() async throws {
        let r = try EngineRig(live: ClientRig.live)
        let engine = r.engine()
        try await engine.enable(sam)
        engine.setPointer(30, -80)  // before the pack opened: not its to hear
        engine.setFocusItem(PackItemRef(pack: "p-1", item: "lz-1"))  // but what of it they have open is
        await engine.openPack("p-1")
        await r.time.settle()
        let first = r.server.sockets[0]
        first.welcome(r.server.headSeq("p-1"))
        await r.time.settle()
        func said(_ socket: FakeLive) -> [String?] { socket.presenceSent.map { $0?.text } }
        #expect(said(first) == [#"{"item":"lz-1"}"#])
        engine.setPointer(34.7838249, -84.0822051)
        await r.time.advance(200)
        #expect(said(first).last == #"{"item":"lz-1","at":[34.78382,-84.08221]}"#)
        let count = first.presenceSent.count
        engine.setPointer(34.783821, -84.082209)  // the same place to a metre: not said again
        await r.time.advance(200)
        #expect(first.presenceSent.count == count)
        engine.setPointer(nil, nil)
        await r.time.advance(200)
        #expect(said(first).last == #"{"item":"lz-1"}"#)
        engine.setFocusItem(nil)
        await r.time.advance(200)
        #expect(first.presenceSent.count > count && said(first).last == .some(nil))
        // The next pack hears neither the item of the one before nor where this person pointed in it, until they point again.
        engine.setFocusItem(PackItemRef(pack: "p-1", item: "lz-1"))
        engine.setPointer(35, -85)
        await engine.openPack("p-2")
        await r.time.settle()
        let second = r.server.sockets.last!
        second.welcome(r.server.headSeq("p-2"))
        await r.time.settle()
        #expect(second.presenceSent.isEmpty)
        engine.setPointer(35, -85)
        await r.time.advance(200)
        #expect(said(second).last == #"{"at":[35,-85]}"#)
        engine.setPointer(nil, nil)
        await r.time.advance(200)
        engine.setPointer(-0.0, -0.0)  // never "-0", which JSON would keep
        await r.time.advance(200)
        #expect(said(second).last == #"{"at":[0,0]}"#)
    }

    @Test func openedAgainWhileStillSendingItsStreamIsOpenedAgain() async throws {
        let r = try EngineRig(live: ClientRig.live)
        let engine = try await r.open()
        r.server.sockets[0].welcome(r.server.headSeq("p-1"))
        await r.time.settle()
        #expect(engine.status == .live)
        let answer = r.holdNext(.ops)
        try await r.edit(engine, "p-1", 90)
        await engine.closePack()
        await r.time.settle()
        #expect(!r.server.sockets[0].isOpen)
        await engine.openPack("p-1")
        await r.time.settle()
        #expect(r.server.sockets.count == 2)
        r.server.sockets[1].welcome(r.server.headSeq("p-1"))
        await r.time.settle()
        #expect(engine.status == .live)
        await r.release(answer)
        #expect(r.onServer("p-1") == 90 && r.calls("pack p-1") == 1)
    }

    @Test func aDrainIsOpenedAsTheSameClientWhichThenLoadsThePack() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        let answer = r.holdNext(.ops)
        let batches = r.server.batches.count
        let engine = r.engine()
        try await engine.enable(sam)  // a drain starts for p-1, and its batch goes
        await r.time.settle()
        #expect(r.server.calls == ["ops p-1 base=3 [op-1]"])
        await engine.openPack("p-1")
        await r.time.settle()
        #expect(r.calls("pack p-1") == 1 && engine.heading == 90)  // a drain never takes the pack; opened, it does
        await r.release(answer)
        #expect(r.server.batches.count == batches + 1)  // never sent twice
        #expect(r.stored("p-1")?.pending.isEmpty == true && engine.status == .polling)
    }

    @Test func openedAgainWhileKeepingWhatWasRefusedItIsOpenedAfresh() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        r.server.finish("p-1", by: colin.id)
        try await r.edit(engine, "p-1", 90)  // refused: it waits on the device while the pack is open
        let keeping = Gate()
        r.library.gate = keeping
        await engine.closePack()
        await r.time.settle()  // nothing left to send: keeping it, and the library is slow
        var opened = false
        Task {
            await engine.openPack("p-1")
            opened = true
        }
        await r.time.settle()
        #expect(!opened)  // one client per pack: the next waits for this one to finish
        await r.release(keeping)
        #expect(opened && r.library.inner.records.count == 1 && r.stored("p-1")?.dropped.isEmpty == true)
        #expect(engine.status == .polling && engine.open.value?.readOnly == true && r.calls("pack p-1") == 2)
    }

    @Test(arguments: [true, false]) func pausedForTheAccountItIsAskedAgainWhenOpenedOrEnabledAgain(byOpening: Bool) async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        r.server.setFeature(sam.id, false)
        try await r.edit(engine, "p-1", 90)
        #expect(engine.status == .paused)
        #expect(try await engine.edit("p-1", [set("p-1", 95)]) == "paused")
        r.server.setFeature(sam.id, true)
        if byOpening { await engine.openPack("p-1") } else { try await engine.enable(sam) }
        await r.time.settle()
        #expect(engine.status == .polling && engine.open.value?.uuid == "p-1")
        #expect(r.onServer("p-1") == 90 && r.stored("p-1")?.pending.isEmpty == true)
    }

    @Test func inTheBackItIsNotFollowedButEditsStillGo() async throws {
        let r = try EngineRig()
        let engine = r.engine()
        try await engine.enable(sam)
        engine.foreground(false)
        await engine.openPack("p-1")
        await r.time.advance(10_000)
        #expect(r.calls("events p-1") == 0)
        try await r.edit(engine, "p-1", 90)
        #expect(r.onServer("p-1") == 90)
        engine.foreground(true)
        await r.time.settle()
        #expect(r.calls("events p-1") > 0)
    }
}

@MainActor @Suite struct PackEngineRefusals {
    private func isKept(_ notice: PackNotice?) -> Bool { if case .kept = notice { true } else { false } }

    @Test func whatAPackRefusedIsKeptOnceItIsClosedWithASyncAskedFor() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        r.server.finish("p-1", by: colin.id)
        try await r.edit(engine, "p-1", 90)
        #expect(r.notices == [.dropped(pack: "p-1", count: 1, reasons: ["pack_finished"])])
        #expect(r.library.inner.records.isEmpty && r.syncs == 0)
        await engine.closePack()
        await r.time.settle()
        let kept = r.library.inner.records.first?.version
        #expect(kept?.key == "p-1:lz-1:op-1" && kept?.name == "LZ HAWK (my edits)" && heading(kept?.data) == 90)
        #expect(isKept(r.notices.last) && r.syncs == 1 && r.stored("p-1")?.dropped.isEmpty == true)
    }

    @Test func canBeKeptOrLetGoWhileOpenAndOnlyForTheOpenPack() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        r.server.finish("p-1", by: colin.id)
        try await r.edit(engine, "p-1", 90)
        #expect(await engine.keepDropped("p-2") == nil)
        #expect(try await engine.discardDropped("p-2") == 0)
        #expect(r.stored("p-1")?.dropped.count == 1)
        let syncs = r.syncs
        let told = await engine.keepDropped("p-1")
        #expect(told?.count == 1 && isKept(told?.first) && r.syncs == syncs + 1)
        #expect(r.stored("p-1")?.dropped.isEmpty == true)

        r.server.reopen("p-1", by: colin.id)
        await r.time.advance(3_000)  // the poll hears it is open again
        #expect(engine.open.value?.readOnly == false)
        r.server.finish("p-1", by: colin.id)
        try await r.edit(engine, "p-1", 95)
        #expect(try await engine.discardDropped("p-1") == 1)
        await engine.closePack()
        await r.time.settle()
        #expect(r.library.inner.records.count == 1)  // let go is let go: nothing kept at the close
    }

    @Test func leftWhenTheAppEndedItIsKeptAtTheNextEnableOnceWhateverFails() async throws {
        let r = try EngineRig()
        let first = try await r.open()
        r.server.finish("p-1", by: colin.id)
        try await r.edit(first, "p-1", 90)
        await first.disable()  // ended with the pack open: still on the device
        #expect(r.store.withDropped(sam.id) == ["p-1"])
        func again() async throws {
            let engine = r.engine()
            try await engine.enable(sam)
            await r.time.settle()
            await engine.disable()
        }
        r.library.inner.failNext = 1  // the library cannot be written
        try await again()
        #expect(r.library.inner.records.isEmpty && r.store.withDropped(sam.id) == ["p-1"])
        // Kept, then the app is ended before the device lets the edits go: kept again under the same key, one record.
        r.store.failing = [{ before, after in before?.dropped.isEmpty == false && after.dropped.isEmpty }]
        try await again()
        #expect(r.library.inner.records.count == 1 && r.store.withDropped(sam.id) == ["p-1"])
        try await again()
        #expect(r.library.inner.calls.count == 3)  // failed, kept, kept again: one record
        #expect(r.library.inner.records.map(\.version.key) == ["p-1:lz-1:op-1"] && r.store.withDropped(sam.id).isEmpty)
        #expect(r.notices.contains(where: isKept))
    }
}

@MainActor @Suite struct PackEngineAccounts {
    @Test func disabledItGivesNothingUpAndOnlyTheSameAccountSendsWhatWaits() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        r.server.offline = true
        try await r.edit(engine, "p-1", 90)
        await engine.disable()
        #expect(engine.open.value == nil && engine.me.value == nil)
        #expect(try await engine.unsentCount() == 0)
        r.server.offline = false
        await r.time.advance(60_000)
        #expect(r.calls("ops p-1") == 0 && r.stored("p-1")?.waiting == ["op-1 queued"])

        try await engine.enable(colin)  // someone else signs in here
        await r.time.advance(60_000)
        #expect(try await engine.unsentCount() == 0)
        #expect(r.calls("ops p-1") == 0 && r.stored("p-1")?.waiting == ["op-1 queued"])

        try await engine.enable(sam)  // Sam again: what waits goes
        await r.time.settle()
        #expect(engine.me.value == sam && r.onServer("p-1") == 90 && r.stored("p-1")?.pending.isEmpty == true)
    }

    @Test func enabledForAnotherAccountWhatTheFirstWasDoingStops() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        let held = r.holdNext(.ops)  // Sam's batch out, held before the server looks at it
        try await r.edit(engine, "p-1", 90)
        #expect(try await engine.unsentCount() == 1)
        r.server.signedIn = colin.id
        try await engine.enable(colin)
        await r.time.settle()
        #expect(engine.open.value == nil && engine.me.value == colin)
        await r.release(held)
        r.server.calls = []
        await r.time.advance(60_000)
        #expect(r.server.calls.isEmpty)  // nothing more is asked or sent for Sam
        #expect(r.stored("p-1")?.waiting == ["op-1 sent"] && r.store.load("p-1", me: colin.id) == nil)
    }

    @Test func enabledItDrainsEveryPackWithEditsWaiting() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90), ("p-1", 95), ("p-2", 45))
        let (engine, sockets) = (r.engine(), r.server.sockets.count)
        try await engine.enable(sam)
        await r.time.settle()
        #expect(r.server.calls.sorted() == ["ops p-1 base=3 [op-1, op-2]", "ops p-2 base=3 [op-3]"])
        #expect(r.onServer("p-1") == 95 && r.onServer("p-2") == 45)
        #expect(r.server.sockets.count == sockets && engine.open.value == nil)
    }

    @Test func enabledWithNothingRunningItForgetsThePacksOpenedLongestAgo() async throws {
        let r = try EngineRig()
        for n in 1...12 { try await r.onDevice("q-\(n)", at: n * 1_000, edited: n == 1) }
        r.server.offline = true  // q-1's edit is not sent, so it still holds it
        let engine = r.engine()
        try await engine.enable(sam)
        await r.time.settle()
        #expect((1...12).filter { r.stored("q-\($0)") != nil } == [1] + Array(3...12))
    }

    // A pack opened for the first time is on the device only once its first load is written: noted as opened before that, it would keep
    // no time at all, and pruning would forget the newest packs first.
    @Test func notesAPackAsOpenedOnceItIsOnTheDevice() async throws {
        let r = try EngineRig()
        for n in 3...11 { r.server.createPack("p-\(n)", "OP \(n)", owner: colin.id, members: [(sam.id, "editor")]) }
        let engine = r.engine()
        try await engine.enable(sam)
        for n in 1...11 {
            await r.time.advance(1_000)
            let loading = r.holdNext(.pack)  // the pack comes a moment later, as over a network
            await engine.openPack("p-\(n)")
            await r.time.settle()
            await r.release(loading)
        }
        await engine.disable()
        try await r.engine().enable(sam)  // nothing running: the ten opened last are kept
        #expect((1...11).filter { r.stored("p-\($0)") != nil } == Array(2...11))
    }

    @Test func notesTheOpenPackAsOpenedAgain() async throws {
        let r = try EngineRig()
        await r.time.advance(1_000)
        let engine = try await r.open()  // opened at 1 s
        for n in 1...10 { try await r.onDevice("q-\(n)", at: 1_000 + n) }
        await r.time.advance(1_000)
        await engine.openPack("p-1")  // still open, opened again: the latest of them all
        await r.time.settle()
        await engine.disable()
        try await r.engine().enable(sam)
        #expect(r.stored("p-1") != nil && (1...10).filter { r.stored("q-\($0)") != nil } == Array(2...10))
    }

    // A client writes only what changed, so a pack pruned under one would come back in part. Pruning waits for an enable with none.
    @Test func enabledAgainWhileAPackIsOpenItForgetsNothingAClientHolds() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        for n in 1...10 { try await r.onDevice("q-\(n)", at: 1_000_000 + n) }
        try await engine.enable(sam)
        await r.time.settle()
        #expect(r.stored("p-1") != nil)
        try await r.edit(engine, "p-1", 90)
        #expect(r.onServer("p-1") == 90)
    }

    @Test func theConnectionBackReachesAPackStillSending() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        r.server.offline = true
        let engine = r.engine()
        try await engine.enable(sam)  // p-1's edit goes with a drain, which cannot get through
        await r.time.advance(3_000)  // tried again at 1 and 3 s: the next try is at 8 s
        r.server.offline = false
        engine.wake()
        await r.time.settle()
        #expect(r.onServer("p-1") == 90)  // at once
    }

    @Test func comingToTheFrontReachesAPackStillSending() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        let answer = r.holdNext(.ops)
        let engine = r.engine()
        engine.foreground(false)
        try await engine.enable(sam)  // in the back: p-1's drain starts there, its batch held in flight
        await r.time.settle()
        engine.foreground(true)
        await engine.openPack("p-1")
        await r.time.settle()
        await r.release(answer)
        r.server.calls = []
        await r.time.advance(3_000)
        #expect(r.server.calls.contains { $0.hasPrefix("events p-1") && $0.hasSuffix("background") })
    }
}

@MainActor @Suite struct PackEngineDrain {
    /// A drain under way, and what it came to once it is over.
    private final class Running {
        var outcome: DrainOutcome?
    }

    private func drain(_ r: EngineRig, _ engine: PackEngine) async -> Running {
        let running = Running()
        Task { running.outcome = try? await engine.drainAll(sam) }
        await r.time.settle()
        return running
    }

    @Test func sendsWhatWaitsInEveryPackAndKeepsWhatWasRefused() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90), ("p-2", 45))
        r.server.finish("p-2", by: colin.id)
        let engine = r.engine()  // a process the app did not start: nobody enabled
        #expect(try await engine.drainAll(sam) == .done)
        #expect(r.server.calls.sorted() == ["ops p-1 base=3 [op-1]", "ops p-2 base=3 [op-2]"])  // nothing loaded, nothing polled
        #expect(r.onServer("p-1") == 90 && r.onServer("p-2") == 180)
        #expect(r.library.inner.records.map(\.version.name) == ["LZ CROW (my edits)"])
        #expect(heading(r.library.inner.records.first?.version.data) == 45)
        #expect(r.store.owed(sam.id).isEmpty && r.store.withDropped(sam.id).isEmpty && engine.me.value == nil)
    }

    @Test func leavesTheOpenPackToItsOwnClient() async throws {
        let r = try EngineRig()
        let engine = try await r.open()
        let answer = r.holdNext(.ops)
        try await r.edit(engine, "p-1", 90)
        #expect(await drain(r, engine).outcome == .done)  // not waited for: the open client sends it
        await r.release(answer)
        #expect(r.onServer("p-1") == 90 && engine.status == .polling)
    }

    @Test func waitsForWhatItFoundSendingAndForAPackClosedMeanwhile() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-2", 45))
        let p2 = r.holdNext(.ops)
        let engine = try await r.open("p-1")  // p-2's drain starts too, and its batch is held in flight
        let p1 = r.holdNext(.ops)
        try await r.edit(engine, "p-1", 90)  // the open client's batch, held in flight too
        let running = await drain(r, engine)
        #expect(running.outcome == nil)
        await engine.closePack()  // p-1 drains now too, and the drain waits for it
        await r.release(p2)
        #expect(r.onServer("p-2") == 45 && running.outcome == nil)
        await r.release(p1)
        #expect(running.outcome == .done && r.onServer("p-1") == 90 && r.store.owed(sam.id).isEmpty)
    }

    @Test func saysRetryWhenWhatWasRefusedCouldNotBeKept() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        r.server.finish("p-1", by: colin.id)
        r.library.inner.failNext = 1
        let engine = r.engine()
        #expect(try await engine.drainAll(sam) == .retry)
        #expect(r.store.withDropped(sam.id) == ["p-1"] && r.library.inner.records.isEmpty)
        #expect(try await engine.drainAll(sam) == .done)
        #expect(r.library.inner.records.count == 1 && r.store.withDropped(sam.id).isEmpty)
    }

    // Waiting out the client's own pauses would hold the background run for its whole minute, and the library's sync after it.
    @Test func saysRetryAtTheFirstTryThatCannotReachTheServer() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        r.server.offline = true
        let engine = r.engine()
        #expect(await drain(r, engine).outcome == .retry)  // with no time passing
        #expect(r.server.attempts == ["ops p-1 base=3 [op-1]"] && r.stored("p-1")?.waiting == ["op-1 queued"])
        await r.time.advance(60_000)
        #expect(r.server.attempts.count == 1)  // nobody follows them after the drain
        #expect(r.syncs == 1)  // and the sync is asked to come back
    }

    @Test func saysRetryAtOnceWhenTheServerIsDownAndTheNextTrySendsIt() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90), ("p-2", 45))
        r.server.failNext(.ops, r.server.refusal(503, "unavailable"))
        let engine = r.engine()
        #expect(await drain(r, engine).outcome == .retry)  // one pack sent, the other met the server down
        #expect(r.store.owed(sam.id).count == 1)
        #expect(await drain(r, engine).outcome == .done)
        #expect(r.onServer("p-1") == 90 && r.onServer("p-2") == 45)
    }

    @Test func waitsForAPackWhoseNextTryIsOnItsWay() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        r.server.offline = true
        let engine = r.engine()
        try await engine.enable(sam)  // p-1's drain cannot get through, and tries again in 1 s
        await r.time.settle()
        r.server.offline = false
        let held = r.holdNext(.ops)
        await r.time.advance(1_000)  // tried again, and held in flight
        let running = await drain(r, engine)
        #expect(running.outcome == nil)
        await r.release(held)
        #expect(running.outcome == .done && r.onServer("p-1") == 90)
    }

    @Test func saysRetryWhenTheCatchUpABatchOutNeedsCannotReachTheServer() async throws {
        let r = try EngineRig()
        let first = try await r.open()
        _ = r.holdNext(.ops)
        try await r.edit(first, "p-1", 90)
        await first.disable()  // ended with the batch out: on the device as sent
        r.server.offline = true
        let engine = r.engine()
        #expect(await drain(r, engine).outcome == .retry)
        #expect(r.stored("p-1")?.waiting == ["op-1 sent"])  // to be confirmed or sent again, later
        r.server.offline = false
        #expect(await drain(r, engine).outcome == .done)
        #expect(r.onServer("p-1") == 90 && r.stored("p-1")?.pending.isEmpty == true)
    }

    @Test func saysPausedWhenOnlyTheAccountCanLetWhatWaitsGo() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        r.server.setFeature(sam.id, false)
        #expect(try await r.engine().drainAll(sam) == .paused)
        #expect(r.stored("p-1")?.waiting == ["op-1 queued"] && r.stored("p-1")?.dropped.isEmpty == true)
        #expect(r.library.inner.calls.isEmpty)
    }

    @Test func withSomeoneElseSignedInItSendsNothing() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        let engine = r.engine()
        try await engine.enable(colin)
        await r.time.settle()
        #expect(try await engine.drainAll(sam) == .paused)
        #expect(r.server.calls.isEmpty && r.stored("p-1")?.waiting == ["op-1 queued"])
    }

    @Test func aStoreThatCannotBeWrittenLeavesABatchToTheNextTry() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        // Taking the batch out fails, as a full disk would: nothing is sent until it is written.
        r.store.failing = [{ _, after in after.pending.contains { $0.state == .sent } }]
        let engine = r.engine()
        #expect(await drain(r, engine).outcome == .retry)
        #expect(r.calls("ops p-1") == 0)
        #expect(await drain(r, engine).outcome == .done)
        #expect(r.onServer("p-1") == 90)
    }

    @Test func aDrainPastItsTimeLeavesTheRestForLater() async throws {
        let r = try EngineRig()
        try await r.waiting(("p-1", 90))
        _ = r.holdNext(.ops)  // the server never answers
        let running = await drain(r, r.engine())
        #expect(running.outcome == nil)
        await r.time.advance(60_000)
        #expect(running.outcome == .retry && r.stored("p-1")?.waiting == ["op-1 sent"])
    }
}
