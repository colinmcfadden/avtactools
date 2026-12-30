import CoreJS
import Foundation

/// The kinds of saved record that sync, as Android's `RecordKind`. A `.route` record is a *set* of sketched routes under one name (the
/// server's `kind: sketch` saved route). A `.pointSet` record is the points of one `.LPS` import, its document `{"points": [...]}`. A
/// `.mission` record is an imported AMPS mission (the server's `kind: mission`): **its file is the document** (`LocalRecord.file`), and
/// its `data` is only the summary the server keeps beside it. A `.brief` is a mission brief kept in the Library (`/api/briefs`, which
/// needs `mission_brief`). A `.threatSet` is a named set of threats, `{version: 1, threats: [...]}`. A `.document` is a document in the
/// Library (docs/DOCUMENTS.md): its `data` names its PDF and page text by their hashes, and it is **pulled and never queued**, since only
/// the server makes one from a file.
///
/// The raw values are Android's enum names, which is how Room stores a kind: the GRDB store keeps the same text.
public enum RecordKind: String, Sendable, CaseIterable, Hashable {
    case lz = "LZ"
    case aircraft = "AIRCRAFT"
    case route = "ROUTE"
    case pointSet = "POINT_SET"
    case mission = "MISSION"
    case brief = "BRIEF"
    case threatSet = "THREAT_SET"
    case document = "DOCUMENT"

    /// Changed online and never queued: no route takes its content from a client.
    public var changedOnline: Bool { self == .document }
}

/// A file a record carries beside its document: an AMPS mission's `.msnx`. `id` is the SHA-256 of the bytes, so a file is kept once and
/// can never change under its name, which lets a send in progress and the record refer to the same bytes without copying them.
public struct FileRef: Sendable, Hashable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One saved record on this device. Its identity is `uuid`, chosen here when it is made; the server's id and revision arrive with its
/// first answer.
public struct LocalRecord: Sendable, Equatable {
    public var kind: RecordKind
    public var uuid: String
    /// The server's id, once it has one.
    public var serverId: Int?
    /// The server revision this copy is based on: sent as `If-Match`, so an edit never overwrites a newer one.
    public var baseRevision: Int?
    public var name: String
    /// The document, as the server holds it, kept whole (a field a newer web release adds survives).
    public var data: JSONObject
    /// Edits not yet confirmed by the server.
    public var dirty: Bool
    /// Deleted here, and the server not told yet (or not yet confirmed). Hidden from lists.
    public var deleted: Bool
    /// Counts local edits, so a push can tell whether the record changed while it was in flight.
    public var localVersion: Int
    /// Set on the copy kept beside a record after a conflict: the uuid of the record it was made from.
    public var conflictOf: String?
    /// The file the record carries (`.mission` only).
    public var file: FileRef?
    /// When it last changed, an ISO instant: this device's clock for a change made here, the server's `updated_at` for one a pull
    /// brought. Nil for a record kept before the app noted it: no time is made up.
    public var updatedAt: String?

    public init(
        kind: RecordKind, uuid: String, serverId: Int?, baseRevision: Int?, name: String, data: JSONObject, dirty: Bool = false,
        deleted: Bool = false, localVersion: Int = 0, conflictOf: String? = nil, file: FileRef? = nil, updatedAt: String? = nil
    ) {
        self.kind = kind
        self.uuid = uuid
        self.serverId = serverId
        self.baseRevision = baseRevision
        self.name = name
        self.data = data
        self.dirty = dirty
        self.deleted = deleted
        self.localVersion = localVersion
        self.conflictOf = conflictOf
        self.file = file
        self.updatedAt = updatedAt
    }

    /// What to show beside the record.
    public var status: SyncStatus {
        if conflictOf != nil { return .conflict }
        if dirty || deleted || serverId == nil { return .pending }
        return .synced
    }

    public static func == (a: LocalRecord, b: LocalRecord) -> Bool {
        a.kind == b.kind && a.uuid == b.uuid && a.serverId == b.serverId && a.baseRevision == b.baseRevision && a.name == b.name
            && JSONTree.object(a.data) == JSONTree.object(b.data) && a.dirty == b.dirty && a.deleted == b.deleted
            && a.localVersion == b.localVersion && a.conflictOf == b.conflictOf && a.file == b.file && a.updatedAt == b.updatedAt
    }
}

public enum SyncStatus: Sendable { case synced, pending, conflict }

/// Raw values as Room stores them.
public enum SyncOperation: String, Sendable { case create = "CREATE", update = "UPDATE", delete = "DELETE" }

/// What was sent for an entry, exactly, kept until the server gives a definitive answer.
///
/// A send whose answer is lost may have been applied. The only safe thing next is to send the same thing again under the same `key`,
/// which the server recognises as the same write. Sending *newer* content under a new key on the old revision would be refused as a
/// conflict with the device's own earlier write. So the attempt is a snapshot, repeated as it was until it is answered.
public struct Attempt: Sendable, Equatable {
    public var key: String
    /// The record's local version when this was made. A record at a later version has changed since.
    public var version: Int
    public var baseRevision: Int?
    public var name: String
    public var data: JSONObject
    /// The file as it was when this was made: immutable, since it names bytes by their hash.
    public var file: FileRef?

    public init(key: String, version: Int, baseRevision: Int?, name: String, data: JSONObject, file: FileRef? = nil) {
        self.key = key
        self.version = version
        self.baseRevision = baseRevision
        self.name = name
        self.data = data
        self.file = file
    }

    public static func == (a: Attempt, b: Attempt) -> Bool {
        a.key == b.key && a.version == b.version && a.baseRevision == b.baseRevision && a.name == b.name
            && JSONTree.object(a.data) == JSONTree.object(b.data) && a.file == b.file
    }
}

/// A change waiting to go to the server. One per record per kind of change, in the order the changes were made.
public struct OutboxEntry: Sendable, Equatable {
    public var seq: Int64
    public var kind: RecordKind
    public var uuid: String
    public var operation: SyncOperation
    /// The send in progress, if any: repeated as it is until the server answers.
    public var sent: Attempt?
    /// Times this was sent without a final answer. Past zero, a CREATE may already have reached the server.
    public var attempts: Int
    public var lastError: String?
    /// The server refused this for good (not a conflict, not a network failure): the person has to look at it.
    public var blocked: Bool

    public init(
        seq: Int64 = 0, kind: RecordKind, uuid: String, operation: SyncOperation, sent: Attempt? = nil, attempts: Int = 0,
        lastError: String? = nil, blocked: Bool = false
    ) {
        self.seq = seq
        self.kind = kind
        self.uuid = uuid
        self.operation = operation
        self.sent = sent
        self.attempts = attempts
        self.lastError = lastError
        self.blocked = blocked
    }
}

/// The most characters a saved record's name may have: the server's `name` columns are `String(100)`.
public let maxName = 100

/// `text` cut to at most `max` characters (code points), so a character made of two UTF-16 units is never split. Code points, not
/// Swift's grapheme clusters: the server counts them so.
public func cutToCharacters(_ text: String, _ max: Int) -> String {
    let scalars = text.unicodeScalars
    guard scalars.count > max else { return text }
    return String(String.UnicodeScalarView(scalars.prefix(Swift.max(0, max))))
}
