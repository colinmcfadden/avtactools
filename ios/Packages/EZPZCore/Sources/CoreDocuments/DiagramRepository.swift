import CoreJS
import CoreMissionPacks
import CoreModel
import CoreSync
import Foundation

/// One LZ/PZ in a list: enough to show and pick it without opening it.
public struct DiagramSummary: Sendable, Equatable, Identifiable {
    /// The record's identity (its `client_uuid`).
    public var uuid: String
    public var name: String
    public var status: DiagramStatus
    public var target: DiagramTarget?
    /// Whether the server has this version, is yet to be told, or the record is the copy kept beside a conflict.
    public var sync: SyncStatus
    public var conflictOf: String?
    public var updatedAt: String?
    public var id: String { uuid }
}

/// Asks for a sync soon: the app's `AppServices.sync`, nothing in tests.
public protocol SyncRequests: Sendable {
    func requestSync()
}

public struct NoSyncRequests: SyncRequests {
    public init() {}
    public func requestSync() {}
}

/// The LZ/PZs on this device: made, opened, changed and deleted offline, and synced when there is signal. Android's
/// `DiagramRepository`. A diagram is stored as the JSON the web saves (schema 2), whole, so one made here opens on the web and back,
/// and a field a newer release adds survives (the graphics are copied without being looked into).
///
/// The record's identity is its uuid; the document is made to carry the same `id` when opened, so a diagram has one name in the app.
public struct DiagramRepository: Sendable {
    let sync: SyncRepository
    let requests: any SyncRequests
    let env: DiagramNormalizer.Environment

    public init(sync: SyncRepository, requests: any SyncRequests = NoSyncRequests(), env: DiagramNormalizer.Environment = .init()) {
        self.sync = sync
        self.requests = requests
        self.env = env
    }

    /// The LZ/PZs as a list, in the order the store holds them.
    public func summaries() async throws -> [DiagramSummary] { try await sync.records(.lz).map(summarize) }

    /// A new LZ/PZ bound to `target`, blank (no graphics until an analysis has succeeded). Queued for the server at once.
    public func create(target: DiagramTarget, name: String) async throws -> Diagram {
        let uuid = env.newId()
        guard
            let diagram = DiagramNormalizer.fromTarget(
                .object(DiagramJson.encode(target)), mgrs: target.mgrs, id: uuid, name: name, env: env)
        else { throw StoreError("the target is not a position") }
        try await sync.create(.lz, name: name, data: serialize(diagram), uuid: uuid)
        requests.requestSync()
        return diagram
    }

    /// The LZ/PZ normalized as the web would, or nil if there is none (deleted, or never here).
    public func open(_ uuid: String) async throws -> Diagram? { try await sync.record(.lz, uuid).map(diagramOf) }

    /// Writes the diagram's changes to its record (the one its `id` names), saved clean (not dirty, no terrain raster) as the web saves
    /// it. Returns it as now stored: the same, unless its record was deleted while it was open; then the work is kept under a new id,
    /// since the server holds the old one as a deletion (the sync engine's own rule for an edit that outlives a delete).
    public func save(_ diagram: Diagram) async throws -> Diagram {
        var stamped = diagram
        stamped.updatedAt = env.now()
        if try await sync.record(.lz, diagram.id) == nil {
            stamped.id = env.newId()
            stamped.savedId = .null
            try await sync.create(.lz, name: stamped.name, data: serialize(stamped), uuid: stamped.id)
            requests.requestSync()
            return stamped
        }
        try await sync.edit(.lz, diagram.id, name: stamped.name, data: serialize(stamped))
        requests.requestSync()
        return stamped
    }

    public func rename(_ uuid: String, to name: String) async throws {
        guard var diagram = try await open(uuid) else { return }
        diagram.name = name
        _ = try await save(diagram)
    }

    public func delete(_ uuid: String) async throws {
        try await sync.delete(.lz, uuid)
        requests.requestSync()
    }

    /// A copy named `name` under an identity of its own, everything in it, as the web's *Duplicate*. Its id, or nil when it is gone.
    public func duplicate(_ uuid: String, name: String) async throws -> String? {
        guard var diagram = try await open(uuid) else { return nil }
        diagram.id = env.newId()
        diagram.savedId = .null
        diagram.name = name
        diagram.updatedAt = env.now()
        try await sync.create(.lz, name: name, data: serialize(diagram), uuid: diagram.id)
        requests.requestSync()
        return diagram.id
    }

    /// `record` as a diagram, as `open` reads one.
    public func diagramOf(_ record: LocalRecord) -> Diagram {
        DiagramNormalizer.normalize(
            .object(record.data),
            options: .init(id: record.uuid, savedId: record.serverId.map { .number(Double($0)) }, name: record.name, dirty: false),
            env: env)
    }

    private func summarize(_ record: LocalRecord) -> DiagramSummary {
        let diagram = diagramOf(record)
        return DiagramSummary(
            uuid: record.uuid, name: record.name, status: diagram.status, target: diagram.target, sync: record.status,
            conflictOf: record.conflictOf, updatedAt: record.updatedAt ?? documentTime(record.data))
    }

    private func serialize(_ diagram: Diagram) -> JSONObject { DiagramJson.encode(DiagramNormalizer.serialize(diagram)) }

    /// When the document says it last changed (a record kept before the store noted it), read from the JSON, never from the
    /// normalised diagram, which gives a document with no time of its own the current one.
    private func documentTime(_ data: JSONObject) -> String? {
        for key in ["updatedAt", "updated_at"] {
            if case .string(let text)? = data[key], !text.trimmingCharacters(in: .whitespaces).isEmpty { return text }
        }
        return nil
    }
}

/// The open LZ/PZ: a `DocumentSession` of diagrams whose flight data follows its doghouses (`Doghouses.settle`), as the web's
/// `useDoghouses` effect does, in every version a change is applied to, so undo takes the heading back with the edit.
public typealias DiagramSession = DocumentSession<Diagram>

extension DocumentSession where D == Diagram {
    public static func diagrams(
        _ repository: DiagramRepository, packs: PackItemStore<LzPackKind>? = nil,
        wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) -> DiagramSession {
        let library = DocumentStore(open: { try await repository.open($0) }, save: { try await repository.save($0) })
        return DiagramSession(
            store: packs.map { library.routed(packs: $0) } ?? library,
            idOf: { $0.id },
            tidy: { Doghouses.settle($0, $1) },
            reidentify: { d, saved in
                var d = d
                d.id = saved.id
                d.savedId = saved.savedId
                return d
            },
            wait: wait)
    }
}
