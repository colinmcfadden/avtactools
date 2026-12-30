import CoreJS
import CoreNetwork
import CoreSync
import Foundation

/// A server (the fake, or the real one) and the devices that sync with it.
public protocol Env: Sendable {
    func device(_ label: String) async throws -> Device
    /// Everything the server holds, deletions included, as the change feed shows it.
    func serverView() async throws -> [SyncChange]
}

/// A scenario's expectation that did not hold. The scenarios are plain functions, not tests, so any runner can run them: Swift
/// Testing against the fake and the real server here, and against the GRDB store in `EZPZData`.
public struct ScenarioFailure: Error, CustomStringConvertible {
    public let description: String

    public init(description: String) { self.description = description }
}

public func expect(_ condition: Bool, _ what: @autoclosure () -> String, line: Int = #line) throws {
    if !condition { throw ScenarioFailure(description: "line \(line): \(what())") }
}

public func expectEqual<T: Equatable>(_ expected: T, _ actual: T, _ what: String = "", line: Int = #line) throws {
    if expected != actual { throw ScenarioFailure(description: "line \(line): \(what) expected \(expected), got \(actual)") }
}

public func required<T>(_ value: T?, _ what: String = "", line: Int = #line) throws -> T {
    guard let value else { throw ScenarioFailure(description: "line \(line): \(what) is missing") }
    return value
}

/// What a record of each kind carries, with a tag that can be read back out.
public func content(_ kind: RecordKind, _ tag: String) -> JSONObject {
    switch kind {
    case .lz: doc(("schema", 2), ("note", tag))
    case .aircraft: doc(("designation", tag), ("rotor_diameter_m", 14.0))
    case .route, .mission: doc(("version", 1), ("note", tag))
    // The server refuses a set with no points and does not look inside them, so the tag is a point's name.
    case .pointSet:
        JSONObject([
            (
                "points",
                .array([
                    .object(JSONObject([("id", .string("p1")), ("name", .string(tag)), ("lat", .number(34.5)), ("lon", .number(-84.2))]))
                ])
            )
        ])
    case .brief: doc(("version", 1), ("template", "amb"), ("note", tag))
    // The server refuses a set with no list of threats (an empty list is a set too).
    case .threatSet: JSONObject([("version", .number(1)), ("note", .string(tag)), ("threats", .array([]))])
    case .document: doc(("version", 1), ("note", tag))  // never queued: only ever pulled
    }
}

/// The file a record of `kind` carries with `tag`: only a mission has one, and its bytes say the tag.
public func fileFor(_ kind: RecordKind, _ tag: String) -> FilePart? {
    kind == .mission ? FilePart(name: "\(tag).msnx", bytes: Data("msnx:\(tag)".utf8)) : nil
}

private func tagKey(_ kind: RecordKind) -> String { kind == .aircraft ? "designation" : "note" }

/// The tag a scenario wrote into a document, as a device holds it or as the feed carries it (a point set's points come bare there).
public func tagIn(_ kind: RecordKind, _ data: JSONTree?) -> String? {
    if kind == .pointSet {
        let points = data?["points"] ?? data
        return points?[0]?["name"]?.stringValue
    }
    return data?[tagKey(kind)]?.stringValue
}

public func tagOf(_ kind: RecordKind, _ record: LocalRecord?) -> String? { record.flatMap { tagIn(kind, .object($0.data)) } }

extension Device {
    @discardableResult
    public func make(_ kind: RecordKind, _ name: String, _ tag: String) async throws -> LocalRecord {
        try await repository.create(kind, name: name, data: content(kind, tag), file: fileFor(kind, tag))
    }

    @discardableResult
    public func change(_ kind: RecordKind, _ uuid: String, name: String? = nil, tag: String? = nil) async throws -> LocalRecord {
        try await repository.edit(kind, uuid, name: name, data: tag.map { content(kind, $0) }, file: tag.flatMap { fileFor(kind, $0) })
    }

    /// The tag in the file a device holds for a record, or nil when it has none.
    public func fileTag(_ kind: RecordKind, _ uuid: String) async throws -> String? {
        try await repository.file(kind, uuid).map { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "msnx:", with: "") }
    }

    /// For a mission, the file a device holds must carry `tag`; other kinds have no file to look at.
    public func expectFile(_ kind: RecordKind, _ uuid: String, _ tag: String, line: Int = #line) async throws {
        if kind == .mission { try expectEqual(tag, try await fileTag(kind, uuid), "\(label)'s file", line: line) }
    }
}

extension Env {
    public func live(_ kind: RecordKind) async throws -> [SyncChange] {
        try await serverView().filter { change in
            let matches =
                switch kind {
                case .lz: change.type == "lz"
                case .aircraft: change.type == "aircraft"
                case .route: change.type == "route" && change.kind != "mission"
                case .mission: change.type == "route" && change.kind == "mission"
                case .pointSet: change.type == "pointset"
                case .brief: change.type == "brief"
                case .threatSet: change.type == "threatset"
                case .document: change.type == "document"
                }
            return matches && !change.deleted
        }
    }
}

/// One rule of sync, as a scenario between devices. `perKind` ones run once for each kind of record that syncs.
public struct Scenario: Sendable, CustomStringConvertible {
    public let name: String
    public let perKind: Bool
    public let run: @Sendable (any Env, RecordKind) async throws -> Void

    public var kinds: [RecordKind] { perKind ? RecordKind.allCases.filter { !$0.changedOnline } : [.lz] }
    public var description: String { name }
}

/// One scenario for one kind: what a parameterised test runs.
public struct ScenarioCase: Sendable, CustomStringConvertible {
    public let scenario: Scenario
    public let kind: RecordKind
    public var description: String { scenario.perKind ? "\(scenario.name) [\(kind.rawValue)]" : scenario.name }
    public func run(_ env: any Env) async throws { try await scenario.run(env, kind) }
}

/// The rules of sync, as scenarios between devices: Android's `ScenarioBook`, scenario for scenario. Running them against the fake and
/// the real server keeps the fake from drifting from what the server does; running them through each store shows the stores agree.
public enum ScenarioBook {
    public static var cases: [ScenarioCase] { all.flatMap { s in s.kinds.map { ScenarioCase(scenario: s, kind: $0) } } }

    /// Both devices have the record at revision 1; A has changed it and synced; B changed it too, offline.
    static func diverged(_ env: any Env, _ kind: RecordKind) async throws -> (Device, Device, String) {
        let a = try await env.device("A")
        let b = try await env.device("B")
        let made = try await a.make(kind, "HAWK", "start")
        await a.sync()
        await b.sync()
        try await a.change(kind, made.uuid, name: "HAWK (A)", tag: "from A")
        await a.sync()
        try await b.change(kind, made.uuid, name: "HAWK (B)", tag: "from B")
        return (a, b, made.uuid)
    }

    public static let all: [Scenario] = [
        Scenario(name: "a record made here reaches the server, and another device", perKind: true) { env, kind in
            let a = try await env.device("A")
            let b = try await env.device("B")
            let made = try await a.make(kind, "HAWK", "one")
            try expectEqual(SyncStatus.pending, made.status)

            let report = await a.sync()
            try expectEqual(1, report.pushed, "pushed")
            try expectEqual(nil, report.stopped, "stopped")
            try expectEqual(SyncStatus.synced, try await a.record(kind, made.uuid)?.status)
            try expectEqual(["HAWK"], try await env.live(kind).map(\.name))

            await b.sync()
            let there = try required(try await b.record(kind, made.uuid), "B's copy")  // the same identity on both devices
            try expectEqual("HAWK", there.name)
            try expectEqual("one", tagOf(kind, there))
            try await b.expectFile(kind, made.uuid, "one")  // a mission's file comes with it
            try expectEqual(SyncStatus.synced, there.status)
            try expectEqual(try await a.record(kind, made.uuid)?.serverId, there.serverId)
            let aEmpty = try await a.outbox().isEmpty
            let bEmpty = try await b.outbox().isEmpty
            try expect(aEmpty && bEmpty, "both outboxes empty")
        },
        Scenario(name: "an edit travels, and so does a deletion", perKind: true) { env, kind in
            let a = try await env.device("A")
            let b = try await env.device("B")
            let made = try await a.make(kind, "HAWK", "one")
            await a.sync()
            await b.sync()

            try await a.change(kind, made.uuid, name: "HAWK 2", tag: "two")
            await a.sync()
            await b.sync()
            try expectEqual("HAWK 2", try await b.record(kind, made.uuid)?.name)
            try expectEqual("two", tagOf(kind, try await b.record(kind, made.uuid)))
            try await b.expectFile(kind, made.uuid, "two")  // and an edited file replaces it
            try expectEqual(2, try await b.record(kind, made.uuid)?.baseRevision)

            try await a.repository.delete(kind, made.uuid)
            try expect(try await a.record(kind, made.uuid) == nil, "gone from lists at once")
            await a.sync()
            await b.sync()
            try expect(try await b.record(kind, made.uuid) == nil, "gone from B")
            try expect(try await env.live(kind).isEmpty, "gone from the server")
            try expect(
                try await a.store.transaction { try $0.record(kind, made.uuid) } == nil, "gone from A's store once the server agreed")
        },
        Scenario(name: "edits made before a sync go as one write", perKind: true) { env, kind in
            let a = try await env.device("A")
            let made = try await a.make(kind, "HAWK", "one")
            await a.sync()
            for i in 0..<3 { try await a.change(kind, made.uuid, tag: "edit \(i)") }
            try expectEqual(1, try await a.outbox().count)
            await a.sync()
            let live = try await env.live(kind)
            try expectEqual(1, live.count)
            try expectEqual(2, live.first?.revision, "one bump, not three")
            try expectEqual("edit 2", tagIn(kind, live.first?.data))
        },
        Scenario(name: "a record made and deleted before any sync is never sent", perKind: true) { env, kind in
            let a = try await env.device("A")
            let made = try await a.make(kind, "SCRATCH", "x")
            try await a.repository.delete(kind, made.uuid)
            try expect(try await a.outbox().isEmpty, "outbox empty")
            let report = await a.sync()
            try expectEqual(0, report.pushed)
            try expect(try await env.serverView().isEmpty, "nothing on the server")
        },
        Scenario(name: "a sync with nothing to do does nothing", perKind: true) { env, kind in
            let a = try await env.device("A")
            try await a.make(kind, "HAWK", "one")
            await a.sync()
            let again = await a.sync()
            try expectEqual(0, again.pushed)
            try expect(again.conflicts.isEmpty && again.blocked.isEmpty, "no conflicts, nothing blocked")
            try expectEqual(nil, again.stopped)
        },
        Scenario(name: "two devices that change the same record keep both, and nothing is overwritten", perKind: true) { env, kind in
            let (a, b, uuid) = try await diverged(env, kind)
            let report = await b.sync()

            try expectEqual(1, report.conflicts.count, "conflicts")
            let conflict = report.conflicts[0]
            try expectEqual(uuid, conflict.original)
            let original = try required(try await b.record(kind, uuid))
            let copy = try required(try await b.record(kind, conflict.copy))
            // The server's copy is the record, as everyone else has it; what B changed is kept beside it.
            try expectEqual("HAWK (A)", original.name)
            try expectEqual("from A", tagOf(kind, original))
            try expectEqual("HAWK (B) (from B, 14:32)", copy.name)
            try expectEqual("from B", tagOf(kind, copy))
            try await b.expectFile(kind, uuid, "from A")  // each keeps its own file
            try await b.expectFile(kind, conflict.copy, "from B")
            try expectEqual(SyncStatus.conflict, copy.status)
            try expectEqual(uuid, copy.conflictOf)

            // The copy is a record of its own on the server too, so the work is not only on B's phone.
            try expectEqual(Set(["HAWK (A)", "HAWK (B) (from B, 14:32)"]), Set(try await env.live(kind).map(\.name)))
            await a.sync()
            try expectEqual(Set(["HAWK (A)", "HAWK (B) (from B, 14:32)"]), Set(try await a.names(kind)))
        },
        Scenario(name: "keep mine puts my version on the record and drops the copy", perKind: true) { env, kind in
            let (a, b, uuid) = try await diverged(env, kind)
            let copy = try required(await b.sync().conflicts.first).copy
            try await b.engine.resolve(kind, copy: copy, .keepMine)
            await b.sync()
            await a.sync()

            try expectEqual(["HAWK (A)"], try await env.live(kind).map(\.name))  // one record
            try expectEqual("from B", tagOf(kind, try await a.record(kind, uuid)))  // with B's content
            try await a.expectFile(kind, uuid, "from B")
            try expectEqual(1, try await a.names(kind).count)
            try expectEqual(1, try await b.names(kind).count)
            try expect(try await b.record(kind, copy) == nil, "the copy is gone")
        },
        Scenario(name: "keep theirs drops my version", perKind: true) { env, kind in
            let (a, b, uuid) = try await diverged(env, kind)
            let copy = try required(await b.sync().conflicts.first).copy
            try await b.engine.resolve(kind, copy: copy, .keepTheirs)
            await b.sync()
            await a.sync()

            try expectEqual(["HAWK (A)"], try await env.live(kind).map(\.name))
            try expectEqual("from A", tagOf(kind, try await b.record(kind, uuid)))
            try await b.expectFile(kind, uuid, "from A")
            try expectEqual(1, try await a.names(kind).count)
            try expectEqual(1, try await b.names(kind).count)
        },
        Scenario(name: "keep both leaves two ordinary records", perKind: true) { env, kind in
            let (a, b, uuid) = try await diverged(env, kind)
            let copy = try required(await b.sync().conflicts.first).copy
            try await b.engine.resolve(kind, copy: copy, .keepBoth)
            await b.sync()
            await a.sync()

            try expectEqual(2, try await env.live(kind).count)
            try expectEqual(SyncStatus.synced, try await b.record(kind, copy)?.status)
            try expectEqual(nil, try await b.record(kind, copy)?.conflictOf)
            try expectEqual(2, try await a.names(kind).count)
            try expectEqual("from A", tagOf(kind, try await a.record(kind, uuid)))
        },
        Scenario(name: "deleted here and edited there, the edit wins", perKind: true) { env, kind in
            let a = try await env.device("A")
            let b = try await env.device("B")
            let made = try await a.make(kind, "HAWK", "start")
            await a.sync()
            await b.sync()
            try await a.change(kind, made.uuid, name: "HAWK edited", tag: "edited")
            await a.sync()
            try await b.repository.delete(kind, made.uuid)  // B did not know

            let report = await b.sync()
            try expectEqual([made.uuid], report.restored)
            let back = try required(try await b.record(kind, made.uuid))
            try expectEqual("HAWK edited", back.name)
            try expectEqual("edited", tagOf(kind, back))
            try await b.expectFile(kind, made.uuid, "edited")
            try expectEqual(SyncStatus.synced, back.status)
            try expectEqual(1, try await env.live(kind).count)
        },
        Scenario(name: "edited here and deleted there, the work is kept as a new record", perKind: true) { env, kind in
            let a = try await env.device("A")
            let b = try await env.device("B")
            let made = try await a.make(kind, "HAWK", "start")
            await a.sync()
            await b.sync()
            try await a.repository.delete(kind, made.uuid)
            await a.sync()
            try await b.change(kind, made.uuid, name: "HAWK mine", tag: "mine")

            let report = await b.sync()
            let fresh = try required(report.recreated[made.uuid], "the new identity")
            try expect(fresh != made.uuid, "a new identity")
            try expect(try await b.record(kind, made.uuid) == nil, "the old identity is gone")
            try expectEqual("HAWK mine", try await b.record(kind, fresh)?.name)
            try await b.expectFile(kind, fresh, "mine")
            try expectEqual(SyncStatus.synced, try await b.record(kind, fresh)?.status)
            try expectEqual(["HAWK mine"], try await env.live(kind).map(\.name))
            await a.sync()
            try expectEqual(["HAWK mine"], try await a.names(kind))
        },
        Scenario(name: "a field a newer web release adds to a document survives a round trip through this app", perKind: false) { env, _ in
            let a = try await env.device("A")
            let b = try await env.device("B")
            let future = JSONObject(
                content(.lz, "x").entries.map { ($0.key, $0.value) } + [
                    ("fieldFromANewerRelease", .object(JSONObject([("nested", .number(1))])))
                ])
            let made = try await a.repository.create(.lz, name: "HAWK", data: future)
            await a.sync()
            await b.sync()
            try expectEqual(JSONTree.object(future), try await b.record(.lz, made.uuid).map { JSONTree.object($0.data) })
            try await b.repository.edit(.lz, made.uuid, name: "renamed")  // an edit that does not touch the document
            await b.sync()
            await a.sync()
            try expectEqual(JSONTree.object(future), try await a.record(.lz, made.uuid).map { JSONTree.object($0.data) })
        },
        Scenario(name: "a device that has never synced pulls everything, and then only what is new", perKind: false) { env, _ in
            let a = try await env.device("A")
            for i in 0..<3 { try await a.repository.create(.lz, name: "LZ \(i)", data: content(.lz, "\(i)")) }
            try await a.repository.create(.aircraft, name: "My Hawk", data: content(.aircraft, "MH-60"))
            try await a.repository.create(.route, name: "ROUTES", data: content(.route, "r"))
            try await a.repository.create(.pointSet, name: "POINTS", data: content(.pointSet, "p"))
            try await a.make(.mission, "MISSION", "m")
            await a.sync()

            let fresh = try await env.device("fresh")
            try expectEqual(7, await fresh.sync().pulled, "pulled")
            try expectEqual(["LZ 0", "LZ 1", "LZ 2"], try await fresh.names(.lz))
            try expectEqual(["My Hawk"], try await fresh.names(.aircraft))
            try expectEqual(["ROUTES"], try await fresh.names(.route))
            try expectEqual(["POINTS"], try await fresh.names(.pointSet))
            try expectEqual(["MISSION"], try await fresh.names(.mission))
            let mission = try required(try await fresh.repository.records(.mission).first)
            try expectEqual("m", try await fresh.fileTag(.mission, mission.uuid))
            // The bare list the server sends is the document's points again.
            try expectEqual("p", tagOf(.pointSet, try await fresh.repository.records(.pointSet).first))
            try expectEqual(0, await fresh.sync().pulled, "nothing new")
            try await a.repository.create(.lz, name: "LZ 3", data: content(.lz, "3"))
            await a.sync()
            try expectEqual(1, await fresh.sync().pulled, "one new")
        },
    ]
}

/// The scenarios against the in-memory server.
public struct FakeEnv: Env {
    public let server = FakeServer()
    let makeStore: @Sendable () -> any SyncStore

    public init(store: @escaping @Sendable () -> any SyncStore = { InMemorySyncStore() }) { makeStore = store }

    public func device(_ label: String) async throws -> Device { Device(label, api: server, store: makeStore()) }
    public func serverView() async throws -> [SyncChange] { try await server.changes(since: 0).changes }
}
