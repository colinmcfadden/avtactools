import CoreJS
import CoreMissionPacksTesting
import CoreNetwork

@testable import CoreMissionPacks

let colin = PackUser(id: 1, name: "Colin")
let sam = PackUser(id: 2, name: "Sam")

func op(_ text: String) -> JSONObject { (try! JSONTree.parse(text)).objectValue! }
func setHeading(_ value: Int) -> JSONObject {
    op("{\"type\": \"set\", \"item\": \"lz-1\", \"path\": [\"flightData\", \"landingHeading\"], \"value\": \(value)}")
}
func batch(_ op: JSONObject, _ id: String, _ base: Double) -> String {
    JSONObject([("ops", .array([.object(op.setting("client_op_id", .string(id)))])), ("base_seq", .number(base))]).text
}
extension JSONObject { var text: String { JSONTree.object(self).serialized } }
func heading(_ data: JSONTree?) -> Int? { data?["flightData"]?["landingHeading"]?.numberValue.map { Int($0.value) } }
let createLz = op(
    #"{"type": "item.create", "item": "lz-1", "kind": "lz", "name": "LZ HAWK", "data": {"flightData": {"landingHeading": 270}}}"#)
let deleteLz = op(#"{"type": "item.delete", "item": "lz-1"}"#)
let reset = ApiError.network("reset", requestMayHaveBeenSent: true)
let tenSeconds = ApiError(.rateLimited(retryAfterSeconds: 10), status: 429, code: "rate_limited", message: "Too many requests.")

/// The device's copy, with a gate in front of its writes and one in front of forgetting a pack, and writes that fail as a full disk
/// fails them: each of `failing` picks the next write it fails, in turn.
@MainActor
final class GatedStore: PackStore {
    struct Full: Error {}
    let inner = InMemoryPackStore()
    var gate: Gate?
    var forgetGate: Gate?
    var failing: [(PackSession?, PackSession) -> Bool] = []
    var failed = 0

    func write(_ before: PackSession?, _ after: PackSession, me: Int) async throws {
        await gate?.wait()
        if failing.first?(before, after) == true {
            failing.removeFirst()
            failed += 1
            throw Full()
        }
        try inner.write(before, after, me: me)
    }

    func forget(_ pack: String) async {
        await forgetGate?.wait()
        inner.forget(pack)
    }

    func load(_ pack: String, me: Int) -> PackSession? { inner.load(pack, me: me) }
    func owed(_ me: Int) -> [String] { inner.owed(me) }
    func withDropped(_ me: Int) -> [String] { inner.withDropped(me) }
    func unsentCount(_ me: Int) -> Int { inner.unsentCount(me) }
    func touch(_ pack: String, at: Int) { inner.touch(pack, at: at) }
    func prune(_ me: Int, keep: Int) { inner.prune(me, keep: keep) }
    func own(_ pack: String, item: String) -> JSONObject? { inner.own(pack, item: item) }
    func putOwn(_ pack: String, item: String, _ own: JSONObject) { inner.putOwn(pack, item: item, own) }
}

/// A library that may be held while it keeps something.
@MainActor
final class GatedKeeper: PackKeeper {
    let inner = RecordingKeeper()
    var gate: Gate?

    func keep(_ pack: String, _ versions: [KeptVersion]) async throws -> [KeptOutcome] {
        await gate?.wait()
        return try inner.keep(pack, versions)
    }
}

/// OP DK: Colin's, Sam an editor in it, and LZ HAWK made at event 3, as the web's tests have it.
@MainActor
final class ClientRig {
    static let live = "ws://live.test/live"
    let time = HandClock()
    let server: FakePackServer
    let store = GatedStore()
    let library = GatedKeeper()
    var notices: [PackNotice] = []
    var drains = 0
    private var ids = 0

    var keeper: RecordingKeeper { library.inner }

    init(live: String? = ClientRig.live) throws {
        server = FakePackServer(liveUrl: live)
        server.person(colin.id, colin.name)
        server.person(sam.id, sam.name)
        server.createPack("p-1", "OP DK", owner: colin.id, members: [(sam.id, "editor")])
        try server.elsewhere("p-1", colin.id, [createLz])
    }

    func start(_ uuid: String = "p-1", open: Bool = true) async -> PackClient {
        let client = PackClient(
            uuid: uuid, me: sam, api: server, store: store, keeper: library, clock: time.clock,
            newId: {
                self.ids += 1
                return "op-\(self.ids)"
            }, notify: { self.notices.append($0) }, requestBackgroundDrain: { self.drains += 1 }, open: open)
        client.start()
        await time.settle()
        return client
    }

    var socket: FakeLive { server.sockets.last! }

    func welcome(_ socket: FakeLive? = nil) async {
        (socket ?? self.socket).welcome(server.headSeq("p-1"))
        await time.settle()
    }

    /// Edits, and lets what follows run.
    @discardableResult
    func edit(_ client: PackClient, _ ops: JSONObject...) async throws -> String? {
        let refused = try await client.edit(ops.map(JSONTree.object))
        await time.settle()
        return refused
    }

    /// Holds the next `call` in flight, before the server looks at it (or, `after`, once it has done the work), until opened.
    func holdNext(_ call: FakePackServer.Call, after: Bool = false) -> Gate {
        let gate = Gate()
        var waiting = true
        let hook: @MainActor (FakePackServer.Call) async -> Void = {
            guard $0 == call, waiting else { return }
            waiting = false
            await gate.wait()
        }
        if after { server.onAnswer = hook } else { server.onCall = hook }
        return gate
    }

    func release(_ gate: Gate) async {
        gate.open()
        await time.settle()
    }

    var stored: PackSession? { store.load("p-1", me: sam.id) }
    var opsCalls: Int { server.calls.count { $0.hasPrefix("ops ") } }
    var eventCalls: [String] { server.calls.filter { $0.hasPrefix("events ") } }
    var onServer: Int? { heading(server.data("p-1", "lz-1")) }
    func logged(_ id: String) -> Int { server.log("p-1").count { $0["client_op_id"]?.stringValue == id } }
}

extension PackClient {
    var session: PackSession { state.session! }
    var status: PackStatus { state.status }
    var heading: Int? { CoreMissionPacksTests.heading(state.item("lz-1")?.data) }
}

extension PackSession {
    var waiting: [String] { pending.map { "\($0.id ?? "?") \($0.state)" } }
    var refused: [String] { dropped.map { "\($0.id ?? "?") \($0.reason)" } }
}
