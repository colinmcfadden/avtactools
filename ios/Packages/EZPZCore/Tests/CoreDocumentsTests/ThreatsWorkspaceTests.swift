import CoreFormats
import CoreJS
import CoreModel
import CoreNetwork
import CoreSync
import CoreTesting
import Foundation
import Testing

@testable import CoreDocuments

/// The server as the masks and the KMZ need it, scripted: each ask is held until the test answers it.
@MainActor
final class ScriptedThreatApi: ThreatApi {
    var asked: [(at: LatLon, radars: JSONTree)] = []
    var bodies: [JSONTree] = []
    var answer: () throws -> ThreatMaskDto = {
        ThreatMaskDto(bounds: [[34, -85], [35, -84]], radars: [.init(type: 0, png: "data:image/png;base64,AAAA")])
    }
    var file: () throws -> Data = { Data("PK".utf8) }
    var gate: CheckedContinuation<Void, Never>?
    var holding = false

    func threatMask(at: LatLon, radars: JSONTree) async throws -> ThreatMaskDto {
        asked.append((at, radars))
        if holding { await withCheckedContinuation { gate = $0 } }
        return try answer()
    }

    func threatsKmz(_ body: JSONTree) async throws -> Data {
        bodies.append(body)
        return try file()
    }
}

@MainActor
final class WorkspaceRig {
    let device: ThreatRig
    let api = ScriptedThreatApi()
    let display = ThreatDisplay()
    let pause = ManualWait()
    let masks: ThreatMasks
    let threats: ThreatsWorkspace

    init() {
        device = ThreatRig()
        masks = ThreatMasks(api: api, store: device.store, display: display, wait: pause.wait)
        threats = ThreatsWorkspace(store: device.store, masks: masks, display: display, api: api) { threats, _ in
            Data(threats.map(\.name).joined(separator: ",").utf8)
        }
    }

    func open(threats on: Bool = true, cloudSave: Bool = true) async {
        await threats.opened(account: "1", threats: on, cloudSave: cloudSave)
    }

    /// The threats have been still a moment.
    func stillness() async {
        await settle()
        pause.release()
        await settle()
    }
}

/// Android's `ThreatMasksTest`, `ThreatDisplayTest`, `ThreatsViewModelTest` and `ThreatTransferTest`.
@MainActor
@Suite struct ThreatsWorkspaceTests {
    let here = LatLon(lat: 34.5, lon: -84.2)

    // MARK: Masks

    @Test func eachThreatsMaskIsAskedForByItselfOnceStillAndKeptWithIt() async throws {
        let r = WorkspaceRig()
        await r.open()
        let id = r.device.store.add(sam())
        await settle()
        #expect(r.api.asked.isEmpty)
        await r.stillness()
        #expect(r.api.asked.count == 1)
        // Its place and its radars, and nothing else about it.
        #expect(r.api.asked[0].at == here)
        #expect(r.api.asked[0].radars == ThreatSets.subjectOf(sam())["radars"])
        #expect(r.masks.state(id) == .ready(try #require(r.masks.drawn[id])))
        #expect(r.masks.drawn[id]?.south == 34)
        // In the set's document, as the web keeps it, so a restart asks nothing.
        await r.device.store.flush()
        let saved = try #require(try await r.device.saved().first).data
        #expect(saved["threats"]?.arrayValue?[0].objectValue?["mask"]?.objectValue?["for"] != nil)
        r.device.restart()
        let again = ThreatMasks(api: r.api, store: r.device.store, display: r.display, wait: r.pause.wait)
        again.automatic = true
        await r.device.store.attach("1", saves: true)
        await r.stillness()
        #expect(again.drawn[id] != nil)
        #expect(r.api.asked.count == 1)
    }

    @Test func aMovedThreatsMaskIsNotDrawnAndANewOneIsAskedForWhereItStops() async {
        let r = WorkspaceRig()
        await r.open()
        let id = r.device.store.add(sam())
        await r.stillness()
        r.device.store.previewMove(id, to: LatLon(lat: 34.6, lon: -84.2))
        r.device.store.previewMove(id, to: LatLon(lat: 34.7, lon: -84.2))
        #expect(r.masks.state(id) == .outOfDate)
        #expect(r.masks.drawn.isEmpty)
        r.device.store.settle()
        await r.stillness()
        #expect(r.api.asked.map(\.at.lat) == [34.5, 34.7])
        #expect(r.masks.drawn[id] != nil)
    }

    @Test func aMaskThatCouldNotBeHadIsNotAskedForAgainUntilTheThreatChangesOrThePersonAsks() async {
        let r = WorkspaceRig()
        await r.open()
        r.api.answer = { throw ApiError(status: 502, code: nil, message: "KeyError: 'dem'") }
        let id = r.device.store.add(sam())
        await r.stillness()
        #expect(r.masks.state(id) == .failed("There is no terrain data for this area."))
        r.device.store.setVisible(id, true)
        await r.stillness()
        #expect(r.api.asked.count == 1)
        r.api.answer = { throw ApiError(.network(requestMayHaveBeenSent: false), status: 0, code: nil, message: "x") }
        r.masks.show(id)
        await settle()
        #expect(r.masks.state(id) == .failed("There is no connection to the server, so the mask could not be worked out."))
        r.device.store.move(id, to: LatLon(lat: 35, lon: -84))
        r.api.answer = { ThreatMaskDto(bounds: [[34, -85], [35, -84]], radars: []) }
        await r.stillness()
        #expect(r.api.asked.count == 3)
        #expect(r.masks.drawn[id]?.images == [])
    }

    @Test func noMaskIsAskedForOfAHiddenThreatOneTurnedOffHereOrOneWithRingsOnly() async {
        let r = WorkspaceRig()
        await r.open()
        let ids = r.device.store.addAll([sam("A"), sam("B"), sam("C")])
        r.device.store.setVisible(ids[0], false)
        r.display.setMask(ids[1], false)
        var rings = sam("C")
        rings.radars = rings.radars.map { radar in
            var radar = radar
            radar.showMask = false
            return radar
        }
        r.device.store.replace(ids[2], rings)
        await r.stillness()
        #expect(r.api.asked.isEmpty)
        #expect(r.masks.state(ids[1]) == .off)
        await r.masks.request(ids[2])
        #expect(r.masks.state(ids[2]) == .failed(ThreatMasks.nothingToShow))
        #expect(r.api.asked.isEmpty)
        // Shown again here: one that is still its own is drawn without asking.
        r.masks.show(ids[1])
        await r.stillness()
        #expect(r.api.asked.count == 1)
        r.masks.hide(ids[1])
        #expect(r.masks.drawn.isEmpty)
        r.masks.show(ids[1])
        await r.stillness()
        #expect(r.api.asked.count == 1)
        #expect(r.masks.drawn.count == 1)
    }

    @Test func theyAreAskedForOneAtATimeAndNoneForAnAccountWithoutThreats() async {
        let r = WorkspaceRig()
        await r.open()
        r.api.holding = true
        r.device.store.addAll([sam("A"), sam("B", lat: 34.6)])
        await r.stillness()
        #expect(r.api.asked.count == 1)
        let first = r.device.store.entries[0].id
        #expect(r.masks.state(first) == .working)
        // Gone while the server worked: no mask to keep, and the next is asked for.
        r.device.store.remove(first)
        r.api.holding = false
        r.api.gate?.resume()
        await settle()
        #expect(r.api.asked.count == 2)
        #expect(r.masks.drawn.count == 1)

        let off = WorkspaceRig()
        await off.open(threats: false)
        off.device.store.add(sam())
        await off.stillness()
        #expect(off.api.asked.isEmpty)
        #expect(off.threats.entries.isEmpty)
        #expect(off.threats.bringIn([sam()], name: "X") == nil)
    }

    // MARK: The form

    @Test func theFormKeepsNothingUntilSaveAndSaysWhatIsWrong() async {
        let r = WorkspaceRig()
        await r.open()
        r.threats.beginAdd(at: nil)
        #expect(r.threats.editing == nil)
        #expect(r.threats.error == "Move the map to where the threat should go first.")
        r.threats.beginAdd(at: here)
        #expect(r.threats.editing?.draft.name == "Threat 1")
        #expect(r.threats.editing?.changed == false)
        r.threats.editing?.draft.radars[0].rangeNmi = "far"
        r.threats.saveEdit()
        #expect(r.threats.editing?.error == "Detection range is not a number.")
        #expect(r.threats.entries.isEmpty)
        r.threats.editing?.draft.radars[0].rangeNmi = "30"
        r.threats.formNudge(0, 3280.839895)
        #expect(r.threats.formToText("nowhere at all") != nil)
        #expect(r.threats.editing?.changed == true)
        r.threats.saveEdit()
        #expect(r.threats.editing == nil)
        #expect(r.threats.notice == "Threat added.")
        let entry = r.threats.entries[0]
        #expect(r.threats.held == entry.id)
        #expect(entry.threat.lon > here.lon)
        #expect(ThreatWords.reach(entry.threat.radars) == "Detect 30 nm · Engage 15 nm")
        // Closing the form leaves the threat as it was; one removed meanwhile closes it.
        r.threats.beginEdit(entry.id)
        r.threats.editing?.draft.name = "OTHER"
        r.threats.cancelEdit()
        #expect(r.threats.entries[0].threat.name == "Threat 1")
        r.threats.beginEdit(entry.id)
        r.device.store.remove(entry.id)
        r.threats.saveEdit()
        #expect(r.threats.notice == "That threat is no longer here.")
        #expect(r.threats.entries.isEmpty)
    }

    @Test func aDragMovesTheThreatByTheGroundTheFingerTravelled() async {
        let r = WorkspaceRig()
        await r.open()
        let id = r.device.store.add(sam())
        #expect(r.threats.pickUp(id, at: LatLon(lat: 34.501, lon: -84.201)))
        r.threats.dragged(to: LatLon(lat: 34.601, lon: -84.101))
        r.threats.dragEnded()
        let t = r.threats.entries[0].threat
        #expect(abs(t.lat - 34.6) < 1e-9 && abs(t.lon + 84.1) < 1e-9)
        #expect(r.threats.held == id)
        // A hidden threat is never held, and hiding the one held puts it down.
        r.threats.toggleVisible(id)
        #expect(r.threats.held == nil)
        r.threats.hold(id)
        #expect(r.threats.held == nil)
    }

    @Test func signingOutLetsGoOfWhatWasBeingDone() async {
        let r = WorkspaceRig()
        await r.open()
        r.threats.beginEdit(r.device.store.add(sam()))
        await r.threats.signedOut()
        #expect(r.threats.editing == nil)
        #expect(r.threats.held == nil)
        #expect(r.threats.entries.isEmpty)
    }

    // MARK: Files

    @Test func aFileComesInAsItsOwnSetAndGoesOutWholeOrASetAtATime() async throws {
        let r = WorkspaceRig()
        await r.open()
        r.device.store.add(sam("A"))
        #expect(r.threats.bringIn([sam("B", lat: 34), sam("C", lat: 35)], name: "north.ths") == LatLon(lat: 34.5, lon: -84.2))
        let north = r.device.store.sets[1].id
        r.device.store.setVisible(r.device.store.entries[1].id, false)
        // Hidden ones too: hiding is how the map looks, not what the mission holds.
        let all = try #require(await r.threats.ths())
        #expect(all.fileName == "threats.ths")
        #expect(String(decoding: all.bytes, as: UTF8.self) == "A,B,C")
        let one = try #require(await r.threats.ths(north))
        #expect(String(decoding: one.bytes, as: UTF8.self) == "B,C")
        #expect(r.api.bodies.isEmpty)
        #expect(await r.threats.ths(named: "MISSION 1.msnx")?.fileName == "MISSION 1.ths")

        let kmz = try #require(await r.threats.kmz(north, format: .kmz))
        #expect(kmz.bytes == Data("PK".utf8))
        let body = try #require(r.api.bodies.first?.objectValue)
        #expect(body["sets"]?.arrayValue?.count == 1)
        #expect(body["sets"]?.arrayValue?[0].objectValue?["threats"]?.arrayValue?[0].objectValue?["mask"] == nil)
        r.api.file = { throw ApiError(status: 500, code: nil, message: "Traceback") }
        #expect(await r.threats.kmz(format: .kml) == nil)
        #expect(r.threats.error == "The server could not make the file. Try again in a moment.")
        #expect(r.threats.making == nil)
    }

    @Test func tooManyThreatsForOneFileAreRefusedBeforeAnythingIsSent() async {
        let r = WorkspaceRig()
        await r.open()
        r.device.store.addAll(Array(repeating: sam(), count: 1001))
        #expect(await r.threats.kmz(format: .kmz) == nil)
        #expect(r.threats.error == "At most 1,000 threats can go in one file. Send one set at a time.")
        #expect(r.api.bodies.isEmpty)
        #expect(r.threats.bringIn(Array(repeating: sam(), count: 1001), name: "X") == nil)
    }

    // MARK: The review

    @Test func theReviewOffersThreatsWhereTheAccountKeepsThem() async throws {
        let file = (name: "north ga.ths", bytes: try Fixtures.bytes("sqlite/threats.ths"))
        let queue = ImportQueue()
        await queue.add([file])
        #expect(queue.waiting[0].detected.error == "Threats are turned off for this account, so this file cannot be brought in.")
        #expect(queue.importable == 0)
        queue.cancel()

        var brought: (Int, String)?
        queue.threatsPlace = { .library }
        queue.bringThreats = { threats, name in
            brought = (threats.count, name)
            return true
        }
        await queue.add([file])
        #expect(queue.waiting[0].places == [.library])
        await queue.run()
        #expect(brought?.1 == "NORTH GA")
        #expect((brought?.0 ?? 0) > 0)
        #expect(queue.takeOutcomes() == ["Brought in north ga.ths."])
    }

    @Test func theDisplayRemembersTheNewestAndOnlyTakesAway() {
        let rings = InMemoryIdListStore()
        let display = ThreatDisplay(rings: rings)
        #expect(display.ringsOn("a"))
        for i in 0..<(ThreatDisplay.max + 5) { display.setRings("t\(i)", false) }
        #expect(rings.kept.count == ThreatDisplay.max)
        #expect(display.ringsOn("t0"))
        #expect(!ThreatDisplay(rings: rings).ringsOn("t504"))
        display.setRings("t504", true)
        #expect(display.ringsOn("t504"))
    }
}
