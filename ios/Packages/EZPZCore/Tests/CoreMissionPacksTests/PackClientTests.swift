import CoreJS
import CoreMissionPacksTesting
import CoreNetwork
import Testing

@testable import CoreMissionPacks

/// The client that keeps one pack in step with the server, on a clock moved by hand, against the fake server, stream, copy and library.
/// The first suites are the web's packClient.test.js, case for case; where the apps differ on purpose the case says so. The rest is what
/// only a device does.
@MainActor @Suite struct PackClientOpening {
    @Test func fetchesAtOnceWhenAsked() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.announces = false
        try r.server.elsewhere(
            "p-1", colin.id, [op(#"{"type": "item.create", "item": "ps-1", "kind": "pointset", "name": "PTS", "data": [{"id": "a"}]}"#)])
        client.refresh()
        await r.time.settle()
        #expect(r.server.calls.last == "events p-1 since=3")
        #expect(client.state.items.map(\.uuid) == ["lz-1", "ps-1"])
    }

    @Test func loadsItAndOpensTheStreamForThePersonSignedIn() async throws {
        let r = try ClientRig()
        let client = await r.start()
        #expect(r.server.calls == ["pack p-1"])
        #expect(r.socket.url == ClientRig.live && r.socket.user == sam.id)
        #expect(client.status == .polling)  // until the stream says welcome
        await r.welcome()
        #expect(client.status == .live)
        #expect(client.state.items.map(\.name) == ["LZ HAWK"])
        await r.time.advance(10_000)
        #expect(r.server.calls == ["pack p-1"])  // no polling while live
    }

    @Test func catchesUpWhenThePackMovedOnBeforeTheWelcome() async throws {
        let r = try ClientRig()
        let client = await r.start()
        try r.server.elsewhere("p-1", colin.id, [setHeading(90), setHeading(95)])
        await r.welcome()
        #expect(r.eventCalls == ["events p-1 since=3"])
        #expect(client.heading == 95)
    }

    @Test func pollsWhereThereIsNoStreamAndNotInTheBack() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        #expect(r.server.sockets.isEmpty)
        await r.time.advance(3_000)
        #expect(r.eventCalls == ["events p-1 since=3 background"])  // waits behind an analysis on the server
        client.foreground(false)
        await r.time.advance(6_000)
        #expect(r.eventCalls.count == 1)
    }

    @Test func saysWhenThePackIsNotThereToOpen() async throws {
        let r = try ClientRig()
        let client = await r.start("p-2")
        #expect(client.status == .gone)
        #expect(r.notices == [.gone(pack: "p-2", why: "not_found")])
    }

    @Test func triedAgainLessOftenTheLongerItFails() async throws {
        let r = try ClientRig()
        r.server.failNext(.pack, r.server.refusal(503, "unavailable"))
        r.server.failNext(.pack, reset)
        let client = await r.start()
        func loads() -> Int { r.server.calls.count { $0 == "pack p-1" } }
        #expect(client.status == .error)
        await r.time.advance(999)
        #expect(loads() == 1)
        await r.time.advance(1)
        #expect(loads() == 2 && client.status == .error)
        await r.time.advance(1_999)
        #expect(loads() == 2)
        await r.time.advance(1)
        #expect(loads() == 3 && client.status == .polling)
        #expect(client.state.items.map(\.name) == ["LZ HAWK"])
        #expect(r.server.sockets.count == 1)
    }

    @Test func waitsInTheBackAndIsTriedAtOnceWhenTheConnectionIsBack() async throws {
        let r = try ClientRig()
        r.server.offline = true
        let client = await r.start()
        #expect(client.status == .error)
        client.foreground(false)
        await r.time.advance(60_000)
        #expect(r.server.attempts.count == 1)
        r.server.offline = false
        client.wake()
        await r.time.settle()
        #expect(r.server.attempts.count == 2 && client.state.items.count == 1)
        client.wake()  // open now: nothing more to try
        await r.time.settle()
        #expect(r.server.attempts.count == 2)
    }

    @Test func notTriedAgainOnceGoneOrClosed() async throws {
        let r = try ClientRig()
        r.server.failNext(.pack, r.server.refusal(403, "forbidden"))
        let gone = await r.start()
        #expect(gone.status == .gone)
        gone.wake()
        await r.time.advance(60_000)
        #expect(r.server.calls.count { $0 == "pack p-1" } == 1)
        r.server.failNext(.pack, r.server.refusal(500, "server_error"))
        let closed = await r.start()
        #expect(closed.status == .error)
        closed.stop()
        closed.wake()
        await r.time.advance(60_000)
        #expect(r.server.calls.count { $0 == "pack p-1" } == 2)
        #expect(closed.halted)
    }
}

@MainActor @Suite struct PackClientStream {
    @Test func appliesTheNextEventWithoutAskingTheServer() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        try r.server.elsewhere("p-1", colin.id, [setHeading(90)])
        await r.time.settle()
        #expect(client.heading == 90 && r.eventCalls.isEmpty)
    }

    @Test func fetchesWhatItMissed() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.announces = false
        try r.server.elsewhere("p-1", colin.id, [setHeading(90), setHeading(95)])
        r.socket.event(5, r.server.log("p-1")[4])
        await r.time.settle()
        #expect(r.eventCalls == ["events p-1 since=3"] && client.heading == 95)
        try r.server.elsewhere("p-1", colin.id, [setHeading(100)])
        r.socket.head(6)
        await r.time.settle()
        #expect(client.heading == 100)
        r.socket.resync()
        await r.time.settle()
        #expect(r.eventCalls.last == "events p-1 since=6")
    }

    @Test func catchesUpPageByPage() async throws {
        let r = try ClientRig()
        let client = await r.start()
        r.server.pageSize = 2
        for n in 100...104 { try r.server.elsewhere("p-1", colin.id, [setHeading(n)]) }  // events 4 to 8
        await r.welcome()
        #expect(r.eventCalls == ["events p-1 since=3", "events p-1 since=5", "events p-1 since=7"])
        #expect(client.heading == 104 && client.session.seq == 8)
    }

    @Test func aCopyThatDisagreesTakesTheServersAgain() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        let answer = r.holdNext(.ops)
        try await r.edit(client, setHeading(90))
        r.server.calls = []
        // An event this copy cannot apply: it changes an item the copy does not have. The server never sends one.
        r.socket.event(
            4,
            op(
                #"""
                {"seq": 4, "type": "set", "item": "lz-9", "actor": {"id": 1, "name": "Colin"}, "summary": "Colin edited.",
                 "status": "applied", "reason": null, "client_op_id": null, "created_at": "2026-10-05T12:00:59",
                 "op": {"type": "set", "item": "lz-9", "path": ["notes"], "value": "x"}}
                """#))
        await r.time.settle()
        #expect(r.server.calls == ["pack p-1"])
        #expect(!client.session.diverged && client.session.seq == 3)  // the server's copy, as of its head
        #expect(client.session.waiting == ["op-1 sent"] && client.heading == 90)
        await r.release(answer)
        #expect(client.session.pending.isEmpty && client.heading == 90)
    }

    @Test func fallsBackToPollingWhenTheStreamDropsAndOpensItAgain() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.socket.drop(1006)
        await r.time.settle()
        #expect(client.status == .polling)
        await r.time.advance(1_000)
        #expect(r.server.sockets.count == 2)
        await r.time.advance(2_000)
        #expect(r.eventCalls.count == 1)
        await r.welcome(r.server.sockets[1])
        #expect(client.status == .live)
    }

    @Test func onceLetInADropIsTriedAgainAfterTheShortestPause() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.socket.drop(1006)
        await r.time.advance(1_000)
        #expect(r.server.sockets.count == 2)
        r.socket.drop(1006)  // never let in: the next pause is longer
        await r.time.advance(1_999)
        #expect(r.server.sockets.count == 2)
        await r.time.advance(1)
        #expect(r.server.sockets.count == 3)
        await r.welcome()
        r.socket.drop(1006)
        await r.time.advance(1_000)
        #expect(r.server.sockets.count == 4 && client.status == .polling)
    }

    @Test func stopsForGoodWhenThePackIsDeletedKeepingWhatItHadNotTaken() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.offline = true
        try await r.edit(client, setHeading(90))
        r.server.deletePack("p-1")  // the stream closes with 4410
        await r.time.settle()
        #expect(client.status == .gone && r.notices.contains(.gone(pack: "p-1", why: "not_found")))
        await r.time.advance(60_000)
        #expect(r.server.sockets.count == 1)
        // Not like the web, which would lose the edit: the person's version is in their library, and the device forgets the pack.
        #expect(r.keeper.records.map(\.version.name) == ["LZ HAWK (my edits)"])
        #expect(heading(r.keeper.records.first?.version.data) == 90 && r.stored == nil)
        #expect(try await r.edit(client, setHeading(95)) == "gone")
    }

    @Test func showsWhoElseIsThereAndTellsThemWhatThisPersonHasOpen() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.socket.people([op(#"{"session": "s-1", "user_id": 1, "name": "Colin", "focus": {"item": "lz-1"}}"#)])
        await r.time.settle()
        #expect(client.state.people.map { $0["name"]?.stringValue } == ["Colin"])
        let (first, second, third) = (
            op(#"{"item": "lz-1"}"#), op(#"{"item": "lz-1", "graphic": "h-1"}"#), op(#"{"item": "lz-1", "graphic": "h-2"}"#)
        )
        for focus in [first, second, third] { client.setFocus(focus) }
        await r.time.settle()
        #expect(r.socket.presenceSent.map(\.?.text) == [first.text])
        await r.time.advance(100)
        #expect(r.socket.presenceSent.map(\.?.text) == [first.text, third.text])
    }

    @Test func inTheBackTheStreamIsClosedAndNothingAskedButEditsStillGo() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        client.foreground(false)
        await r.time.settle()
        #expect(r.socket.closedWith == 1000 && client.status == .polling)
        await r.time.advance(10_000)
        #expect(r.eventCalls.isEmpty)
        try await r.edit(client, setHeading(90))
        #expect(r.opsCalls == 1 && r.stored?.pending.isEmpty == true)
        client.foreground(true)
        await r.time.settle()
        #expect(r.server.sockets.count == 2 && r.eventCalls == ["events p-1 since=4"])
    }

    @Test func aFocusOverOneKilobyteIsNotSentAndTheNextOneIs() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        client.setFocus(JSONObject([("item", .string(String(repeating: "x", count: 2_000)))]))
        await r.time.settle()
        #expect(r.socket.presenceSent.isEmpty)
        client.setFocus(op(#"{"item": "lz-1"}"#))
        await r.time.advance(100)
        #expect(r.socket.presenceSent.map(\.?.text) == [op(#"{"item": "lz-1"}"#).text])
    }
}

@MainActor @Suite struct PackClientEdits {
    @Test func showAtOnceAreSentWithBaseSeqAndTheAnswerConfirmsThem() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        let answer = r.holdNext(.ops)
        #expect(try await r.edit(client, setHeading(90)) == nil)
        #expect(client.heading == 90)
        #expect(r.server.batches.map(\.text) == [batch(setHeading(90), "op-1", 3)])
        try await r.edit(client, setHeading(95))  // waits for the batch in flight
        #expect(r.server.batches.count == 1)
        await r.release(answer)
        #expect(r.server.batches.last?.text == batch(setHeading(95), "op-2", 4))
        #expect(client.heading == 95 && client.session.pending.isEmpty)
    }

    @Test func areSentAgainUnchangedWhenNoAnswerCame() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.failNext(.ops, reset)
        try await r.edit(client, setHeading(90))
        #expect(client.heading == 90 && r.opsCalls == 1)
        await r.time.advance(1_000)
        #expect(r.opsCalls == 2 && r.server.batches[0].text == r.server.batches[1].text)
        #expect(client.session.pending.isEmpty)
    }

    @Test func waitingToBeSentAgainGoAtOnceWhenTheConnectionIsBack() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        r.server.failNext(.ops, reset)
        try await r.edit(client, setHeading(90))
        #expect(r.opsCalls == 1)
        client.wake()
        await r.time.settle()
        #expect(r.opsCalls == 2 && client.session.pending.isEmpty && r.onServer == 90)
    }

    @Test func refusedBecauseThePackWasFinishedAreDropped() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.announces = false
        r.server.finish("p-1", by: colin.id)
        try await r.edit(client, setHeading(90))
        #expect(client.session.readOnly && client.session.refused == ["op-1 pack_finished"] && client.heading == 270)
        #expect(try await r.edit(client, setHeading(95)) == "read_only")
        #expect(r.notices == [.dropped(pack: "p-1", count: 1, reasons: ["pack_finished"])])
        #expect(r.keeper.calls.isEmpty)  // the pack is open: they wait for the person
    }

    @Test func aRefusalAfterALostAnswerKeepsWhatThePackTook() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.announces = false
        r.server.loseAnswers = 1
        try await r.edit(client, setHeading(90))  // taken at event 4; the answer is lost
        r.server.finish("p-1", by: colin.id)
        try await r.edit(client, setHeading(91))  // both go
        #expect(r.server.batches.last?["ops"]?.arrayValue?.map { $0["client_op_id"]?.stringValue } == ["op-1", "op-2"])
        #expect(r.eventCalls == ["events p-1 since=3"])
        #expect(client.session.pending.isEmpty && client.session.refused == ["op-2 pack_finished"])
        #expect(client.heading == 90 && r.logged("op-1") == 1)
    }

    @Test func whoseEventsDidNotAllComeWithTheAnswerAreFetched() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.announces = false
        r.server.pageSize = 1
        try r.server.elsewhere("p-1", colin.id, [setHeading(80)])  // event 4, not seen here yet
        try await r.edit(client, setHeading(90))  // event 5; the answer carries only 4
        #expect(r.eventCalls == ["events p-1 since=4"])
        #expect(client.session.pending.isEmpty && client.heading == 90)
    }
}

@MainActor @Suite struct PackClientStopping {
    @Test func closesTheStreamAndAsksNothingMore() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        client.stop()
        await r.time.settle()
        #expect(r.socket.closedWith == 1000)
        await r.time.advance(60_000)
        #expect(r.server.sockets.count == 1 && r.eventCalls.isEmpty && client.halted)
    }

    @Test func stillSendsTheEditsWaitingBehindABatchInFlight() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        let answer = r.holdNext(.ops)
        try await r.edit(client, setHeading(100))
        try await r.edit(client, setHeading(110))
        client.stop()
        await r.time.settle()
        #expect(r.socket.closedWith == 1000)
        await r.release(answer)
        #expect(r.server.batches.count == 2)
        #expect(r.server.batches.last?.text == batch(setHeading(110), "op-2", 4))
        #expect(r.stored?.pending.isEmpty == true)
        await r.time.advance(60_000)
        #expect(r.eventCalls.isEmpty && client.halted)
    }

    @Test func aPackClosedBeforeItCouldBeLoadedStillSendsWhatWaited() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        r.server.offline = true
        try await r.edit(first, setHeading(90))
        await first.halt()
        r.server.offline = false
        r.server.failNext(.pack, r.server.refusal(500, "server_error"))
        let client = await r.start()
        #expect(client.status == .offline)
        client.stop()
        await r.time.settle()
        #expect(client.halted && r.onServer == 90 && r.stored?.pending.isEmpty == true)
    }

    @Test func keepsSendingAgainASendThatFailedUntilItIsTaken() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.failNext(.ops, reset)
        r.server.failNext(.ops, r.server.refusal(503, "unavailable"))
        try await r.edit(client, setHeading(100))
        client.stop()
        await r.time.advance(1_000)
        #expect(r.opsCalls == 2)
        await r.time.advance(2_000)
        #expect(r.opsCalls == 3 && r.stored?.pending.isEmpty == true && client.halted)
        // Draining, a failed send asks the background sync to take over should the app be ended before the next try.
        #expect(r.drains == 1)
    }

    // The web gives up what waits once someone else signs in. Here it waits for its own account, and is never sent as anyone else.
    @Test func neverSendsAsSomeoneWhoSignedInSince() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.failNext(.ops, ApiError.network("reset", requestMayHaveBeenSent: false))
        try await r.edit(client, setHeading(100))
        client.stop()
        r.server.signedIn = colin.id
        await r.time.advance(30_000)
        #expect(r.opsCalls == 1 && client.halted && r.notices.contains(.paused(pack: "p-1", code: "other_account")))
        #expect(r.stored?.waiting == ["op-1 queued"] && r.stored?.dropped.isEmpty == true && r.keeper.calls.isEmpty)
        #expect(try await r.edit(client, setHeading(120)) == "closed")
        #expect(r.store.load("p-1", me: colin.id) == nil)  // never another account's

        r.server.signedIn = sam.id  // Sam again: what waits goes
        let again = await r.start(open: false)
        #expect(r.onServer == 100 && r.logged("op-1") == 1)
        #expect(r.stored?.pending.isEmpty == true && again.halted)
    }

    @Test func keepsWhatWaitsWhenThePersonHasSignedOut() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.failNext(.ops, ApiError.network("reset", requestMayHaveBeenSent: false))
        try await r.edit(client, setHeading(100))
        r.server.signedOut = true
        client.stop()
        await r.time.advance(60_000)
        #expect(r.opsCalls == 1 && client.halted)
        #expect(r.stored?.waiting == ["op-1 queued"] && r.stored?.dropped.isEmpty == true)
    }

    @Test func stillHearsTheAnswerToABatchSentBeforeSigningOut() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        var out = true
        let answer = Gate()
        r.server.onAnswer = {
            guard $0 == .ops, out else { return }
            out = false
            await answer.wait()
        }
        try await r.edit(client, setHeading(100))
        try await r.edit(client, setHeading(110))
        r.server.signedOut = true
        client.stop()
        await r.release(answer)
        #expect(r.server.batches.count == 1 && r.onServer == 100 && client.halted)
        #expect(r.stored?.waiting == ["op-2 queued"] && r.stored?.dropped.isEmpty == true)
    }

    @Test func keepsABatchSentBeforeSigningOutThatGotNoAnswer() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        let answer = r.holdNext(.ops)
        r.server.failNext(.ops, reset)
        try await r.edit(client, setHeading(100))
        r.server.signedOut = true
        client.stop()
        await r.release(answer)
        await r.time.advance(60_000)
        #expect(r.opsCalls == 1 && client.halted && r.stored?.waiting == ["op-1 queued"])
    }

    @Test func haltingWritesNothingMoreAndGivesNothingUp() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        let answer = r.holdNext(.ops)
        try await r.edit(client, setHeading(90))
        let writes = r.store.inner.writes
        await client.halt()
        await r.release(answer)
        await r.time.advance(60_000)
        #expect(r.store.inner.writes == writes && r.stored?.waiting == ["op-1 sent"])
        #expect(try await r.edit(client, setHeading(95)) == "closed")
    }
}

/// What only a device does: its own copy, read back after the app was ended.
@MainActor @Suite struct PackClientCopy {
    @Test func anEditReturnsOnlyOnceItIsOnTheDevice() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        let written = Gate()
        r.store.gate = written
        var done = false
        let edit = Task {
            defer { done = true }
            return try await client.edit([.object(setHeading(90))])
        }
        await r.time.settle()
        #expect(!done && client.heading == 270 && r.stored?.pending.isEmpty == true && r.opsCalls == 0)
        await r.release(written)
        #expect(try await edit.value == nil)
        await r.time.settle()
        #expect(client.heading == 90 && r.opsCalls == 1)
    }

    @Test func aPackReadBackWithNoSignalIsShownAtOnceAndCanBeEdited() async throws {
        let r = try ClientRig(live: nil)
        await (r.start()).halt()  // opened once, so the device has it
        r.server.offline = true
        let client = await r.start()
        #expect(client.status == .offline && client.state.items.map(\.name) == ["LZ HAWK"])
        #expect(try await r.edit(client, setHeading(90)) == nil)
        #expect(client.heading == 90 && r.stored?.waiting == ["op-1 queued"])
        await r.time.advance(1_000)  // tried again: still no signal
        #expect(client.status == .offline)
        r.server.offline = false
        client.wake()
        await r.time.settle()
        #expect(client.status == .polling && r.stored?.pending.isEmpty == true && r.onServer == 90)
    }

    @Test func aBatchOutIsConfirmedByACatchUpBeforeAnythingIsSent() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        _ = r.holdNext(.ops, after: true)  // the server takes it; the answer never reaches the device
        try await r.edit(first, setHeading(90))
        #expect(r.stored?.waiting == ["op-1 sent"])  // written as sent before it went
        await first.halt()  // the system ends the app
        r.server.calls = []
        let second = await r.start()
        #expect(r.server.calls == ["events p-1 since=3", "pack p-1"] && r.server.batches.count == 1)
        #expect(second.session.pending.isEmpty && second.heading == 90 && r.stored?.pending.isEmpty == true)
    }

    @Test func aBatchOutThatNeverReachedTheServerGoesAgainUnchanged() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        _ = r.holdNext(.ops)  // held before the server looks at it, and never let go
        try await r.edit(first, setHeading(90))
        await first.halt()
        r.server.calls = []
        let second = await r.start()
        #expect(r.server.calls == ["events p-1 since=3", "pack p-1", "ops p-1 base=3 [op-1]"])
        #expect(r.server.batches.first?.text == r.server.batches.last?.text)
        #expect(second.session.pending.isEmpty && r.onServer == 90)
    }

    @Test func editsTakenWhoseEventsHadNotComeAreConfirmedByTheCatchUp() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        r.server.pageSize = 1
        try r.server.elsewhere("p-1", colin.id, [setHeading(80)])  // event 4, not seen here yet
        _ = r.holdNext(.events)  // the catch-up the answer asks for never comes back
        try await r.edit(first, setHeading(90))  // event 5: the answer carries only 4
        #expect(r.stored?.waiting == ["op-1 acked"])
        await first.halt()
        r.server.calls = []
        let second = await r.start()
        #expect(r.server.calls == ["events p-1 since=4", "pack p-1"])
        #expect(second.session.pending.isEmpty && second.heading == 90 && r.server.batches.count == 1)
    }

    @Test func aCopyWithOnlyQueuedEditsNeedsNoCatchUpFirst() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        r.server.offline = true
        try await r.edit(first, setHeading(90))
        await first.halt()
        r.server.offline = false
        r.server.calls = []
        _ = await r.start()
        #expect(r.server.calls == ["pack p-1", "ops p-1 base=3 [op-1]"] && r.stored?.pending.isEmpty == true)
    }

    @Test func aPackFinishedWhileOfflineDropsWhatWasMadeAndKeepsItOnceClosed() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        r.server.offline = true
        try await r.edit(first, setHeading(90))
        try await r.edit(first, setHeading(95))
        await first.halt()
        r.server.offline = false
        r.server.finish("p-1", by: colin.id)
        let second = await r.start()
        #expect(second.state.readOnly && second.session.refused == ["op-1 pack_finished", "op-2 pack_finished"] && second.heading == 270)
        #expect(r.notices == [.dropped(pack: "p-1", count: 2, reasons: ["pack_finished"])])
        #expect(try await r.edit(second, setHeading(100)) == "read_only")
        #expect(r.keeper.records.isEmpty)  // open: they wait for the person
        second.stop()
        await r.time.settle()
        #expect(second.halted && r.keeper.records.count == 1)
        let kept = try #require(r.keeper.records.first)
        #expect(kept.version.key == "p-1:lz-1:op-1" && kept.version.kind == "lz" && kept.version.name == "LZ HAWK (my edits)")
        #expect(heading(kept.version.data) == 95)
        let saved = KeptOutcome.Saved(key: "p-1:lz-1:op-1", kind: "lz", libraryUuid: kept.libraryUuid, name: "LZ HAWK (my edits)")
        #expect(r.notices.last == .kept(pack: "p-1", packName: "OP DK", saved: [saved], reasons: ["pack_finished"]))
        #expect(r.stored?.dropped.isEmpty == true && r.server.batches.isEmpty)  // none of it ever reached the pack
    }

    @Test func aBatchOutIsConfirmedAheadOfAFinish() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        _ = r.holdNext(.ops, after: true)
        try await r.edit(first, setHeading(90))  // taken at event 4; the answer never comes
        try await r.edit(first, setHeading(95))  // queued behind it
        await first.halt()
        r.server.finish("p-1", by: colin.id)
        r.server.calls = []
        let second = await r.start()
        #expect(r.server.calls == ["events p-1 since=3", "pack p-1"])
        #expect(second.session.pending.isEmpty && second.session.refused == ["op-2 pack_finished"] && second.heading == 90)
    }

    @Test func aCopyReadBackThatDisagreesTakesTheServersAgain() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        _ = r.holdNext(.ops)
        try await r.edit(first, setHeading(90))
        await first.halt()
        // The copy lost LZ HAWK (it never should), and someone else has changed it since: the catch-up cannot apply that.
        let stored = try #require(r.stored)
        var wrong = stored
        wrong.confirmed = wrong.confirmed.removing("lz-1")
        wrong.info = wrong.info.removing("lz-1")
        wrong.order = []
        try await r.store.write(stored, PackSessions.withView(wrong), me: sam.id)
        try r.server.elsewhere("p-1", colin.id, [setHeading(80)])  // event 4
        r.server.calls = []
        let second = await r.start()
        #expect(r.server.calls == ["events p-1 since=3", "pack p-1", "pack p-1", "ops p-1 base=4 [op-1]"])
        #expect(!second.session.diverged && second.session.pending.isEmpty && second.heading == 90 && r.onServer == 90)
    }

    @Test(arguments: [true, false]) func aBatchWhoseResendCouldNotBeWrittenGoesWhenItIsTriedAgain(open: Bool) async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        _ = r.holdNext(.ops)
        try await r.edit(first, setHeading(90))
        await first.halt()
        r.server.calls = []
        // The disk is full when that batch is written to go again: after the pack taken from the server, or at once in a drain.
        var writes = 0
        r.store.failing = [
            { _, _ in
                writes += 1
                return writes == (open ? 2 : 1)
            }
        ]
        let second = await r.start(open: open)
        #expect(r.store.failed == 1 && r.stored?.waiting == ["op-1 sent"] && r.opsCalls == 0 && !second.halted)
        await r.time.advance(1_000)  // tried again, and written this time
        let loads = open ? ["events p-1 since=3", "pack p-1"] : ["events p-1 since=3 background"]
        #expect(r.server.calls == loads + ["ops p-1 base=3 [op-1]"] && r.stored?.pending.isEmpty == true)
        #expect(second.halted == !open)
        if open {
            #expect(try await r.edit(second, setHeading(95)) == nil)
            #expect(r.onServer == 95 && r.stored?.pending.isEmpty == true)
        }
    }

    // A drain asks for nothing new, so only sending the batch again can settle it: its events never come by themselves.
    @Test func aDrainWhoseAnswerAndResendCouldNotBeWrittenSendsItAgainOnceItCan() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        let answer = r.holdNext(.ops, after: true)
        try await r.edit(client, setHeading(90))
        client.stop()
        await r.time.settle()
        r.store.failing = [{ _, _ in true }, { _, _ in true }]  // the disk is full: the answer's write, then the resend's
        await r.release(answer)
        await r.time.advance(1_000)
        #expect(r.store.failed == 2 && !client.halted && r.stored?.waiting == ["op-1 sent"])
        await r.time.advance(2_000)  // written now: it goes again, and the server answers from its log
        #expect(r.opsCalls == 2 && r.logged("op-1") == 1 && r.stored?.pending.isEmpty == true && client.halted)
    }
}

@MainActor @Suite struct PackClientAccount {
    @Test func missionPacksTurnedOffPausesAndNothingIsDropped() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.setFeature(sam.id, false)
        #expect(try await r.edit(client, setHeading(90)) == nil)
        #expect(client.status == .paused && r.notices.contains(.paused(pack: "p-1", code: "feature_disabled")))
        #expect(r.socket.closedWith == 1000)
        #expect(r.stored?.waiting == ["op-1 queued"] && r.stored?.dropped.isEmpty == true)
        #expect(try await r.edit(client, setHeading(95)) == "paused")
        let attempts = r.server.attempts.count
        await r.time.advance(60_000)
        #expect(r.server.attempts.count == attempts)  // nothing until the engine starts it again
        client.stop()
        await r.time.settle()
        #expect(client.halted && r.stored?.waiting == ["op-1 queued"] && r.keeper.calls.isEmpty)
    }

    // An edit waiting (queued, or a batch that was out), and a refusal about the account when the pack is opened again. The web reads
    // such a 403 as the pack gone; here nothing is dropped, kept or tried again until the engine starts the client again.
    @Test(arguments: [("feature_disabled", false), ("http_401", false), ("feature_disabled", true)])
    func aRefusalOfTheAccountAtOpeningPauses(code: String, batchOut: Bool) async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        if batchOut { _ = r.holdNext(.ops) } else { r.server.offline = true }
        try await r.edit(first, setHeading(90))
        await first.halt()
        r.server.offline = false
        let waiting = batchOut ? ["op-1 sent"] : ["op-1 queued"]
        #expect(r.stored?.waiting == waiting)
        if code == "http_401" { r.server.signedOut = true } else { r.server.setFeature(sam.id, false) }
        r.server.attempts = []
        let second = await r.start()
        #expect(second.status == .paused && r.notices == [.paused(pack: "p-1", code: code)])
        #expect(r.server.attempts == [batchOut ? "events p-1 since=3" : "pack p-1"])
        #expect(try await r.edit(second, setHeading(95)) == "paused")
        await r.time.advance(60_000)
        #expect(r.server.attempts.count == 1 && r.stored?.waiting == waiting)
        #expect(r.stored?.dropped.isEmpty == true && r.keeper.calls.isEmpty)
    }

    // The service sends 4403 when the API's access check refuses the account. The web takes it as the pack gone; here the client asks.
    @Test func a4403IsAskedAboutNotTakenAsThePackGone() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.setFeature(sam.id, false)
        r.socket.drop(4403)
        await r.time.settle()
        #expect(client.status == .paused && r.notices.contains(.paused(pack: "p-1", code: "feature_disabled")))
        await r.time.advance(60_000)
        #expect(r.server.sockets.count == 1)
    }

    @Test func a4403TheApiDoesNotBearOutLeavesThePackPolled() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.socket.drop(4403)
        await r.time.settle()
        #expect(r.eventCalls == ["events p-1 since=3"] && client.status == .polling)
        await r.time.advance(60_000)
        #expect(r.server.sockets.count == 1 && r.eventCalls.count > 1)
    }

    @Test func aRefusedTokenTriesAgainLaterAndAStreamEndedForTheAccountDoesNot() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.socket.drop(4401)  // the service's: worth another try
        await r.time.settle()
        #expect(client.status == .polling)
        await r.time.advance(1_000)
        #expect(r.server.sockets.count == 2)
        r.socket.drop(4401, LiveClosed.signedOut)  // this side's: someone else is signed in now
        await r.time.advance(60_000)
        #expect(r.server.sockets.count == 2 && !r.eventCalls.isEmpty)
    }
}

@MainActor @Suite struct PackClientRefusals {
    @Test func aViewersEditsAreDroppedAndFurtherOnesRefused() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        r.server.setRole("p-1", sam.id, "viewer", by: colin.id)
        try await r.edit(client, setHeading(90))
        #expect(
            client.session.refused == ["op-1 read_only"] && client.session.pack["role"]?.stringValue == "viewer" && client.heading == 270)
        #expect(try await r.edit(client, setHeading(95)) == "read_only")
    }

    @Test func aRemovedPersonsEditsAreKeptAndThePackIsGone() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        r.server.remove("p-1", sam.id, by: colin.id)
        try await r.edit(client, setHeading(90))
        #expect(client.status == .gone && r.notices.contains(.gone(pack: "p-1", why: "not_found")))
        #expect(heading(r.keeper.records.first?.version.data) == 90 && r.stored == nil)
    }

    @Test func aMalformedBatchIsDroppedAloneUnderTheReasonGiven() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        r.server.failNext(.ops, r.server.refusal(400, "invalid_op", [("index", .number(0)), ("reason", .string("bad_value"))]))
        try await r.edit(client, setHeading(90))
        #expect(client.session.refused == ["op-1 bad_value"])
        try await r.edit(client, setHeading(95))
        #expect(r.onServer == 95 && client.session.pending.isEmpty)
    }

    @Test func aPackNoLongerTheirsWhenLoadedKeepsTheEditsWaiting() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        r.server.offline = true
        try await r.edit(first, setHeading(90))
        await first.halt()
        r.server.offline = false
        r.server.remove("p-1", sam.id, by: colin.id)
        let second = await r.start()
        #expect(second.status == .gone && r.notices.contains(.gone(pack: "p-1", why: "not_found")))
        // Not like the web, which shuts down and loses them.
        #expect(r.keeper.records.map(\.version.name) == ["LZ HAWK (my edits)"] && r.stored == nil)
        #expect(heading(r.keeper.records.first?.version.data) == 90)
    }

    @Test(arguments: [false, true]) func aPackNoLongerTheirsWhenPolledKeepsTheEditsWaiting(libraryFails: Bool) async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        r.server.failNext(.ops, tenSeconds)
        try await r.edit(client, setHeading(90))  // tried again in 10 s
        r.server.remove("p-1", sam.id, by: colin.id)
        if libraryFails { r.keeper.failNext = 1 }
        await r.time.advance(3_000)  // the poll is refused
        #expect(client.status == .gone)
        if libraryFails {
            #expect(r.stored?.refused == ["op-1 gone"])  // still on the device
            #expect((await r.start()).status == .gone)
        } else {
            await r.time.advance(60_000)
            #expect(r.opsCalls == 1)
        }
        #expect(heading(r.keeper.records.first?.version.data) == 90 && r.stored == nil)
    }

    @Test func onceGoneNothingStillOnItsWayIsWritten() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.failNext(.ops, tenSeconds)
        try await r.edit(client, setHeading(90))
        let events = r.holdNext(.events)
        r.socket.head(10)  // a catch-up, held on the server
        await r.time.settle()
        let (keeping, forgetting) = (Gate(), Gate())
        r.library.gate = keeping
        r.store.forgetGate = forgetting
        r.socket.drop(4404)  // gone: what waits is dropped, and being kept
        await r.time.settle()
        #expect(client.status == .gone)
        let writes = r.store.inner.writes
        await r.release(events)  // the catch-up's answer arrives meanwhile
        await r.release(keeping)
        await r.release(forgetting)
        #expect(r.store.inner.writes == writes + 1)  // the kept edits let go, and nothing after
        #expect(r.stored == nil && heading(r.keeper.records.first?.version.data) == 90)
    }

    @Test func aSendAskedToWaitIsTriedNoSooner() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        r.server.failNext(.ops, tenSeconds)
        try await r.edit(client, setHeading(90))
        client.wake()  // the connection coming back does not cut it short
        try await r.edit(client, setHeading(95))  // nor does another edit
        await r.time.advance(9_999)
        #expect(r.opsCalls == 1)
        await r.time.advance(1)
        #expect(r.opsCalls == 2 && client.session.pending.isEmpty)
    }

    @Test func anAnswerThatCouldNotBeReadIsSentAgain() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        var once = true
        r.server.onAnswer = {
            guard $0 == .ops, once else { return }
            once = false
            throw ApiError(status: 200, code: "unreadable_response", message: "The server's answer could not be read.")
        }
        try await r.edit(client, setHeading(90))
        #expect(client.session.waiting == ["op-1 queued"])
        await r.time.advance(1_000)
        #expect(r.opsCalls == 2 && client.session.pending.isEmpty && r.logged("op-1") == 1)
    }

    @Test func anEditTooLargeDropsItsBatchOnly() async throws {
        let r = try ClientRig()
        let client = await r.start()
        await r.welcome()
        r.server.maxItemBytes = 200
        let answer = r.holdNext(.ops)
        let large = String(repeating: "x", count: 300)
        try await r.edit(client, op("{\"type\": \"set\", \"item\": \"lz-1\", \"path\": [\"notes\"], \"value\": \"\(large)\"}"))
        try await r.edit(client, setHeading(90))
        await r.release(answer)
        #expect(client.session.refused == ["op-1 item_too_large"] && client.session.pending.isEmpty && r.onServer == 90)
        #expect(r.notices.contains(.dropped(pack: "p-1", count: 1, reasons: ["item_too_large"])))
    }

    @Test func anEditAfterItsItemWasDeletedIsSaidToHaveChangedNothing() async throws {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        let answer = r.holdNext(.ops)
        try await r.edit(client, setHeading(90))
        try r.server.elsewhere("p-1", colin.id, [deleteLz])
        await r.release(answer)
        #expect(r.notices == [.ownSkipped(pack: "p-1", count: 1)])
        #expect(client.session.pending.isEmpty && client.state.items.isEmpty)
    }

    // OP DK finished, and `ops` made by Sam refused, the pack still open.
    private func refused(_ ops: JSONObject...) async throws -> (ClientRig, PackClient) {
        let r = try ClientRig(live: nil)
        let client = await r.start()
        r.server.finish("p-1", by: colin.id)
        _ = try await client.edit(ops.map(JSONTree.object))
        await r.time.settle()
        #expect(r.stored?.dropped.count == ops.count)
        return (r, client)
    }

    @Test func whileOpenWhatItRefusedWaitsUntilItIsKept() async throws {
        let (r, client) = try await refused(setHeading(90))
        let before = r.notices.count
        r.keeper.failNext = 1
        #expect(await client.keepDropped() == nil)  // the library failed: nothing done
        #expect(client.session.dropped.count == 1)
        let told = await client.keepDropped()
        #expect(heading(r.keeper.records.first?.version.data) == 90)
        #expect(client.session.dropped.isEmpty && r.stored?.dropped.isEmpty == true)
        #expect(told?.count == 1 && r.notices.count == before)  // answered to whoever asked, and not told to everyone as well
        if case .kept = told?.first {} else { Issue.record("not kept: \(String(describing: told))") }
    }

    @Test func aKeepWithNothingLeftToKeepLetsThemGo() async throws {
        let (r, client) = try await refused(deleteLz)  // a removal: no version of the item is left
        #expect(await client.keepDropped() == [])
        #expect(client.session.dropped.isEmpty && r.keeper.calls.isEmpty)
        #expect(await client.keepDropped() == nil)  // nothing waits now: nothing done
    }

    @Test func aDiscardLetsGoOfOnlyTheEditsItNames() async throws {
        let (r, client) = try await refused(setHeading(90), setHeading(95))
        #expect(try await client.discardDropped(["op-1", "op-unknown"]) == 1)
        #expect(client.session.refused == ["op-2 pack_finished"])
        #expect(try await client.discardDropped(["op-1"]) == 0)  // already gone
        await client.halt()
        #expect(try await client.discardDropped() == 0)  // ended: nothing let go
        #expect(await client.keepDropped() == nil && r.keeper.calls.isEmpty)
        #expect(r.stored?.refused == ["op-2 pack_finished"])  // left for the next client to keep
    }

    @Test func orLetGo() async throws {
        let (r, client) = try await refused(setHeading(90))
        #expect(try await client.discardDropped() == 1)
        #expect(r.stored?.dropped.isEmpty == true)
        client.stop()
        await r.time.settle()
        #expect(client.halted && r.keeper.calls.isEmpty)
    }

    @Test func aDrainSendsWithoutLoadingAndKeepsWhatThePackRefused() async throws {
        let r = try ClientRig(live: nil)
        let first = await r.start()
        r.server.offline = true
        try await r.edit(first, setHeading(90))
        await first.halt()
        r.server.offline = false
        r.server.finish("p-1", by: colin.id)
        r.server.calls = []
        let drain = await r.start(open: false)
        #expect(r.server.calls == ["ops p-1 base=3 [op-1]"] && drain.halted)
        #expect(heading(r.keeper.records.first?.version.data) == 90)
        #expect(r.notices.count == 1)  // not open: kept, not offered
        if case .kept = r.notices.first {} else { Issue.record("not kept") }
        #expect(r.stored?.dropped.isEmpty == true && r.server.sockets.isEmpty)
    }

    @Test func whatCouldNotBeKeptIsKeptOnceByTheNextClient() async throws {
        let (r, first) = try await refused(setHeading(90))
        r.keeper.failNext = 1
        first.stop()
        await r.time.settle()
        #expect(first.halted && r.store.withDropped(sam.id) == ["p-1"])
        let next = await r.start(open: false)
        #expect(next.halted && r.keeper.calls.count == 2)
        #expect(r.keeper.records.map(\.version.key) == ["p-1:lz-1:op-1"] && r.store.withDropped(sam.id).isEmpty)
    }
}
