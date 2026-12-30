import CoreJS
import CoreNetwork
import Foundation

/// A file sent with a record: its name and bytes.
public struct FilePart: Sendable {
    public var name: String
    public var bytes: Data
    public init(name: String, bytes: Data) {
        self.name = name
        self.bytes = bytes
    }
}

/// What the server says a record is now. A mission's file is not in it: `hasFile` says there is one to fetch, under `fileName`.
public struct ServerCopy: Sendable {
    public var serverId: Int
    public var revision: Int
    public var name: String
    public var data: JSONObject
    public var hasFile = false
    public var fileName: String?
    /// When the server's copy last changed (`updated_at`), if it says.
    public var updatedAt: String?
}

/// The server's answer to saving a record. `created` is false when it already had one with this identity.
public struct Remote: Sendable, Equatable {
    public var serverId: Int
    public var revision: Int
    public var created: Bool
    public init(serverId: Int, revision: Int, created: Bool) {
        self.serverId = serverId
        self.revision = revision
        self.created = created
    }
}

/// The server, as the sync engine needs it. `ApiSyncApi` is the real one; tests script their own (`FakeServer`). Failures are
/// `ApiError`s.
public protocol SyncApi: Sendable {
    func create(_ record: LocalRecord, key: String, file: FilePart?) async throws -> Remote
    func update(_ record: LocalRecord, baseRevision: Int, key: String, file: FilePart?) async throws -> Remote
    func delete(_ record: LocalRecord, baseRevision: Int?, key: String) async throws
    func changes(since: Int) async throws -> ChangeFeed
    /// The file of a record the server holds (a mission's `.msnx`).
    func fetchFile(_ kind: RecordKind, serverId: Int) async throws -> Data
    /// Reads the copy a conflict (409) carries.
    func copyFromConflict(_ kind: RecordKind, _ server: JSONObject) -> ServerCopy?
}

/// Names for what the engine makes up: identities and idempotency keys.
public protocol IdSource: Sendable {
    func newUuid() -> String
    func newKey() -> String
}

public struct RandomIds: IdSource {
    public init() {}
    public func newUuid() -> String { UUID().uuidString.lowercased() }
    public func newKey() -> String { UUID().uuidString.lowercased() }
}

/// `SyncApi` over the real client.
public struct ApiSyncApi: SyncApi {
    let client: ApiClient
    public init(client: ApiClient) { self.client = client }

    public func create(_ record: LocalRecord, key: String, file: FilePart?) async throws -> Remote {
        func remote(_ s: Saved<RecordSummary>) -> Remote { Remote(serverId: s.value.id, revision: s.value.revision, created: s.created) }
        switch record.kind {
        case .lz:
            return remote(try await client.createLz(name: record.name, lzData: record.data, clientUuid: record.uuid, idempotencyKey: key))
        case .aircraft:
            let saved = try await client.createAircraftProfile(fields: aircraftFields(record, identity: true), idempotencyKey: key)
            return Remote(serverId: saved.value.id, revision: saved.value.revision ?? 1, created: saved.created)
        case .route:
            let saved = try await client.createRoute(
                name: record.name, routeData: record.data, clientUuid: record.uuid, idempotencyKey: key)
            return Remote(serverId: saved.value.summary.id, revision: saved.value.summary.revision, created: saved.created)
        case .pointSet:
            let saved = try await client.createPointSet(
                name: record.name, points: points(record), clientUuid: record.uuid, idempotencyKey: key)
            return Remote(serverId: saved.value.summary.id, revision: saved.value.summary.revision, created: saved.created)
        case .mission:
            guard let file else { throw ApiError(status: 400, code: "file_missing", message: "A mission is sent with its file.") }
            let saved = try await client.createMission(
                name: record.name, routeData: record.data, clientUuid: record.uuid, fileName: file.name, file: file.bytes,
                idempotencyKey: key)
            return Remote(serverId: saved.value.summary.id, revision: saved.value.summary.revision, created: saved.created)
        case .brief:
            return remote(try await client.createBrief(name: record.name, data: record.data, clientUuid: record.uuid, idempotencyKey: key))
        case .threatSet:
            let saved = try await client.createThreatSet(name: record.name, data: record.data, clientUuid: record.uuid, idempotencyKey: key)
            return Remote(serverId: saved.value.summary.id, revision: saved.value.summary.revision, created: saved.created)
        case .document: throw Self.neverQueued
        }
    }

    /// A document is changed online (`SyncRepository` queues none), so one in the outbox is refused for good rather than tried for ever.
    private static let neverQueued = ApiError(status: 400, code: "never_queued", message: "A document is changed online, never queued.")

    public func update(_ record: LocalRecord, baseRevision: Int, key: String, file: FilePart?) async throws -> Remote {
        guard let id = record.serverId else { throw StoreError("an update needs the server's id") }
        func remote(_ s: RecordSummary) -> Remote { Remote(serverId: s.id, revision: s.revision, created: false) }
        switch record.kind {
        case .lz:
            return remote(
                try await client.updateLz(id: id, baseRevision: baseRevision, name: record.name, lzData: record.data, idempotencyKey: key))
        case .aircraft:
            let saved = try await client.updateAircraftProfile(
                id: id, baseRevision: baseRevision, fields: aircraftFields(record, identity: false), idempotencyKey: key)
            return Remote(serverId: saved.id, revision: saved.revision ?? baseRevision + 1, created: false)
        case .route:
            return remote(
                try await client.updateRoute(
                    id: id, baseRevision: baseRevision, name: record.name, routeData: record.data, idempotencyKey: key
                )
                .summary)
        case .pointSet:
            return remote(
                try await client.updatePointSet(
                    id: id, baseRevision: baseRevision, name: record.name, points: points(record), idempotencyKey: key
                )
                .summary)
        case .mission:
            return remote(
                try await client.updateMission(
                    id: id, baseRevision: baseRevision, name: record.name, routeData: record.data, fileName: file?.name, file: file?.bytes,
                    idempotencyKey: key
                ).summary)
        case .brief:
            return remote(
                try await client.updateBrief(id: id, baseRevision: baseRevision, name: record.name, data: record.data, idempotencyKey: key))
        case .threatSet:
            return remote(
                try await client.updateThreatSet(
                    id: id, baseRevision: baseRevision, name: record.name, data: record.data, idempotencyKey: key
                )
                .summary)
        case .document: throw Self.neverQueued
        }
    }

    public func delete(_ record: LocalRecord, baseRevision: Int?, key: String) async throws {
        guard let id = record.serverId else { throw StoreError("a delete needs the server's id") }
        switch record.kind {
        case .lz: try await client.deleteLz(id: id, baseRevision: baseRevision, idempotencyKey: key)
        case .aircraft: try await client.deleteAircraftProfile(id: id, baseRevision: baseRevision, idempotencyKey: key)
        case .route, .mission: try await client.deleteRoute(id: id, baseRevision: baseRevision, idempotencyKey: key)
        case .pointSet: try await client.deletePointSet(id: id, baseRevision: baseRevision, idempotencyKey: key)
        case .brief: try await client.deleteBrief(id: id, baseRevision: baseRevision, idempotencyKey: key)
        case .threatSet: try await client.deleteThreatSet(id: id, baseRevision: baseRevision, idempotencyKey: key)
        case .document: throw Self.neverQueued
        }
    }

    public func changes(since: Int) async throws -> ChangeFeed { try await client.changes(since: since) }

    public func fetchFile(_ kind: RecordKind, serverId: Int) async throws -> Data { try await client.routeFile(id: serverId) }

    public func copyFromConflict(_ kind: RecordKind, _ server: JSONObject) -> ServerCopy? { serverCopyOf(kind, server) }

    private func points(_ record: LocalRecord) -> JSONArray { record.data["points"]?.arrayValue ?? JSONArray() }

    /// What a person may set on their own profile; the rest of the document is the server's.
    static let aircraftSettable: Set<String> = [
        "designation", "icon_key", "rotor_diameter_m", "rotor_tip_clearance_m", "default_airspeed_kts", "default_airspeed_type",
        "max_indicated_kts", "default_altitude_ft", "default_altitude_ref", "min_altitude_ft_msl", "max_altitude_ft_msl",
        "default_fuel_flow_lb_hr", "default_gross_weight_lb", "amps_vehicle_description",
    ]

    private func aircraftFields(_ record: LocalRecord, identity: Bool) -> JSONObject {
        var pairs = record.data.entries.filter { Self.aircraftSettable.contains($0.key) && !$0.value.isNull }.map { ($0.key, $0.value) }
        pairs.append(("name", .string(record.name)))
        if identity { pairs.append(("client_uuid", .string(record.uuid))) }
        return JSONObject(pairs)
    }
}

/// Reads the copy of a record the server sent (in a 409 conflict): its id, revision, name and document.
public func serverCopyOf(_ kind: RecordKind, _ server: JSONObject) -> ServerCopy? {
    guard let id = wholeNumber(server["id"]), let revision = wholeNumber(server["revision"]) else { return nil }
    let name = server["name"]?.stringValue ?? ""
    let data: JSONObject?
    switch kind {
    case .lz: data = server["lz_data"]?.objectValue
    case .aircraft: data = server
    case .route, .mission: data = server["route_data"]?.objectValue
    case .pointSet: data = server["points"].flatMap(pointSetDocument)
    case .brief, .threatSet, .document: data = server["data"]?.objectValue
    }
    guard let data else { return nil }
    return ServerCopy(
        serverId: id, revision: revision, name: name, data: data, hasFile: server["has_file"]?.boolValue == true,
        fileName: server["file_name"]?.stringValue, updatedAt: server["updated_at"]?.stringValue)
}

/// A point set's document from the server's list of points: the list in an object, held like every other record's document.
public func pointSetDocument(_ points: JSONTree) -> JSONObject? {
    guard case .array = points else { return nil }
    return JSONObject([("points", points)])
}

func wholeNumber(_ tree: JSONTree?) -> Int? {
    guard let n = tree?.numberValue, n.value.rounded() == n.value, abs(n.value) < 9e15 else { return nil }
    return Int(n.value)
}
