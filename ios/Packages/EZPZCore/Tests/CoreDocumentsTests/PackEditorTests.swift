import CoreDocuments
import CoreJS
import CoreMissionPacks
import CoreModel
import Foundation
import Testing

/// A mission pack's LZ/PZ edited in the session every editor uses, as Sam B. on his device while Colin M. changes the same pack from his
/// (Android's `PackEditorTest`): what is sent and when, someone else's change taken in without breaking undo, what each person keeps to
/// themselves, and what happens when the pack will not take a change or no longer has the item.
@MainActor
@Suite(.timeLimit(.minutes(2))) struct PackEditorTests {
    private func patch(_ id: Int, _ value: String, _ summary: String) -> JSONTree {
        .object(
            op(
                #"{"type": "patch", "item": "lz-1", "path": ["graphics", "helicopters", {"id": \#(id)}], "value": \#(value), "summary": "\#(summary)"}"#
            ))
    }

    private func same(_ sent: [JSONObject], _ expected: [JSONTree]) -> Bool {
        sent.count == expected.count && zip(sent, expected).allSatisfy { PackDiff.sameData(.object($0), $1) }
    }

    @Test func openingAPacksLzSendsNothing() async throws {
        let r = PackRig()
        try await r.opened()
        #expect(r.doc.id == PackRig.local && r.doc.name == "LZ HAWK")
        #expect(r.workspace.openItems == ["lz-1"])
        await r.advance(10_000)
        #expect(r.sent.isEmpty)
        #expect(r.lz.openList.map(\.name) == ["LZ HAWK"])
        #expect(r.lz.open.ids.isEmpty, "a pack's item is never among the person's own open ones")
    }

    @Test func aDragIsOneChangeSentOnceStill() async throws {
        let r = PackRig()
        try await r.opened()
        for lat in [34.502, 34.503, 34.504] {
            r.editHelicopter(102, #"{"lat": \#(lat), "lon": -84.101}"#, "drag")
            await r.advance(100)
        }
        #expect(r.sent.isEmpty, "nothing goes while the finger moves")
        await r.advance(PackRig.still)
        #expect(r.sent.count == 1)
        #expect(same(r.sent[0], [patch(102, #"{"lat": 34.504, "lon": -84.101}"#, "Sam B. moved Chalk 2 on LZ HAWK.")]))
        #expect(r.serverHelicopter(1)["lat"]?.numberValue?.value == 34.504)
        await r.advance(10_000)
        #expect(r.sent.count == 1, "the pack's echo of it sends nothing back")
        await r.lz.reload()
        #expect(r.lz.library.isEmpty, "nothing of the pack's went to the Library")
    }

    @Test func aChangeGoesAsTheAppStopsAndAsItsLzCloses() async throws {
        let r = PackRig()
        try await r.opened()
        r.editHelicopter(101, #"{"lat": 34.49}"#)
        await r.lz.flush()
        await r.time.settle()
        #expect(r.serverHelicopter(0)["lat"]?.numberValue?.value == 34.49)
        r.editHelicopter(101, #"{"lat": 34.4}"#)
        await r.lz.close(PackRig.local)
        await r.time.settle()
        #expect(r.lz.session.active == nil)
        // With its whole place: a move north alone carries the longitude.
        #expect(same(r.sent[1], [patch(101, #"{"lat": 34.4, "lon": -84.1}"#, "Sam B. moved Chalk 1 on LZ HAWK.")]))
        #expect(r.server.data(PackRig.pack, "lz-1") != nil, "closed here, it stays in the pack")
    }

    @Test func aBaseMapIsThisPersonsOwn() async throws {
        let r = PackRig()
        try await r.opened()
        r.lz.setMapStyle("vfr-sectional")
        r.lz.setBoundaryShown(false)
        await r.advance(PackRig.still)
        #expect(r.sent.isEmpty)
        await r.lz.close(PackRig.local)
        await r.openItem()
        #expect(r.doc.view.mapStyle == "vfr-sectional" && !r.doc.view.showLZOutline)
    }

    @Test func aRenameIsTheItemsAndTheirsIsTaken() async throws {
        let r = PackRig()
        try await r.opened()
        #expect(r.lz.rename("lz eagle") == nil)
        await r.advance(PackRig.still)
        #expect(
            same(
                r.sent[0],
                [
                    .object(
                        op(
                            #"{"type": "item.rename", "item": "lz-1", "name": "LZ EAGLE", "summary": "Sam B. renamed \"LZ HAWK\" to \"LZ EAGLE\"."}"#
                        ))
                ]
            ))
        try await r.theirs(op(#"{"type": "item.rename", "item": "lz-1", "name": "LZ OSPREY"}"#))
        #expect(r.doc.name == "LZ OSPREY")
        await r.advance(PackRig.still)
        #expect(r.sent.count == 1)
    }

    @Test func undoTakesBackOnlyThisPersonsStep() async throws {
        let r = PackRig()
        try await r.opened()
        r.lz.setMapStyle("topo")
        r.editHelicopter(101, #"{"lat": 34.499}"#)
        await r.advance(PackRig.still)
        try await r.theirs(op(#"{"type": "patch", "item": "lz-1", "path": ["flightData"], "value": {"landing_hdg": "270°"}}"#))
        #expect(r.doc.flightData["landing_hdg"]?.stringValue == "270°")
        #expect(r.doc.view.mapStyle == "topo")
        #expect(r.helicopter(0)["lat"]?.numberValue?.value == 34.499)
        await r.advance(PackRig.still)
        #expect(r.sent.count == 1, "theirs is not sent back")
        #expect(r.lz.session.undoLast() == "Move")
        #expect(r.lz.session.undoLast() == nil, "theirs was no step to undo")
        #expect(r.helicopter(0)["lat"]?.numberValue?.value == 34.5)
        #expect(r.doc.flightData["landing_hdg"]?.stringValue == "270°")
        await r.advance(PackRig.still)
        #expect(r.sent.count == 2)
        #expect(same(r.sent[1], [patch(101, #"{"lat": 34.5, "lon": -84.1}"#, "Sam B. moved Chalk 1 on LZ HAWK.")]))
        #expect(r.serverData()["flightData"]?["landing_hdg"]?.stringValue == "270°")
    }

    @Test func aChangeWaitingHereGoesBeforeTheirsIsTaken() async throws {
        let r = PackRig()
        try await r.opened()
        r.editHelicopter(101, #"{"lat": 34.499}"#)
        try await r.theirs(
            op(#"{"type": "patch", "item": "lz-1", "path": ["graphics", "helicopters", {"id": 102}], "value": {"heading": 270}}"#))
        #expect(r.sent.count == 1, "ours went at once, without waiting out the pause")
        #expect(r.helicopter(0)["lat"]?.numberValue?.value == 34.499)
        #expect(r.helicopter(1)["heading"]?.numberValue?.value == 270)
        await r.advance(10_000)
        #expect(r.sent.count == 1)
        #expect(r.serverHelicopter(0)["lat"]?.numberValue?.value == 34.499)
        #expect(r.serverHelicopter(1)["heading"]?.numberValue?.value == 270)
    }

    @Test func onOneFieldTheLaterStands() async throws {
        let r = PackRig()
        try await r.opened()
        r.editHelicopter(101, #"{"heading": 45}"#)
        try await r.theirs(
            op(#"{"type": "patch", "item": "lz-1", "path": ["graphics", "helicopters", {"id": 101}], "value": {"heading": 300}}"#))
        await r.advance(10_000)
        #expect(r.serverHelicopter(0)["heading"]?.numberValue?.value == 45)
        #expect(r.helicopter(0)["heading"]?.numberValue?.value == 45)
        try await r.theirs(
            op(#"{"type": "patch", "item": "lz-1", "path": ["graphics", "helicopters", {"id": 101}], "value": {"heading": 200}}"#))
        await r.advance(10_000)
        #expect(r.helicopter(0)["heading"]?.numberValue?.value == 200)
        #expect(r.sent.count == 1)
    }

    @Test func fieldsANewerVersionWroteRideThrough() async throws {
        let r = PackRig()
        let graphics = PackRig.hawk["graphics"]!.objectValue!.setting("futureGraphics", .array([.object(op(#"{"id": "f-1"}"#))]))
        let newer = PackRig.hawk.setting("weather", .object(op(#"{"wind": "270/12"}"#))).setting("graphics", .object(graphics))
        try await r.opened(PackRig.item, [PackRig.create(PackRig.item, "lz", "LZ HAWK", newer)])
        r.editHelicopter(101, #"{"lat": 34.499}"#)
        await r.advance(PackRig.still)
        try await r.theirs(op(#"{"type": "patch", "item": "lz-1", "path": ["weather"], "value": {"wind": "300/20"}}"#))
        r.editHelicopter(101, #"{"lat": 34.498}"#)
        await r.advance(PackRig.still)
        #expect(r.sent.map(\.count) == [1, 1])
        #expect(r.serverData()["weather"]?["wind"]?.stringValue == "300/20")
        #expect(r.serverData()["graphics"]?["futureGraphics"]?.arrayValue?.count == 1)
    }

    // LZ HAWK with a landing doghouse whose heading its flight data does not have (an older client's).
    private var headless: JSONObject {
        let doghouse = op(
            #"{"id": "dh-rp", "role": "landing", "lat": 34.5, "lon": -84.103, "id_val": "[RP1]", "heading": "270°", "time": "00+00", "dist": "0", "airspeed": "0"}"#
        )
        let graphics = PackRig.hawk["graphics"]!.objectValue!.setting("doghouses", .array([.object(doghouse)]))
        return PackRig.hawk.setting("flightData", .object(JSONObject())).setting("graphics", .object(graphics))
    }

    @Test func headingsTheDoghousesGiveAreOwed() async throws {
        let r = PackRig()
        try await r.opened(PackRig.item, [PackRig.create(PackRig.item, "lz", "LZ HAWK", headless)])
        await r.advance(PackRig.still)
        #expect(r.sentLines == ["Sam B. changed the landing heading to 270° on LZ HAWK."])
        await r.advance(10_000)
        #expect(r.sent.count == 1)
    }

    @Test func openingAFinishedPacksLzSendsAndSaysNothing() async throws {
        let r = PackRig()
        try r.pack(PackRig.pack, [PackRig.create(PackRig.item, "lz", "LZ HAWK", headless)])
        r.server.finish(PackRig.pack, by: PackRig.colin.id)
        try await r.start()
        await r.openPack()
        await r.openItem()
        await r.advance(10_000)
        #expect(r.sent.isEmpty)
        #expect(r.refusals.isEmpty)
    }

    // MARK: What the pack will not take

    @Test func aReadOnlyPacksLzRefusesEveryEditInWords() async throws {
        let r = PackRig()
        try await r.opened()
        r.server.setRole(PackRig.pack, PackRig.sam.id, "viewer", by: PackRig.colin.id)
        await r.hear()
        #expect(r.workspace.lock?.reason == "You can view OP DK but not change it.")
        r.editHelicopter(101, #"{"lat": 1}"#)
        #expect(r.helicopter(0)["lat"]?.numberValue?.value == 34.5)
        #expect(r.lz.error == "You can view OP DK but not change it.")
        #expect(r.lz.boundary.start() == "You can view OP DK but not change it.")
        #expect(r.lz.rename("x") == "You can view OP DK but not change it.")
        r.lz.analyze()
        #expect(r.lz.analysis.status == .idle)
        #expect(await r.lz.newAt(LatLon(lat: 34, lon: -84)) == nil)
        #expect(r.lz.error == PackFacts.nothingNew)
        // Looking is not changing: the LZ box is each person's own.
        r.lz.setBoundaryShown(false)
        await r.advance(10_000)
        #expect(!r.doc.view.showLZOutline)
        #expect(r.sent.isEmpty && r.refusals.isEmpty)
    }

    @Test func aChangeStillWaitingWhenThePackIsFinishedIsPutBack() async throws {
        let r = PackRig()
        try await r.opened()
        r.editHelicopter(101, #"{"lat": 34.3}"#)
        await r.finish()
        #expect(r.helicopter(0)["lat"]?.numberValue?.value == 34.5)
        #expect(r.refusals == [.refused(pack: PackRig.pack, localId: PackRig.local, reason: "read_only")])
        await r.advance(10_000)
        #expect(r.sent.isEmpty && r.refusals.count == 1)
    }

    @Test func aPackFinishedWhileAChangeWasOnItsWayKeepsItAsMyEdits() async throws {
        let r = PackRig()
        try await r.opened()
        var finished = false
        r.server.onCall = { call in
            if call == .ops && !finished {
                finished = true
                r.server.finish(PackRig.pack, by: PackRig.colin.id)
            }
        }
        r.editHelicopter(101, #"{"lat": 34.4}"#)
        await r.advance(PackRig.still)
        #expect(r.helicopter(0)["lat"]?.numberValue?.value == 34.5)
        #expect(r.notices.contains { if case .dropped(_, _, let reasons) = $0 { reasons == ["pack_finished"] } else { false } })
        await r.advance(10_000)
        #expect(r.keeper.records.isEmpty, "waiting for the person while the pack is open")
        _ = await r.workspace.closePack()
        await r.time.settle()
        let kept = try #require(r.keeper.records.first?.version)
        #expect(kept.name == "LZ HAWK (my edits)")
        #expect(kept.data["graphics"]?["helicopters"]?.arrayValue?.first?["lat"]?.numberValue?.value == 34.4)
    }

    @Test func aChangeMadeWhilePausedStaysAndGoesOnceTheAccountIsBack() async throws {
        let r = PackRig()
        try await r.opened()
        r.server.setFeature(PackRig.sam.id, false)
        await r.hear()
        #expect(r.workspace.glance?.status == .paused)
        r.editHelicopter(101, #"{"lat": 34.3}"#)
        await r.advance(10_000)
        #expect(r.helicopter(0)["lat"]?.numberValue?.value == 34.3, "not put back")
        #expect(r.sent.isEmpty && r.refusals.isEmpty)
        r.server.setFeature(PackRig.sam.id, true)
        try await r.start()
        await r.advance(10_000)
        #expect(r.sent.count == 1)
        #expect(r.serverHelicopter(0)["lat"]?.numberValue?.value == 34.3)
        #expect(r.keeper.records.isEmpty)
    }

    @Test func aChangeMadeWhilePausedIsKeptWhenItsLzIsClosedFirst() async throws {
        let r = PackRig()
        try await r.opened()
        r.server.setFeature(PackRig.sam.id, false)
        await r.hear()
        r.editHelicopter(101, #"{"lat": 34.3}"#)
        await r.lz.close(PackRig.local)
        await r.time.settle()
        #expect(r.keeper.records.first?.version.name == "LZ HAWK (my edits)")
        #expect(r.notices.contains { if case .kept(_, _, _, let reasons) = $0 { reasons == ["paused"] } else { false } })
        #expect(r.sent.isEmpty)
    }

    // MARK: An item, or a pack, that is not there any more

    @Test func anItemRemovedElsewhereClosesTheEditorAndKeepsWhatHadNotGone() async throws {
        let r = PackRig()
        try await r.opened()
        r.editHelicopter(101, #"{"lat": 34.3}"#)
        try await r.theirs(op(#"{"type": "item.delete", "item": "lz-1"}"#))
        #expect(r.lz.session.active == nil)
        let kept = try #require(r.keeper.records.first)
        #expect(kept.version.name == "LZ HAWK (my edits)" && kept.version.kind == "lz")
        #expect(
            r.notices.contains {
                if case .itemRemoved(PackRig.pack, PackRig.local, "LZ HAWK", let saved?) = $0 {
                    saved.libraryUuid == kept.libraryUuid
                } else {
                    false
                }
            })
        await r.advance(10_000)
        #expect(r.sent.isEmpty)
    }

    @Test func anItemRemovedWithNothingUnsentKeepsNothing() async throws {
        let r = PackRig()
        try await r.opened()
        try await r.theirs(op(#"{"type": "item.delete", "item": "lz-1"}"#))
        #expect(r.lz.session.active == nil && r.keeper.records.isEmpty)
    }

    @Test func anotherAccountsPacksNeverKeepThisPersonsChange() async throws {
        let r = PackRig()
        try await r.opened()
        r.editHelicopter(101, #"{"lat": 34.3}"#)
        try await r.engine.enable(PackRig.colin)
        await r.time.settle()
        await r.advance(10_000)
        #expect(r.lz.session.active == nil)
        #expect(r.keeper.records.isEmpty)
    }

    @Test func anAnalysisComeBackOnceAnotherLzIsOpenGoesToItsOwn() async throws {
        let r = PackRig()
        try await r.opened(
            PackRig.item,
            [PackRig.create("lz-1", "lz", "LZ HAWK", PackRig.hawk), PackRig.create("lz-2", "lz", "LZ CROW", PackRig.hawk)])
        await r.openItem("lz-2")
        let done = try await r.lz.session.update(PackRig.local) {
            DiagramOps.setAnalysisDraft($0, .object(op(#"{"gridElevation": "1300"}"#)))
        }
        #expect(done)
        await r.time.settle()
        #expect(r.serverData()["analysis"]?["gridElevation"]?.stringValue == "1300")
        #expect(r.doc.name == "LZ CROW")
    }
}
