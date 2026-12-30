import CoreJS
import CoreNetwork
import CoreSync
import Foundation

/// An in-memory server with the rules of the real one (`backend/sync_support.py`), as Android's `FakeServer`: an identity chosen by
/// the device, a revision bumped by every change, `If-Match` that refuses a stale edit with the server's copy, an idempotency key that
/// makes a repeated write the same write, a deletion that leaves a tombstone, and a change feed ordered by a counter.
///
/// It is there for failures the real server will not give on demand (an answer lost, a refusal, an edit mid-push). The scenarios it
/// shares with the real server (`LiveSyncTests`) are what keep it honest.
public actor FakeServer: SyncApi {
    public final class Rec: @unchecked Sendable {
        public let serverId: Int
        public let kind: RecordKind
        public let uuid: String
        public var revision: Int
        public var name: String
        public var data: JSONObject
        public var deleted: Bool
        public var seq: Int
        public var lastKey: String?
        /// A mission's file, as the server keeps it.
        public var file: Data?
        public var fileName: String?

        init(
            _ serverId: Int, _ kind: RecordKind, _ uuid: String, _ revision: Int, _ name: String, _ data: JSONObject, _ deleted: Bool,
            _ seq: Int, _ lastKey: String?, _ file: Data?, _ fileName: String?
        ) {
            self.serverId = serverId
            self.kind = kind
            self.uuid = uuid
            self.revision = revision
            self.name = name
            self.data = data
            self.deleted = deleted
            self.seq = seq
            self.lastKey = lastKey
            self.file = file
            self.fileName = fileName
        }
    }

    public private(set) var records: [Rec] = []
    private var seq = 0
    private var nextId = 1

    /// Everything sent: `"create LZ uuid key"`, `"update LZ 3 base=1 key"`.
    public private(set) var log: [String] = []
    /// Apply the next N writes, then lose the answer: the server did it and the device never heard.
    public var loseAnswers = 0
    /// Refuse the next N writes with a network failure before the server sees them.
    public var offlineWrites = 0
    /// Fail every call with this.
    public var failAll: ApiError?
    /// Fail writes to a record of this name (any kind) with this.
    public var failName: (String, ApiError)?
    /// Runs when a write arrives, before it is applied: a hook to change things mid-push.
    public var onWrite: (@Sendable (String) async -> Void)?
    public var pageSize = 100
    /// Rewrites the changes the feed returns, for tests that need it to say something out of date.
    public var feedTransform: (@Sendable ([SyncChange]) -> [SyncChange])?
    /// How many times a file was downloaded.
    public private(set) var downloads = 0
    private var foreign: [SyncChange] = []

    public init() {}

    /// Changes the server's settings: `await server.set { $0.loseAnswers = 1 }`.
    public func set(_ change: @Sendable (isolated FakeServer) -> Void) { change(self) }

    public func addForeignChange(type: String, kind: String? = nil) {
        seq += 1
        foreign.append(
            SyncChange(
                type: type, id: nextId, clientUuid: "foreign-\(seq)", revision: 1, deleted: false, name: "a \(type)", seq: seq, kind: kind,
                data: .object(JSONObject())))
        nextId += 1
    }

    private func check(_ op: String) throws {
        if let failAll { throw failAll }
        if offlineWrites > 0 && op != "changes" {
            offlineWrites -= 1
            throw ApiError.network("offline", requestMayHaveBeenSent: false)
        }
    }

    private func lose() throws {
        if loseAnswers > 0 {
            loseAnswers -= 1
            throw ApiError.network("connection reset", requestMayHaveBeenSent: true)
        }
    }

    private func find(_ kind: RecordKind, _ id: Int) -> Rec? { records.first { $0.kind == kind && $0.serverId == id } }

    /// When the server says a record last changed: a fixed time a second per change, so a test can tell which it is.
    public nonisolated func updatedAt(_ seq: Int) -> String {
        isoNow(Date(timeIntervalSince1970: 1_790_953_200 + Double(seq)))  // 2026-10-02T15:00:00Z
    }

    private func snapshot(_ r: Rec) -> JSONObject {
        func o(_ pairs: [(String, JSONTree)]) -> JSONObject { JSONObject(pairs) }
        let common: [(String, JSONTree)] = [
            ("id", .number(Double(r.serverId))), ("name", .string(r.name)), ("client_uuid", .string(r.uuid)),
            ("revision", .number(Double(r.revision))),
        ]
        switch r.kind {
        case .lz: return o(common + [("lz_data", .object(r.data)), ("updated_at", .string(updatedAt(r.seq)))])
        case .aircraft: return o(r.data.entries.map { ($0.key, $0.value) } + common)
        case .route:
            return o(common + [("kind", .string("sketch")), ("route_data", .object(r.data)), ("updated_at", .string(updatedAt(r.seq)))])
        case .pointSet: return o(common + [("points", r.data["points"] ?? .array([])), ("updated_at", .string(updatedAt(r.seq)))])
        case .mission:
            return o(
                common + [
                    ("kind", .string("mission")), ("route_data", .object(r.data)), ("has_file", .bool(r.file != nil)),
                    ("file_name", r.fileName.map { .string($0) } ?? .null),
                ])
        case .brief, .threatSet, .document: return o(common + [("data", .object(r.data)), ("updated_at", .string(updatedAt(r.seq)))])
        }
    }

    private func conflict(_ r: Rec) -> ApiError {
        ApiError(
            .revisionConflict, status: 409, code: "revision_conflict",
            message: "The record changed on the server. Nothing was overwritten.",
            server: snapshot(r))
    }

    private static func notFound() -> ApiError { ApiError(status: 404, message: "Not found") }

    public func create(_ record: LocalRecord, key: String, file: FilePart?) async throws -> Remote {
        log.append("create \(record.kind.rawValue) \(record.uuid) \(key)")
        try check("create")
        await onWrite?("create")
        if let (name, error) = failName, record.name == name { throw error }
        if let existing = records.first(where: { $0.kind == record.kind && $0.uuid == record.uuid }) {
            try lose()
            return Remote(serverId: existing.serverId, revision: existing.revision, created: false)
        }
        // The real server refuses a mission with no file (400).
        if record.kind == .mission && file == nil { throw ApiError(status: 400, message: "Mission saves require the msnx file") }
        try refuseIfNoThreats(record)
        seq += 1
        let r = Rec(nextId, record.kind, record.uuid, 1, record.name, record.data, false, seq, key, file?.bytes, file?.name)
        nextId += 1
        records.append(r)
        try lose()
        return Remote(serverId: r.serverId, revision: r.revision, created: true)
    }

    public func update(_ record: LocalRecord, baseRevision: Int, key: String, file: FilePart?) async throws -> Remote {
        log.append("update \(record.kind.rawValue) \(record.serverId ?? -1) base=\(baseRevision) \(key)")
        try check("update")
        await onWrite?("update")
        if let (name, error) = failName, record.name == name { throw error }
        guard let r = find(record.kind, record.serverId!), !r.deleted else { throw Self.notFound() }
        if r.lastKey == key {  // the same write again
            try lose()
            return Remote(serverId: r.serverId, revision: r.revision, created: false)
        }
        if baseRevision != r.revision { throw conflict(r) }
        try refuseIfNoThreats(record)
        r.name = record.name
        r.data = record.data
        r.revision += 1
        seq += 1
        r.seq = seq
        r.lastKey = key
        if let file {
            r.file = file.bytes
            r.fileName = file.name
        }
        try lose()
        return Remote(serverId: r.serverId, revision: r.revision, created: false)
    }

    /// The real server refuses a set of threats whose document has no list of them (400 `invalid_data`).
    private func refuseIfNoThreats(_ record: LocalRecord) throws {
        if record.kind == .threatSet, record.data["threats"]?.arrayValue == nil {
            throw ApiError(status: 400, code: "invalid_data", message: "data must be an object with a list of threats.")
        }
    }

    public func delete(_ record: LocalRecord, baseRevision: Int?, key: String) async throws {
        log.append("delete \(record.kind.rawValue) \(record.serverId ?? -1) base=\(baseRevision.map(String.init) ?? "nil") \(key)")
        try check("delete")
        await onWrite?("delete")
        guard let r = find(record.kind, record.serverId!) else { throw Self.notFound() }
        if r.deleted {
            try lose()
            return
        }
        if r.lastKey != key, let baseRevision, baseRevision != r.revision { throw conflict(r) }
        tombstone(r)
        r.lastKey = key
        try lose()
    }

    private func tombstone(_ r: Rec) {
        r.deleted = true
        r.name = ""
        r.data = JSONObject()
        r.file = nil
        r.fileName = nil
        r.revision += 1
        seq += 1
        r.seq = seq
    }

    public func changes(since: Int) async throws -> ChangeFeed {
        log.append("changes \(since)")
        if let failAll { throw failAll }
        let ours = records.filter { $0.seq > since }.map { r in
            SyncChange(
                type: Self.type(r.kind), id: r.serverId, clientUuid: r.uuid, revision: r.revision, deleted: r.deleted, name: r.name,
                updatedAt: updatedAt(r.seq), seq: r.seq, kind: r.kind == .route ? "sketch" : r.kind == .mission ? "mission" : nil,
                fileName: r.fileName, hasFile: r.file != nil, data: feedData(r))
        }
        let after = (ours + foreign.filter { $0.seq > since }).sorted { $0.seq < $1.seq }
        let page = Array(after.prefix(pageSize))
        return ChangeFeed(cursor: page.last?.seq ?? since, hasMore: after.count > page.count, changes: feedTransform?(page) ?? page)
    }

    static func type(_ kind: RecordKind) -> String {
        switch kind {
        case .lz: "lz"
        case .aircraft: "aircraft"
        case .route, .mission: "route"
        case .pointSet: "pointset"
        case .brief: "brief"
        case .threatSet: "threatset"
        case .document: "document"
        }
    }

    /// The feed carries an LZ's diagram, a route's routes and a brief's document as they are, a profile as the whole record, and a
    /// point set's points as a bare list.
    private func feedData(_ r: Rec) -> JSONTree {
        if r.kind == .pointSet { return r.deleted ? .array([]) : (r.data["points"] ?? .array([])) }
        if r.deleted { return .object(JSONObject()) }
        if r.kind == .aircraft { return .object(snapshot(r)) }
        return .object(r.data)
    }

    public nonisolated func copyFromConflict(_ kind: RecordKind, _ server: JSONObject) -> ServerCopy? { serverCopyOf(kind, server) }

    public func fetchFile(_ kind: RecordKind, serverId: Int) async throws -> Data {
        log.append("file \(serverId)")
        if let failAll { throw failAll }
        downloads += 1
        guard let r = find(kind, serverId), !r.deleted else { throw Self.notFound() }
        guard let file = r.file else { throw ApiError(status: 404, message: "No file") }
        return file
    }

    // MARK: Somebody else (the web, another device) changing things

    public func byUuid(_ kind: RecordKind, _ uuid: String) -> Rec { records.first { $0.kind == kind && $0.uuid == uuid }! }

    public func editElsewhere(_ kind: RecordKind, _ uuid: String, name: String? = nil, data: JSONObject? = nil, file: Data? = nil) {
        let r = byUuid(kind, uuid)
        if let name { r.name = name }
        if let data { r.data = data }
        if let file { r.file = file }
        r.revision += 1
        seq += 1
        r.seq = seq
        r.lastKey = nil
    }

    public func deleteElsewhere(_ kind: RecordKind, _ uuid: String) {
        let r = byUuid(kind, uuid)
        tombstone(r)
        r.lastKey = nil
    }

    @discardableResult
    public func createElsewhere(_ kind: RecordKind, _ uuid: String, name: String, data: JSONObject, file: Data? = nil) -> Rec {
        seq += 1
        let r = Rec(nextId, kind, uuid, 1, name, data, false, seq, nil, file, file != nil ? "\(name).msnx" : nil)
        nextId += 1
        records.append(r)
        return r
    }

    public func live(_ kind: RecordKind) -> [Rec] { records.filter { $0.kind == kind && !$0.deleted } }
}
