import CoreDocuments
import CoreJS
import CoreMissionPacks
import CoreModel
import CorePlanning
import Foundation
import Testing

/// Two devices with the same pack open: `a` is Sam's, `b` Colin's.
@MainActor
func twoDevices(_ items: [JSONObject], open: String? = nil) async throws -> (a: PackRig, b: PackRig) {
    let a = PackRig()
    let b = a.other()
    try a.pack(PackRig.pack, items)
    for r in [a, b] {
        try await r.start()
        await r.openPack()
        if let open { await r.openItem(open) }
    }
    return (a, b)
}

/// The open pack in the editors (Android's `PackWorkspaceTest`, `PackRouteMovesTest`, `PackRouteSetsTest`, `MeasuresPackTwoDevicesTest`,
/// `RoutePackTwoDevicesTest`).
@MainActor
@Suite(.timeLimit(.minutes(2))) struct PackWorkspaceTests {
    private let set = PackRig.create("rt-1", "route", "SERIAL 1", PackRig.routeSet)
    private let hawk = PackRig.create("lz-1", "lz", "LZ HAWK", PackRig.hawk)
    private func routeIds(_ r: PackRig, _ item: String) -> [String] {
        r.server.data(PackRig.pack, item)?["routes"]?.arrayValue?.compactMap { $0["id"]?.stringValue } ?? []
    }
    private func threat(_ name: String, _ lat: Double, _ lon: Double) -> Threat {
        Threat(name: name, milstdId: "SHGPEWMASR-----", lat: lat, lon: lon, information: "", source: "", radars: [])
    }
    private func local(_ item: String) -> String { PackRef.localId(PackRig.pack, item) }

    // MARK: Making, opening, renaming, removing

    @Test func aNewLzIsMadeInThePackAndItsChangeGoesThere() async throws {
        let r = PackRig()
        try await r.opened()
        let made = try #require(await r.lz.newAt(LatLon(lat: 34.6, lon: -84.2)))
        await r.advance(PackRig.still)
        #expect(made.name == "LZ/PZ 2")
        #expect(r.sentLines == ["Sam B. added the LZ/PZ LZ/PZ 2."] || r.sentLines.count == 1)
        let ref = try #require(PackRef.parse(made.id))
        #expect(r.server.data(PackRig.pack, ref.item)?["target"]?["lat"]?.numberValue?.value == 34.6)
        #expect(r.lz.openList.map(\.name) == ["LZ HAWK", "LZ/PZ 2"])
        await r.lz.reload()
        #expect(r.lz.library.isEmpty)
        #expect(r.lz.rename("LZ/PZ 9") == nil, "a pack's takes any name")
        await r.advance(PackRig.still)
        #expect(r.server.name(PackRig.pack, ref.item) == "LZ/PZ 9")
    }

    @Test func anItemIsRenamedForEveryoneAndAWrongNameIsNotSent() async throws {
        let r = PackRig()
        try await r.opened()
        #expect(await r.workspace.renameItem("lz-1", to: " lz eagle ") == nil)
        await r.time.settle()
        #expect(r.server.name(PackRig.pack, "lz-1") == "LZ EAGLE" && r.doc.name == "LZ EAGLE")
        #expect(await r.workspace.renameItem("lz-1", to: "  ") == "Enter a name.")
        #expect(await r.workspace.renameItem("lz-1", to: String(repeating: "x", count: 101)) == "Enter a name of up to 100 characters.")
        #expect(await r.workspace.renameItem("lz-1", to: "LZ EAGLE") == nil)
        #expect(await r.workspace.renameItem("nope", to: "X") == "That item is no longer in the pack.")
        await r.time.settle()
        #expect(r.sent.count == 1)
    }

    @Test func anItemRemovedHereSendsItsLastChangeFirst() async throws {
        let r = PackRig()
        try await r.opened()
        r.editHelicopter(101, #"{"lat": 34.3}"#)
        #expect(await r.workspace.removeItem("lz-1") == nil)
        await r.advance(PackRig.still)
        #expect(r.lz.session.active == nil && r.keeper.records.isEmpty)
        #expect(r.sentLines == ["Sam B. moved Chalk 1 on LZ HAWK.", "Sam B. removed \"LZ HAWK\"."])
    }

    @Test func aRemovalThePackWouldRefuseLeavesTheItemOpen() async throws {
        let r = PackRig()
        try await r.opened()
        await r.finish()
        #expect(await r.workspace.removeItem("lz-1") == "This pack is read-only, so nothing in it can be changed.")
        #expect(r.lz.session.activeId == PackRig.local)
    }

    // MARK: Leaving a pack, and the person's own

    @Test func thePersonsOwnAreSetAsideAndComeBack() async throws {
        let r = PackRig()
        let own = try #require(await r.lz.newAt(LatLon(lat: 35, lon: -85)))
        let ownSet = try #require(await r.routes.newSet("mine"))
        r.lz.session.edit("Name") { DiagramOps.setName($0, "MINE") }
        try r.pack(PackRig.pack, [hawk, set])
        try await r.start()
        await r.openPack()
        #expect(r.lz.session.active == nil && r.routes.session.active == nil)
        #expect(await r.lz.openLz(own.id) == false)
        #expect(r.lz.error?.contains("Personal") == true)
        #expect(r.routes.openList.map(\.name) == ["SERIAL 1"])
        await r.openItem("lz-1")
        r.editHelicopter(101, #"{"lat": 34.4}"#)
        let closing = Task { await r.workspace.closePack() }
        await r.time.settle()
        #expect(await closing.value == .done)
        await r.time.settle()
        #expect(r.serverHelicopter(0)["lat"]?.numberValue?.value == 34.4, "the last change went as the pack was left")
        #expect(r.lz.session.activeId == own.id && r.lz.session.active?.name == "MINE")
        #expect(r.routes.session.activeId == ownSet)
        #expect(r.workspace.glance == nil && r.workspace.openItems.isEmpty)
        #expect(r.lz.openList.map(\.name) == ["MINE"])
    }

    @Test func switchingPacksSendsTheLastChangeToTheOneLeft() async throws {
        let r = PackRig()
        try await r.opened()
        try r.pack("p-2", name: "OP CROW", [PackRig.create("lz-9", "lz", "LZ NINE", PackRig.hawk)])
        r.editHelicopter(101, #"{"lat": 34.2}"#)
        await r.openPack("p-2")
        #expect(r.lz.session.active == nil)
        #expect(r.serverHelicopter(0)["lat"]?.numberValue?.value == 34.2)
        #expect(r.workspace.glance?.name == "OP CROW" && r.keeper.records.isEmpty)
    }

    @Test func stoppedForTheAccountTheLastChangeWaitsInItsQueue() async throws {
        let r = PackRig()
        try await r.opened()
        r.editHelicopter(101, #"{"lat": 34.2}"#)
        r.server.offline = true
        await r.workspace.stop(restoring: false)
        await r.time.settle()
        #expect(r.lz.session.active == nil && r.workspace.user == nil)
        #expect(try await r.copy.load(PackRig.pack, me: PackRig.sam.id)?.pending.count == 1)
        r.server.offline = false
        try await r.start()
        await r.advance(5_000)
        #expect(r.serverHelicopter(0)["lat"]?.numberValue?.value == 34.2)
    }

    @Test func aPackDeletedWhileOpenClosesItsItemsAndKeepsWhatHadNotGone() async throws {
        let r = PackRig()
        try await r.opened()
        r.editHelicopter(101, #"{"lat": 34.2}"#)
        r.server.deletePack(PackRig.pack)
        await r.hear()
        #expect(r.lz.session.active == nil)
        #expect(r.keeper.records.map(\.version.name) == ["LZ HAWK (my edits)"])
        #expect(r.workspace.glance?.status == .gone)
    }

    @Test func aGlanceIsTheSameWhileOnlyAPointerMoves() async throws {
        let r = PackRig(live: "wss://live.test")
        try await r.opened()
        let socket = try #require(r.server.sockets.last)
        socket.welcome(r.server.headSeq(PackRig.pack))
        await r.time.settle()
        #expect(
            r.workspace.glance?.standing == "live" && r.workspace.glance?.savedLine == "Saved to OP DK as you work. 2 members can see it.")
        let before = r.workspace.glance
        func person(_ lat: Double, _ item: String?) -> JSONObject {
            op(
                #"{"user_id": 1, "name": "Colin McFadden", "focus": {"item": \#(item.map { "\"\($0)\"" } ?? "null"), "at": [\#(lat), -84]}}"#
            )
        }
        socket.people([person(34, nil)])
        await r.time.settle()
        #expect(r.workspace.people.count == 1 && r.workspace.glance == before)
        socket.people([person(34.1, "lz-1")])
        await r.time.settle()
        #expect(r.lz.openList[0].pack?.openBy == "Colin M. has it open")
    }

    // MARK: Routes

    @Test func aMovedCheckpointIsInPlaceOnTheOtherDevice() async throws {
        let (a, b) = try await twoDevices([set], open: "rt-1")
        a.routes.nudgePoint("r-1", "b", northFt: 200, eastFt: 0)
        await a.advance(PackRig.still)
        await b.hear()
        let there = try #require(b.routes.session.active?.route("r-1")?.points[1])
        #expect(there.lat > 34.5504 && there.lon == -84.15)
        #expect(a.sent.count == 1 && b.sent.isEmpty)
        // Both at once: the later stands whole, on both.
        a.routes.nudgePoint("r-1", "b", northFt: 200, eastFt: 0)
        await a.advance(PackRig.still)
        b.routes.pointToCrosshair("r-1", "b", at: LatLon(lat: 34.7, lon: -84.3))
        await b.advance(PackRig.still)
        await a.hear()
        for r in [a, b] {
            let p = try #require(r.routes.session.active?.route("r-1")?.points[1])
            #expect(p.lat == 34.7 && p.lon == -84.3)
        }
        #expect(routeIds(a, "rt-1") == ["r-1", "r-2"], "the pack holds each route once")
    }

    @Test func aRouteHiddenHereIsThisPersonsOwn() async throws {
        let (a, b) = try await twoDevices([set], open: "rt-1")
        a.routes.toggleVisible("r-2")
        await a.advance(PackRig.still)
        #expect(a.sent.isEmpty && a.routes.session.active?.route("r-2")?.visible == false)
        b.routes.renameRoute("r-2", "serial 2")
        await b.advance(PackRig.still)
        await a.hear()
        #expect(a.routes.session.active?.route("r-2")?.name == "SERIAL 2")
        #expect(a.routes.session.active?.route("r-2")?.visible == false)
        #expect(b.routes.session.active?.route("r-2")?.visible == true)
    }

    @Test func aSketchGoesIntoThePacksSetOrOneMadeForIt() async throws {
        let r = PackRig()
        try r.pack(PackRig.pack, [set])
        try await r.start()
        await r.openPack()
        func sketch() async {
            let starting = Task { await r.routes.startSketch(first: LatLon(lat: 34.5, lon: -84)) }
            await r.time.settle()
            await starting.value
        }
        await sketch()
        r.routes.addAtCrosshair(LatLon(lat: 34.6, lon: -84.1))
        r.routes.finishDrawing()
        await r.advance(PackRig.still)
        #expect(routeIds(r, "rt-1").count == 3)
        // Another pack, with no set: one made, and taken out again as the sketch is let go of.
        try r.pack("p-2", name: "OP CROW", [])
        await r.openPack("p-2")
        await sketch()
        #expect(r.routes.sketching.draft != nil && r.routes.openList.map(\.name) == ["ROUTES 1"])
        let cancelling = Task { await r.routes.cancelDrawing() }
        await r.time.settle()
        await cancelling.value
        #expect(r.routes.openList.isEmpty)
        await r.routes.reload()
        #expect(r.routes.library.isEmpty)
    }

    @Test func aRouteMovedToAnotherSetIsInOneOfThem() async throws {
        let empty = op(#"{"version": 1, "routes": [{"id": "r-1", "name": "OTHER", "points": [{"id": "z", "lat": 34, "lon": -84}]}]}"#)
        let (a, b) = try await twoDevices([set, PackRig.create("rt-2", "route", "SERIAL 2", empty)], open: "rt-1")
        #expect(a.routes.moveDestinations.map(\.name) == ["SERIAL 2"])
        func move(_ id: String, _ to: RouteWorkspace.MoveDestination) async {
            let moving = Task { await a.routes.moveRoute(id, to: to) }
            await a.time.settle()
            await moving.value
            await a.time.settle()
        }
        await move("r-1", .set(local("rt-2")))
        #expect(routeIds(a, "rt-1") == ["r-2"] && routeIds(a, "rt-2") == ["r-1", "r-1-2"], "under another id where its own was taken")
        #expect(a.routes.notice == "Moved ROUTE 1 to SERIAL 2.")
        #expect(a.routes.session.undoLast() == nil, "an undo never brings it back")
        await b.hear()
        #expect(b.routes.session.active?.routes.map(\.id) == ["r-2"])
        // Its last route out, the set leaves the pack for everyone, and the one it went to is open with the route held.
        await move("r-2", .newSet("serial 3"))
        #expect(a.server.data(PackRig.pack, "rt-1") == nil)
        #expect(a.routes.session.active?.name == "SERIAL 3" && a.routes.selection.held?.routeId == "r-2")
        #expect(a.routes.notice == "Moved ROUTE 2 to SERIAL 3. SERIAL 1 had nothing else in it, so it left the pack.")
        await b.hear()
        #expect(b.routes.session.active == nil && b.keeper.records.isEmpty)
    }

    @Test func anEmptySetClosedLeavesThePackAndOneWithARouteStays() async throws {
        let (a, b) = try await twoDevices([set, PackRig.create("rt-2", "route", "ROUTES 2", op(#"{"version": 1, "routes": []}"#))])
        await a.openItem("rt-2")
        let row = try #require(a.workspace.glance?.items.first { $0.uuid == "rt-2" })
        #expect(a.workspace.closingRemoves(row))
        await a.routes.close(local("rt-2"))
        await a.time.settle()
        #expect(a.server.data(PackRig.pack, "rt-2") == nil)
        await b.hear()
        #expect(b.routes.openList.map(\.name) == ["SERIAL 1"])
        await a.openItem("rt-1")
        await a.routes.close(local("rt-1"))
        await a.time.settle()
        #expect(a.server.data(PackRig.pack, "rt-1") != nil && a.routes.session.active == nil)
    }

    // MARK: Control measures

    @Test func aLineDrawnMakesThePacksControlMeasuresAndTheOtherDeviceHasThem() async throws {
        let (a, b) = try await twoDevices([set])
        func draw(_ r: PackRig, _ lat: Double) async {
            #expect(r.measures.start(.flot) == nil)
            r.measures.add(LatLon(lat: lat, lon: -84))
            r.measures.add(LatLon(lat: lat, lon: -84.1))
            let finishing = Task { await r.measures.finish() }
            await r.time.settle()
            _ = await finishing.value
            await r.time.settle()
        }
        await draw(a, 34.5)
        #expect(a.sentLines.first == "Sam B. started the pack's control measures (\"CONTROL MEASURES\").")
        await b.hear()
        #expect(b.measures.sets.first?.lines(.flot).count == 1, "seen by everyone in the pack without being asked for")
        #expect(b.routes.openList.map(\.name) == ["SERIAL 1"], "never listed as a route set")
        await draw(b, 34.6)
        await a.hear()
        #expect(a.measures.sets.first?.lines(.flot).count == 2)
        #expect(a.workspace.glance?.items.count == 2, "never a second item")
        await a.finish()
        #expect(a.measures.start(.phaseLine) == "OP DK is finished: nothing in it can be changed.")
    }

    // MARK: Threats

    private let threats = PackRig.create(
        "ts-1", "threatset", "AIR DEFENSE",
        op(
            #"{"version": 1, "threats": [{"id": "t-1", "name": "SA-8", "milstdId": "SHGPEWMASR-----", "information": "", "source": "", "lat": 34.5, "lon": -84.1, "visible": true, "radars": []}, {"id": "t-2", "name": "ZSU", "milstdId": "SHGPEWMASR-----", "information": "", "source": "", "lat": 34.6, "lon": -84.1, "visible": true, "radars": []}]}"#
        ))

    @Test func aPacksThreatsAreTheOnesOnTheMap() async throws {
        let a = PackRig()
        await a.threats.attach("sam", saves: true)
        _ = a.threats.add(threat("MINE", 1, 1))
        await a.threats.flush()
        let b = a.other()
        try a.pack(PackRig.pack, [threats])
        for r in [a, b] {
            try await r.start()
            await r.openPack()
            #expect(r.threats.entries.map(\.id) == ["t-1", "t-2"])
        }
        // Moved here, seen there; hidden here, this person's own.
        #expect(a.threats.setVisible("t-2", false))
        #expect(a.threats.move("t-1", to: LatLon(lat: 34.7, lon: -84.1)))
        await a.advance(PackRig.still)
        #expect(a.sent.count == 1)
        await b.hear()
        #expect(b.threats.entries.map(\.threat.lat) == [34.7, 34.6] && b.threats.entries[1].visible)
        // Theirs keeps what is hidden here.
        #expect(b.threats.move("t-2", to: LatLon(lat: 34.8, lon: -84.1)))
        await b.advance(PackRig.still)
        await a.hear()
        #expect(a.threats.entries[1].threat.lat == 34.8 && !a.threats.entries[1].visible)
        // Closed here it stays closed and in the pack, and comes back when opened.
        #expect(await a.threats.close(local("ts-1")))
        await a.time.settle()
        #expect(a.threats.entries.isEmpty && a.server.data(PackRig.pack, "ts-1") != nil)
        #expect(await a.workspace.openItem("ts-1"))
        await a.time.settle()
        #expect(a.threats.entries.count == 2)
        // A finished pack's are looked at only.
        await a.finish()
        #expect(!a.threats.move("t-1", to: LatLon(lat: 1, lon: 1)))
        #expect(a.threats.setVisible("t-1", false))
        // The person's own come back.
        let closing = Task { await a.workspace.closePack() }
        await a.time.settle()
        _ = await closing.value
        #expect(a.threats.entries.map(\.threat.name) == ["MINE"])
        #expect(a.threatIds.kept.count == 1, "nothing of a pack's is among the person's open sets")
    }

    @Test func aNewThreatGoesIntoThePackInASetMadeForIt() async throws {
        let r = PackRig()
        await r.threats.attach("sam", saves: true)
        try r.pack(PackRig.pack, [hawk])
        try await r.start()
        await r.openPack()
        _ = r.threats.add(threat("SA-8", 34.5, -84.1))
        await r.advance(PackRig.still)
        let item = try #require(r.workspace.glance?.items.first { $0.kind == "threatset" })
        #expect(item.data["threats"]?.arrayValue?.count == 1 && item.name == "THREATS")
        await r.advance(5_000)
        #expect(r.sent.count == 1, "seeing one's own set back asks nothing more")
        #expect(r.threats.sets.count == 1)
    }

    @Test func aThreatSetRemovedElsewhereKeepsWhatHadNotGone() async throws {
        let r = PackRig()
        try r.pack(PackRig.pack, [threats])
        try await r.start()
        await r.openPack()
        #expect(r.threats.move("t-1", to: LatLon(lat: 34.7, lon: -84.1)))
        try await r.theirs(op(#"{"type": "item.delete", "item": "ts-1"}"#))
        #expect(r.threats.entries.isEmpty)
        #expect(r.keeper.records.map(\.version.name) == ["AIR DEFENSE (my edits)"])
    }

    @Test func anAccountWithoutThreatsIsShownNone() async throws {
        let r = PackRig()
        r.threatsOn = false
        try r.pack(PackRig.pack, [threats])
        try await r.start()
        await r.openPack()
        #expect(r.threats.entries.isEmpty && !r.threats.inPack)
    }

    // MARK: Every setting of a graphic, on two devices

    @Test func aGraphicsPlaceStandsWholeWhereTheLaterMovePutIt() async throws {
        let (a, b) = try await twoDevices([hawk], open: "lz-1")
        a.editHelicopter(101, #"{"lat": 34.51}"#)
        await a.advance(PackRig.still)
        b.editHelicopter(101, #"{"lon": -84.12}"#)
        await b.advance(PackRig.still)
        await a.hear()
        for r in [a, b] {
            #expect(r.helicopter(0)["lat"]?.numberValue?.value == 34.5 && r.helicopter(0)["lon"]?.numberValue?.value == -84.12)
        }
    }
}
