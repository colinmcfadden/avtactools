import CoreJS
import CoreMissionPacks
import CoreModel
import CoreSyncTesting
import Foundation

/// A server (the fake, or the real one) and the people and devices that use it. What the owner does outside the operation stream goes
/// through the server's own routes, as the screens will; what a device does goes through its `PackEngine`.
@MainActor
public protocol PackEnv {
    /// A new account with Mission Packs on, called `name`.
    func person(_ name: String) async throws -> PackPerson
    /// A new device signed in as `person`, with a copy of its own and a library of its own.
    func device(_ label: String, _ person: PackPerson) async throws -> PackDevice
    /// A new pack owned by `owner`: its uuid.
    func createPack(_ owner: PackPerson, _ name: String) async throws -> String
    /// `member` in `pack` as `role`, let in by its `owner` (on the real server: invited by email, the link accepted).
    func addMember(_ pack: String, _ owner: PackPerson, _ member: PackPerson, _ role: String) async throws
    func setRole(_ pack: String, _ owner: PackPerson, _ member: PackPerson, _ role: String) async throws
    func removeMember(_ pack: String, _ owner: PackPerson, _ member: PackPerson) async throws
    func finish(_ pack: String, _ owner: PackPerson) async throws
    /// `ops`, made by `by` on a device the scenario does not follow, sent at once.
    func send(_ pack: String, _ by: PackPerson, _ ops: [JSONObject]) async throws
    /// The pack's log, oldest first, as `reader` reads it.
    func log(_ pack: String, _ reader: PackPerson) async throws -> [JSONObject]
    /// An item's data as the server holds it, read by `reader`; nil when the pack has no such item.
    func data(_ pack: String, _ reader: PackPerson, _ item: String) async throws -> JSONTree?
    /// One page of the log is `size` events from now on; an item may grow to `bytes` at most. Only the fake can be told.
    func pageSize(_ size: Int)
    func limitItemSize(_ bytes: Int)
}

/// The scenarios' world on `FakePackServer`, with each device's copy in a store `stores` makes (in memory here; GRDB in EZPZData).
@MainActor
public final class FakePackEnv: PackEnv {
    public let server = FakePackServer()
    private let stores: () throws -> any PackStore
    private let timing: PackTiming
    private var people = 0
    private var packs = 0

    public init(stores: @escaping () throws -> any PackStore = { InMemoryPackStore() }, timing: PackTiming = PackScenarioBook.timing) {
        self.stores = stores
        self.timing = timing
    }

    public func person(_ name: String) -> PackPerson {
        people += 1
        server.person(people, name)
        return PackPerson(user: PackUser(id: people, name: name), email: "person\(people)@example.com")
    }

    public func device(_ label: String, _ person: PackPerson) throws -> PackDevice {
        let network = Network()
        return PackDevice(label, person, api: DeviceApi(server, network), network: network, store: try stores(), timing: timing)
    }

    public func createPack(_ owner: PackPerson, _ name: String) -> String {
        packs += 1
        server.createPack("p-\(packs)", name, owner: owner.user.id)
        return "p-\(packs)"
    }

    public func addMember(_ pack: String, _ owner: PackPerson, _ member: PackPerson, _ role: String) {
        server.addMember(pack, member.user.id, role, by: owner.user.id)
    }

    public func setRole(_ pack: String, _ owner: PackPerson, _ member: PackPerson, _ role: String) {
        server.setRole(pack, member.user.id, role, by: owner.user.id)
    }

    public func removeMember(_ pack: String, _ owner: PackPerson, _ member: PackPerson) {
        server.remove(pack, member.user.id, by: owner.user.id)
    }
    public func finish(_ pack: String, _ owner: PackPerson) { server.finish(pack, by: owner.user.id) }
    public func send(_ pack: String, _ by: PackPerson, _ ops: [JSONObject]) throws { try server.elsewhere(pack, by.user.id, ops) }
    public func log(_ pack: String, _: PackPerson) -> [JSONObject] { server.log(pack) }
    public func data(_ pack: String, _: PackPerson, _ item: String) -> JSONTree? { server.data(pack, item) }
    public func pageSize(_ size: Int) { server.pageSize = size }
    public func limitItemSize(_ bytes: Int) { server.maxItemBytes = bytes }
}

/// One rule of how packs behave, as a story between devices. `fakeOnly` ones need what only the fake server can be told.
public struct PackScenario: Sendable, CustomStringConvertible {
    public let name: String
    public let fakeOnly: Bool
    public let run: @MainActor @Sendable (any PackEnv) async throws -> Void

    init(_ name: String, fakeOnly: Bool = false, run: @escaping @MainActor @Sendable (any PackEnv) async throws -> Void) {
        self.name = name
        self.fakeOnly = fakeOnly
        self.run = run
    }

    public var description: String { name }
}

/// How mission packs behave between people and devices, as scenarios (Android's `PackScenarioBook`): plain functions any runner can run,
/// in real time, against the fake server and the real one and through each store. Running the same stories against both is what keeps the
/// fake from drifting from what the server does.
///
/// Each starts from OP DK: Colin's pack, Sam an editor in it, and LZ HAWK (landing heading 270) made by Colin, open on Colin's device A
/// and Sam's device B. Neither device has a live stream: each asks for what is new every so often.
@MainActor
public enum PackScenarioBook {
    /// Fast enough that a story takes a second or two, against the fake or the real server.
    public nonisolated static let timing = PackTiming(poll: 100, presence: 10, retry: [50, 100, 200], eventsPage: 500)

    public nonisolated static let all: [PackScenario] = [
        PackScenario("two people change different fields of one LZ/PZ at once: both stand, on the server and on both devices") { env in
            let s = try await opDk(env)
            s.b.network.offline = true  // Sam's waits on his device, so the two cross
            try expectEqual(nil, try await s.a.edit(heading(90)))
            try expectEqual(nil, try await s.b.edit(notes("dusty")))
            try expectEqual(90, s.a.heading)  // each shown at once, where it was made
            try expectEqual("dusty", s.b.notes)
            try await s.a.sent(s.pack)
            s.b.online()
            try await s.b.sent(s.pack)
            let data = try await env.data(s.pack, s.colin, "lz-1")
            try expectEqual(90, heading(of: data))
            try expectEqual("dusty", notes(of: data))
            try await eventually("both devices show both changes") { [s.a, s.b].allSatisfy { $0.heading == 90 && $0.notes == "dusty" } }
        },
        PackScenario("two people change the same field: the change that reaches the pack later stands, everywhere") { env in
            let s = try await opDk(env)
            s.b.network.offline = true
            try expectEqual(nil, try await s.b.edit(heading(180)))  // made first, but it reaches the pack second
            try expectEqual(nil, try await s.a.edit(heading(90)))
            try await s.a.sent(s.pack)
            s.b.online()
            try await s.b.sent(s.pack)
            try expectEqual(180, try await s.serverHeading())
            try await eventually("both devices show the later one") { s.a.heading == 180 && s.b.heading == 180 }
        },
        PackScenario("a pack finished while a device was offline: what it made is dropped, and kept as NAME (my edits) once closed") {
            env in
            let s = try await opDk(env)
            s.b.network.offline = true
            try expectEqual(nil, try await s.b.edit(heading(45)))
            try await env.finish(s.pack, s.colin)
            s.b.online()
            try await eventually("Sam's device hears the pack is finished") {
                try await s.b.stored(s.pack)?.dropped.count == 1 && s.b.state?.readOnly == true
            }
            let held = try required(try await s.b.stored(s.pack))
            try expectEqual(["pack_finished"], held.dropped.map(\.reason))
            try expect(held.pending.isEmpty, "nothing waits")
            try expectEqual(270, try await s.serverHeading())  // nothing of it reached the pack
            try await eventually("the pack's version is shown") { s.b.heading == 270 }
            try expectEqual("read_only", try await s.b.edit(heading(50)))
            try await eventually("Sam's device is told") {
                s.b.told { if case .dropped(_, _, ["pack_finished"]) = $0 { true } else { false } }
            }
            try expect(s.b.keeper.records.isEmpty, "open: they wait for the person")
            await s.b.close()
            try await eventually("kept in Sam's library once the pack is closed") {
                try await s.b.stored(s.pack)?.dropped.isEmpty == true && !s.b.keeper.records.isEmpty
            }
            try s.b.keptOnce("LZ HAWK (my edits)", heading: 45)
            // Told once it is on the device and in the library, which a check of those can see first.
            try await eventually("Sam's device is told, and the library's new record is sent up") {
                s.b.told { if case .kept(_, "OP DK", _, _) = $0 { true } else { false } } && s.b.backgroundSyncs > 0
            }
        },
        PackScenario("someone made a viewer: their edits are refused, those they made offline are kept, and nothing reaches the pack") {
            env in
            let s = try await opDk(env)
            try await env.setRole(s.pack, s.colin, s.sam, "viewer")
            try await eventually("Sam's device hears he may only view") { s.b.state?.readOnly == true }
            try expectEqual("read_only", try await s.b.edit(heading(10)))
            try await env.setRole(s.pack, s.colin, s.sam, "editor")
            try await eventually("and that he may edit again") { s.b.state?.readOnly == false }
            s.b.network.offline = true
            try expectEqual(nil, try await s.b.edit(heading(15)))
            try await env.setRole(s.pack, s.colin, s.sam, "viewer")
            s.b.online()
            try await eventually("what he made offline is refused") { try await s.b.stored(s.pack)?.dropped.map(\.reason) == ["read_only"] }
            try expectEqual(270, try await s.serverHeading())
            await s.b.close()
            try await eventually("and kept in his library") { s.b.keeper.records.count == 1 }
            try s.b.keptOnce("LZ HAWK (my edits)", heading: 15)
        },
        PackScenario("a brief is open to everyone in every state of the pack, and nothing else is") { env in
            // docs/MISSION_BRIEF.md §3: the server takes a batch whose every operation is on a brief in a read-only pack.
            let s = try await opDk(env)
            try await env.send(
                s.pack, s.colin,
                [
                    op(
                        #"{"type": "item.create", "item": "br-1", "kind": "brief", "name": "OP DK BRIEF", "data": {"version": 1, "answers": {}}}"#
                    )
                ])
            try await eventually("both devices have the brief") { s.a.item("br-1") != nil && s.b.item("br-1") != nil }
            // The server's own words for a brief made with no sentence of its client's.
            let said = try await env.log(s.pack, s.colin).compactMap { $0["summary"]?.stringValue }
            try expect(said.contains("Colin P. added the brief \"OP DK BRIEF\"."), "the log says so: \(said)")

            try await env.setRole(s.pack, s.colin, s.sam, "viewer")
            try await eventually("Sam's device hears he may only view") { s.b.state?.readOnly == true }
            try expectEqual(nil, try await s.b.edit(answer("2.b", "500-1 day")))
            try expectEqual("read_only", try await s.b.edit(heading(10)))
            // One edit with anything else in it is not a brief's.
            try expectEqual("read_only", try await s.b.edit(answer("2.d", "11:15"), heading(10)))
            try await s.b.sent(s.pack)
            try expectEqual("500-1 day", answer(in: try await env.data(s.pack, s.colin, "br-1"), "2.b"))

            // Waiting on Sam's device when the pack is finished: the brief edit still goes, the LZ/PZ's is refused and kept as his own.
            try await env.setRole(s.pack, s.colin, s.sam, "editor")
            try await eventually("and that he may edit again") { s.b.state?.readOnly == false }
            s.b.network.offline = true
            try expectEqual(nil, try await s.b.edit(heading(45)))
            try expectEqual(nil, try await s.b.edit(answer("3.a", "Insert the teams.")))
            try await env.finish(s.pack, s.colin)
            s.b.online()
            try await eventually("the brief edit reaches the finished pack") {
                answer(in: try await env.data(s.pack, s.colin, "br-1"), "3.a") == "Insert the teams."
            }
            try await eventually("and the other is refused") {
                let held = try await s.b.stored(s.pack)
                return held?.pending.isEmpty == true && held?.dropped.map(\.reason) == ["pack_finished"]
            }
            try expectEqual(270, try await s.serverHeading())
            try expectEqual(nil, try await s.a.edit(answer("5.a.iii", "standard")))  // the owner too, in the pack he finished
            try await s.a.sent(s.pack)
            try expectEqual("standard", answer(in: try await env.data(s.pack, s.colin, "br-1"), "5.a.iii"))
            try await eventually("everyone sees every answer") {
                [s.a, s.b].allSatisfy { answer(in: $0.item("br-1")?.data, "5.a.iii") == "standard" }
            }
        },
        PackScenario("someone removed from the pack: it is gone for them, what waited is kept, and the device forgets the pack") { env in
            let s = try await opDk(env)
            s.b.network.offline = true
            try expectEqual(nil, try await s.b.edit(heading(33)))
            try await env.removeMember(s.pack, s.colin, s.sam)
            s.b.online()
            try await eventually("the pack is gone for Sam") { s.b.state?.status == .gone }
            try await eventually("what he had waiting is kept, and the device forgets the pack") {
                try await s.b.stored(s.pack) == nil && s.b.keeper.records.count == 1
            }
            try s.b.keptOnce("LZ HAWK (my edits)", heading: 33)
            try await eventually("Sam's device is told the pack is gone") { s.b.told { if case .gone = $0 { true } else { false } } }
            try expectEqual("gone", try await s.b.edit(heading(34)))
            try expectEqual(270, try await s.serverHeading())
        },
        PackScenario("an answer lost after the pack took the batch: the batch goes again, unchanged, and is applied once") { env in
            let s = try await opDk(env)
            s.b.network.loseNextAnswers()
            try expectEqual(nil, try await s.b.edit(heading(120)))
            let id = s.b.opIds.last!
            try await s.b.sent(s.pack)
            try expectEqual(1, try await s.logged(id))
            try expectEqual(120, try await s.serverHeading())
            try await eventually("Colin sees it") { s.a.heading == 120 }
        },
        PackScenario("a batch out when the app was ended: the pack's events confirm it at the next start, and it is never applied twice") {
            env in
            let s = try await opDk(env)
            // In the back, as an app about to be ended is: no poll hears the pack take the batch before the app is ended with it out.
            s.b.engine.foreground(false)
            let answer = s.b.network.holdNextAnswer()
            try expectEqual(nil, try await s.b.edit(heading(77)))
            let id = s.b.opIds.last!
            try await eventually("the pack took it") { try await s.serverHeading() == 77 }
            try expectEqual([.sent], try await s.b.stored(s.pack)?.pending.map(\.state))  // written as sent before it went
            // The app ended with the batch out, and started again; the old answer reaches nobody.
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                answer.open()
            }
            try await s.b.restart()
            try await s.b.sent(s.pack)
            try await eventually("the pack is followed again") { s.b.state?.status == .polling && s.b.heading == 77 }
            try expectEqual(1, try await s.logged(id))
        },
        PackScenario("a long time offline, across restarts: the copy is shown and edited, and everything goes once, in order") { env in
            let s = try await opDk(env)
            s.b.network.offline = true
            try expectEqual(nil, try await s.b.edit(heading(10)))
            try expectEqual(nil, try await s.b.edit(notes("wet")))
            try await s.b.restart()
            try await eventually("the device's copy is shown with no signal") { s.b.state?.status == .offline }
            try expectEqual(10, s.b.heading)
            try expectEqual(nil, try await s.b.edit(heading(30)))
            // A background sync with no signal leaves it all, and ends at once rather than spend its minute waiting for a way through.
            let began = ContinuousClock.now
            try expectEqual(.retry, try await s.b.drainInBackground(timeout: 60_000))
            try expect(ContinuousClock.now - began < .seconds(10), "it did not wait")
            try expectEqual(3, try await s.b.stored(s.pack)?.pending.count)
            s.b.network.offline = false
            try expectEqual(.done, try await s.b.drainInBackground(timeout: 20_000))
            try expectEqual(0, try await s.b.stored(s.pack)?.pending.count)
            let logged = try await env.log(s.pack, s.colin).compactMap { $0["client_op_id"]?.stringValue }
            try expectEqual(s.b.opIds, logged.filter(s.b.opIds.contains))  // each once, in the order made
            let data = try await env.data(s.pack, s.colin, "lz-1")
            try expectEqual(30, heading(of: data))
            try expectEqual("wet", notes(of: data))
            try await s.b.enable()
            await s.b.open(s.pack)
            try await eventually("opened again, in step") { s.b.state?.status == .polling && s.b.heading == 30 && s.b.notes == "wet" }
        },
        PackScenario("a background sync after the app was ended keeps in the library what a pack refused meanwhile") { env in
            let s = try await opDk(env)
            s.b.network.offline = true
            try expectEqual(nil, try await s.b.edit(heading(61)))
            await s.b.quit()
            try await env.finish(s.pack, s.colin)
            s.b.network.offline = false
            try expectEqual(.done, try await s.b.drainInBackground(timeout: 20_000))
            try s.b.keptOnce("LZ HAWK (my edits)", heading: 61)
            let left = try required(try await s.b.stored(s.pack))
            try expect(left.pending.isEmpty && left.dropped.isEmpty, "nothing left")
            try expectEqual(270, try await s.serverHeading())
        },
        PackScenario("an edit to an item someone deleted meanwhile changes nothing, and the device says so") { env in
            let s = try await opDk(env)
            s.b.network.offline = true
            try expectEqual(nil, try await s.b.edit(heading(5)))
            try await env.send(s.pack, s.colin, [op(#"{"type": "item.delete", "item": "lz-1"}"#)])
            s.b.online()
            try await s.b.sent(s.pack)
            try await eventually("said to have changed nothing") { s.b.told { if case .ownSkipped = $0 { true } else { false } } }
            try await eventually("and the item is gone") { s.b.item("lz-1") == nil }
            try expect(try await env.data(s.pack, s.colin, "lz-1") == nil, "gone from the pack")
        },
        PackScenario("an edit that would make an item too large is refused alone, kept, and what is made after it goes", fakeOnly: true) {
            env in
            let s = try await opDk(env)
            env.limitItemSize(400)
            try expectEqual(nil, try await s.b.edit(notes(String(repeating: "x", count: 500))))
            try await eventually("the pack refuses it as too large") {
                try await s.b.stored(s.pack)?.dropped.map(\.reason) == ["item_too_large"]
            }
            try await eventually("Sam's device is told") {
                s.b.told { if case .dropped(_, _, ["item_too_large"]) = $0 { true } else { false } }
            }
            try expectEqual(nil, try await s.b.edit(heading(15)))
            try await s.b.sent(s.pack)
            let data = try await env.data(s.pack, s.colin, "lz-1")
            try expectEqual(15, heading(of: data))
            try expectEqual("", notes(of: data))  // the whole batch was rolled back
            await s.b.close()
            try await eventually("kept in Sam's library") { s.b.keeper.records.count == 1 }
            try expectEqual(500, notes(of: s.b.keeper.records.first?.version.data)?.count)
        },
        PackScenario("a device that was in the back catches up across more than one page of the log", fakeOnly: true) { env in
            let s = try await opDk(env)
            env.pageSize(3)
            s.b.engine.foreground(false)
            for n in 1...8 { try await env.send(s.pack, s.colin, [heading(100 + n)]) }
            s.b.engine.foreground(true)
            try await eventually("Sam's device has all eight") { s.b.heading == 108 }
        },
        PackScenario("a route's checkpoint moved on one device reaches the other in place, and the pack holds the route once") { env in
            let (colin, pack, a, b) = try await with(env, "rt-1", "route", "ROUTES 1", red1)
            let onA = try PackItemEditor(a, pack, "rt-1", RoutePackKind())
            let onB = try PackItemEditor(b, pack, "rt-1", RoutePackKind())
            @MainActor func at(_ editor: PackItemEditor<RoutePackKind>, _ point: String) -> LatLon? {
                editor.document?.route(red1Id)?.points.first { $0.id == point }.map { LatLon(lat: $0.lat, lon: $0.lon) }
            }
            // Colin nudges the RP north, as the app moves a point: the ground fetched for its old place goes with it, sent as null.
            onA.change { movedRp($0, lat: 34.6045) }
            try expectEqual(nil, try await onA.look())
            try await a.sent(pack)
            try expectEqual(nil, try await onA.look())  // in step: nothing more (an editor once sent the route again here)
            try await a.sent(pack)
            try expectEqual([red1Id], routeIds(try await env.data(pack, colin, "rt-1")), "the pack holds RED 1 once")
            try await eventually("Sam's editor has the RP where Colin put it") {
                try await onB.look() == nil && at(onB, "rp") == LatLon(lat: 34.6045, lon: -84.2)
            }
            try expectEqual(LatLon(lat: 34.55, lon: -84.15), at(onB, "cp1"))

            // Sam puts it at a grid while Colin, with no signal, nudges it east from where he had it: Colin's reaches the pack later.
            a.network.offline = true
            onB.change { movedRp($0, lat: 34.58, lon: -84.23) }
            try expectEqual(nil, try await onB.look())
            try await b.sent(pack)
            onA.change { movedRp($0, lon: -84.195) }
            try expectEqual(nil, try await onA.look())
            a.online()
            try await a.sent(pack)
            let later = LatLon(lat: 34.6045, lon: -84.195)
            try await eventually("both editors have the RP where Colin put it last") {
                let (first, second) = (try await onA.look(), try await onB.look())
                return first == nil && second == nil && at(onA, "rp") == later && at(onB, "rp") == later
            }
            let data = try await env.data(pack, colin, "rt-1")
            try expectEqual([red1Id], routeIds(data), "the pack still holds RED 1 once")
            let route = data?["routes"]?.arrayValue?.elements.first
            let rp = route?["points"]?.arrayValue?.first { $0["id"]?.stringValue == "rp" }
            try expectEqual([34.6045, -84.195], [rp?["lat"]?.numberValue?.value, rp?["lon"]?.numberValue?.value])
            // The ground of the point moved is gone, the others' kept.
            try expectEqual(["cp1", "sp"], route?["elevations"]?.objectValue?.entries.filter { $0.1 != .null }.map(\.0).sorted())
            for editor in [onA, onB] {
                try expectEqual(LatLon(lat: 34.55, lon: -84.15), at(editor, "cp1"))
                try expectEqual(["cp1", "sp"], editor.document?.routes.first?.elevations.keys.sorted())
            }
        },
        PackScenario("an aircraft moved north on one device and east on the other stands whole where the later move put it") { env in
            let (colin, pack, a, b) = try await with(env, "lz-1", "lz", "LZ HAWK", hawk)
            let onA = try PackItemEditor(a, pack, "lz-1", LzPackKind())
            let onB = try PackItemEditor(b, pack, "lz-1", LzPackKind())
            @MainActor func at(_ editor: PackItemEditor<LzPackKind>, _ id: String) -> [Double?] {
                let graphic = editor.document.flatMap { DiagramOps.graphic($0, "helicopters", id) }
                return [graphic?["lat"]?.numberValue?.value, graphic?["lon"]?.numberValue?.value]
            }
            // Colin, with no signal, nudges Chalk 1 north (its latitude alone changes); Sam nudges it east, and his reaches the pack first.
            a.network.offline = true
            onA.change { movedChalk1($0, lat: 34.5009) }
            try expectEqual(nil, try await onA.look())
            onB.change { movedChalk1($0, lon: -84.0988) }
            try expectEqual(nil, try await onB.look())
            try await b.sent(pack)
            a.online()
            try await a.sent(pack)
            // Colin's stands whole: his latitude and the longitude he had, never his latitude and Sam's longitude.
            try await eventually("both editors have Chalk 1 where Colin put it") {
                let (first, second) = (try await onA.look(), try await onB.look())
                return first == nil && second == nil && at(onA, "101") == [34.5009, -84.1] && at(onB, "101") == [34.5009, -84.1]
            }
            let chalk1 = try await env.data(pack, colin, "lz-1")?["graphics"]?["helicopters"]?.arrayValue?.first {
                $0["id"] == .number(101)
            }
            try expectEqual([34.5009, -84.1], [chalk1?["lat"]?.numberValue?.value, chalk1?["lon"]?.numberValue?.value])
            for editor in [onA, onB] { try expectEqual([34.501, -84.1], at(editor, "102")) }
        },
        PackScenario("a checkpoint given its first altitude on one device and its first wind on the other has both") { env in
            let (colin, pack, a, b) = try await with(env, "rt-1", "route", "ROUTES 1", red1)
            let onA = try PackItemEditor(a, pack, "rt-1", RoutePackKind())
            let onB = try PackItemEditor(b, pack, "rt-1", RoutePackKind())
            @MainActor func cp1(_ editor: PackItemEditor<RoutePackKind>) -> PointOverride? {
                editor.document?.route(red1Id)?.plan.perPoint["cp1"]
            }
            // The checkpoint has no values of its own: Colin, with no signal, gives it an altitude; Sam a wind, which arrives first.
            let wind = Wind(dirTrue: 250, speedKts: 18)
            a.network.offline = true
            onA.change { own($0) { $0.altitude = AltitudeSetting(500, "agl") } }
            try expectEqual(nil, try await onA.look())
            onB.change { own($0) { $0.wind = wind } }
            try expectEqual(nil, try await onB.look())
            try await b.sent(pack)
            a.online()
            try await a.sent(pack)
            let both = PointOverride(altitude: AltitudeSetting(500, "agl"), wind: wind)
            try await eventually("both editors have the checkpoint's altitude and its wind") {
                let (first, second) = (try await onA.look(), try await onB.look())
                return first == nil && second == nil && cp1(onA) == both && cp1(onB) == both
            }
            let held = try await env.data(pack, colin, "rt-1")?["routes"]?.arrayValue?.elements.first?["plan"]?["perPoint"]?["cp1"]
            try expectEqual(["altitude", "wind"], held?.objectValue?.keys.sorted())

            // Then each changes that altitude in part, Colin its number and Sam what it is measured from: Sam's arrives later, and is whole.
            b.network.offline = true
            onA.change { own($0) { $0.altitude = AltitudeSetting(700, "agl") } }
            try expectEqual(nil, try await onA.look())
            onB.change { own($0) { $0.altitude = AltitudeSetting(500, "msl") } }
            try expectEqual(nil, try await onB.look())
            try await a.sent(pack)
            b.online()
            try await b.sent(pack)
            let sams = AltitudeSetting(500, "msl")
            try await eventually("both editors have Sam's altitude, never Colin's number measured from the sea") {
                let (first, second) = (try await onA.look(), try await onB.look())
                return first == nil && second == nil && cp1(onA)?.altitude == sams && cp1(onB)?.altitude == sams
            }
        },
    ]

    // MARK: - OP DK

    private struct OpDk {
        let env: any PackEnv
        let colin: PackPerson
        let sam: PackPerson
        let pack: String
        let a: PackDevice
        let b: PackDevice

        @MainActor func serverHeading() async throws -> Int? { heading(of: try await env.data(pack, colin, "lz-1")) }

        /// How many times the pack's log has the edit sent as `id`.
        @MainActor func logged(_ id: String) async throws -> Int {
            try await env.log(pack, colin).count { $0["client_op_id"]?.stringValue == id }
        }
    }

    private static func opDk(_ env: any PackEnv) async throws -> OpDk {
        let data = #"{"flightData": {"landingHeading": 270}, "notes": ""}"#
        let (colin, pack, a, b) = try await with(env, "lz-1", "lz", "LZ HAWK", data)
        return OpDk(env: env, colin: colin, sam: b.person, pack: pack, a: a, b: b)
    }

    // OP DK with one item in it, open on Colin's device A and Sam's device B.
    private static func with(
        _ env: any PackEnv, _ item: String, _ kind: String, _ name: String, _ data: String
    ) async throws -> (PackPerson, String, PackDevice, PackDevice) {
        let colin = try await env.person("Colin P.")
        let sam = try await env.person("Sam B.")
        let pack = try await env.createPack(colin, "OP DK")
        try await env.addMember(pack, colin, sam, "editor")
        try await env.send(
            pack, colin,
            [op("{\"type\": \"item.create\", \"item\": \"\(item)\", \"kind\": \"\(kind)\", \"name\": \"\(name)\", \"data\": \(data)}")])
        let a = try await env.device("A", colin)
        let b = try await env.device("B", sam)
        for device in [a, b] {
            try await device.enable()
            await device.open(pack)
        }
        try await eventually("both devices have \(name)") { a.item(item) != nil && b.item(item) != nil }
        return (colin, pack, a, b)
    }

    nonisolated static func op(_ text: String) -> JSONObject { (try? JSONTree.parse(text))!.objectValue! }

    private static func heading(_ value: Int) -> JSONObject {
        op("{\"type\": \"set\", \"item\": \"lz-1\", \"path\": [\"flightData\", \"landingHeading\"], \"value\": \(value)}")
    }

    private static func notes(_ value: String) -> JSONObject {
        op("{\"type\": \"set\", \"item\": \"lz-1\", \"path\": [\"notes\"], \"value\": \"\(value)\"}")
    }

    private static func answer(_ key: String, _ value: String) -> JSONObject {
        op("{\"type\": \"set\", \"item\": \"br-1\", \"path\": [\"answers\", \"\(key)\"], \"value\": {\"value\": \"\(value)\"}}")
    }

    private static func answer(in data: JSONTree?, _ key: String) -> String? { data?["answers"]?[key]?["value"]?.stringValue }

    nonisolated static func heading(of data: JSONTree?) -> Int? {
        data?["flightData"]?["landingHeading"]?.numberValue.map { Int($0.value) }
    }
    nonisolated static func notes(of data: JSONTree?) -> String? { data?["notes"]?.stringValue }

    // MARK: - LZ HAWK and ROUTES 1

    // LZ HAWK as a client in step with today's web writes it: analysed, two aircraft.
    private nonisolated static let hawk = """
        {"schemaVersion": 2, "status": "analyzed",
        "target": {"lat": 34.5, "lon": -84.1, "mgrs": "16S GC 28864 55349"}, "mapData": {"mgrs": "16S GC 28864 55349"},
        "flightData": {"landing_hdg": "090°"},
        "analysis": {"customLZ": null, "detectedLZ": [[34.5, -84.1], [34.51, -84.1], [34.51, -84.09]], "results": {"area": 1},
                     "gridElevation": "1200", "latLong": ""},
        "graphics": {"helicopters": [{"id": 101, "lat": 34.5, "lon": -84.1, "rotation": 90, "type": "helo", "profileId": "uh60l"},
                                     {"id": 102, "lat": 34.501, "lon": -84.1, "rotation": 90, "type": "helo", "profileId": "uh60l"}],
                     "doghouses": [], "pzMarkers": [], "sectorsOfFire": [], "goArounds": [], "units": [], "measurements": [],
                     "exportBox": null}}
        """

    // HAWK's Chalk 1 moved as the inspector's nudge pad moves it, one way alone.
    private static func movedChalk1(_ diagram: Diagram, lat: Double? = nil, lon: Double? = nil) -> Diagram {
        let chalk1 = DiagramOps.graphic(diagram, "helicopters", "101")
        let patch = JSONObject([
            ("lat", lat.map { .number($0) } ?? chalk1?["lat"] ?? .null), ("lon", lon.map { .number($0) } ?? chalk1?["lon"] ?? .null),
        ])
        return DiagramOps.patchGraphic(diagram, "helicopters", .number(101), .object(patch))
    }

    private nonisolated static let red1Id = "sketch-1760000000000-ab12cd34"

    // RED 1 as the web writes it into a pack: the SP, a checkpoint and the RP, the ground fetched for each.
    private nonisolated static let red1 = """
        {"version": 1, "routes": [{"id": "\(red1Id)", "name": "RED 1", "color": "#FF453A",
        "plan": {"aircraft": "UH-60L Black Hawk", "aircraftProfile": "uh60l", "airspeed": {"value": 100, "type": "ground"},
                 "altitude": {"value": 50, "ref": "agl"}, "wind": {"dirTrue": 0, "speedKts": 0}, "tempC": 15, "fuelFlowLbHr": 960, "date": "",
                 "perPoint": {}},
        "elevations": {"sp": 1000, "cp1": 1010, "rp": 1020},
        "points": [
          {"id": "sp", "lat": 34.5, "lon": -84.1, "ele": null, "role": "start", "kind": "amps", "ptType": "start", "name": ".SP"},
          {"id": "cp1", "lat": 34.55, "lon": -84.15, "ele": null, "role": "waypoint", "kind": "amps", "ptType": "turn", "name": ".CP1"},
          {"id": "rp", "lat": 34.6, "lon": -84.2, "ele": null, "role": "waypoint", "kind": "amps", "ptType": "ip", "name": ".RP"}]}]}
        """

    // RED 1's RP moved as the app moves a point, the ground fetched for its old place forgotten.
    private static func movedRp(_ set: RouteSet, lat: Double? = nil, lon: Double? = nil) -> RouteSet {
        set.mapRoute(red1Id) { route in
            var route = route
            for at in route.points.indices where route.points[at].id == "rp" {
                if let lat { route.points[at].lat = lat }
                if let lon { route.points[at].lon = lon }
                route.points[at].chartElevationFt = nil
            }
            route.elevations = route.elevations.removing("rp")
            return route
        }
    }

    // RED 1 with the checkpoint's own values changed, as the route's plan changes them.
    private static func own(_ set: RouteSet, _ change: (inout PointOverride) -> Void) -> RouteSet {
        set.mapRoute(red1Id) { route in
            var route = route
            var own = route.plan.perPoint["cp1"] ?? PointOverride()
            change(&own)
            route.plan.perPoint["cp1"] = own
            return route
        }
    }

    private static func routeIds(_ data: JSONTree?) -> [String?] { data?["routes"]?.arrayValue?.map { $0["id"]?.stringValue } ?? [] }
}

extension PackDevice {
    /// Waits until everything the device made in `pack` is the pack's: nothing queued, out, or taken and not yet confirmed.
    fileprivate func sent(_ pack: String) async throws {
        try await eventually("\(label) has sent everything") { try await stored(pack)?.pending.isEmpty == true }
    }

    fileprivate var heading: Int? { PackScenarioBook.heading(of: item("lz-1")?.data) }
    fileprivate var notes: String? { PackScenarioBook.notes(of: item("lz-1")?.data) }
    fileprivate func told(_ what: (PackNotice) -> Bool) -> Bool { notices.contains(where: what) }

    fileprivate func keptOnce(_ name: String, heading: Int) throws {
        try expectEqual([name], keeper.records.map(\.version.name))
        try expectEqual(heading, PackScenarioBook.heading(of: keeper.records.first?.version.data))
    }
}
