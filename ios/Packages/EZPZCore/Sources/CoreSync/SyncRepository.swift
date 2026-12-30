import CoreJS
import Foundation

/// What the app does to its saved records, offline or not: make one, edit one, delete one. Each change is written to the store and,
/// if the server has to be told, queued in the outbox. Nothing here waits for the network. Android's `SyncRepository`.
public struct SyncRepository: Sendable {
    let store: any SyncStore
    let ids: any IdSource
    /// The time a change made here is noted at (`LocalRecord.updatedAt`).
    let clock: @Sendable () -> String

    public init(store: any SyncStore, ids: any IdSource = RandomIds(), clock: @escaping @Sendable () -> String = { isoNow() }) {
        self.store = store
        self.ids = ids
        self.clock = clock
    }

    /// The records of a kind that are not deleted, in the order the store holds them.
    public func records(_ kind: RecordKind) async throws -> [LocalRecord] {
        try await store.transaction { try $0.records(kind) }.filter { !$0.deleted }
    }

    public func record(_ kind: RecordKind, _ uuid: String) async throws -> LocalRecord? {
        try await store.transaction { try $0.record(kind, uuid) }.flatMap { $0.deleted ? nil : $0 }
    }

    /// The bytes of the file a record carries, or nil if it has none.
    public func file(_ kind: RecordKind, _ uuid: String) async throws -> Data? {
        try await store.transaction { tx in
            guard let record = try tx.record(kind, uuid), !record.deleted, let ref = record.file else { return nil }
            return try tx.blob(ref.id)
        }
    }

    /// Makes a record. It has its identity at once; the server hears of it at the next sync. A `file` is kept with it.
    @discardableResult
    public func create(
        _ kind: RecordKind, name: String, data: JSONObject, uuid: String? = nil, file: FilePart? = nil
    ) async throws -> LocalRecord {
        try Self.requireQueued(kind)
        let uuid = uuid ?? ids.newUuid()
        let now = clock()
        return try await store.transaction { tx in
            let ref = try file.map { try Self.keep($0, tx) }
            let record = LocalRecord(
                kind: kind, uuid: uuid, serverId: nil, baseRevision: nil, name: name, data: data, dirty: true, localVersion: 1, file: ref,
                updatedAt: now)
            try tx.put(record)
            try tx.enqueue(OutboxEntry(kind: kind, uuid: uuid, operation: .create))
            return record
        }
    }

    /// Changes a record: only what is given. A record the server has not seen yet is updated in place (its CREATE carries it).
    @discardableResult
    public func edit(
        _ kind: RecordKind, _ uuid: String, name: String? = nil, data: JSONObject? = nil, file: FilePart? = nil
    ) async throws
        -> LocalRecord
    {
        try Self.requireQueued(kind)
        let now = clock()
        return try await store.transaction { tx in
            guard var record = try tx.record(kind, uuid), !record.deleted else { throw StoreError("no such record") }
            let hadServer = record.serverId != nil
            if let name { record.name = name }
            if let data { record.data = data }
            if let file { record.file = try Self.keep(file, tx) }
            record.dirty = true
            record.localVersion += 1
            record.updatedAt = now
            try tx.put(record)
            if hadServer, try tx.entryFor(kind, uuid, .update) == nil {
                try tx.enqueue(OutboxEntry(kind: kind, uuid: uuid, operation: .update))
            }
            return record
        }
    }

    /// Deletes a record. If the server never saw it, it is simply gone. If it may have (a send was attempted and no answer came), the
    /// deletion is queued behind the create, so a record that did reach the server does not come back.
    public func delete(_ kind: RecordKind, _ uuid: String) async throws {
        try Self.requireQueued(kind)
        try await store.transaction { tx in
            guard var current = try tx.record(kind, uuid) else { return }
            let create = try tx.entryFor(kind, uuid, .create)
            let neverSent = current.serverId == nil && (create == nil || create!.attempts == 0 || create!.blocked)
            if neverSent {
                for entry in try tx.outbox() where entry.kind == kind && entry.uuid == uuid { try tx.dequeue(entry.seq) }
                try tx.remove(kind, uuid)
                return
            }
            // An edit waiting to be sent is moot. One sent and unanswered is not: it may have been applied, so it is settled first.
            if let update = try tx.entryFor(kind, uuid, .update), update.sent == nil { try tx.dequeue(update.seq) }
            current.deleted = true
            current.dirty = true
            current.localVersion += 1
            try tx.put(current)
            if try tx.entryFor(kind, uuid, .delete) == nil { try tx.enqueue(OutboxEntry(kind: kind, uuid: uuid, operation: .delete)) }
        }
    }

    // MARK: A record changed online

    /// Holds what the server answered for a record changed online (a document's upload, rename or new version), as the next pull would
    /// bring it, with nothing waiting. `data` nil keeps the document held (a rename's answer has none); a record not held yet needs one,
    /// and without it is left for the pull. An answer older than what is held changes nothing, so a pull that came first is never undone.
    public func take(
        _ kind: RecordKind, _ uuid: String, serverId: Int, revision: Int, name: String, data: JSONObject?, updatedAt: String? = nil
    ) async throws {
        guard kind.changedOnline else { throw StoreError("only a record changed online is taken from an answer") }
        let now = clock()
        try await store.transaction { tx in
            guard var current = try tx.record(kind, uuid) else {
                guard let data else { return }
                try tx.put(
                    LocalRecord(
                        kind: kind, uuid: uuid, serverId: serverId, baseRevision: revision, name: name, data: data,
                        updatedAt: updatedAt ?? now))
                return
            }
            guard (current.baseRevision ?? -1) < revision else { return }
            current.serverId = serverId
            current.baseRevision = revision
            current.name = name
            current.data = data ?? current.data
            current.updatedAt = updatedAt ?? now
            try tx.put(current)
        }
    }

    /// Lets go of a record the server has deleted at our asking, as its tombstone will when it comes.
    public func forget(_ kind: RecordKind, _ uuid: String) async throws {
        guard kind.changedOnline else { throw StoreError("only a record changed online is let go of without the outbox") }
        try await store.transaction { try $0.remove(kind, uuid) }
    }

    /// A document made or changed here would wait in the outbox for good, since no route takes its content.
    private static func requireQueued(_ kind: RecordKind) throws {
        if kind.changedOnline { throw StoreError("a document is changed online, never queued") }
    }

    /// How many changes are waiting to go.
    public func pending() async throws -> Int { try await store.transaction { try $0.outbox().count } }

    static func keep(_ file: FilePart, _ tx: any SyncTransaction) throws -> FileRef {
        let id = FileHash.of(file.bytes)
        try tx.putBlob(id, file.bytes)
        return FileRef(id: id, name: file.name)
    }
}

/// An instant as Kotlin's `Instant.toString()` writes one in UTC: seconds, and a fraction only when there is one.
public func isoNow(_ date: Date = Date()) -> String {
    let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    return date.formatted(style)
}

/// How long to wait before the next try after a sync that did not finish: doubling from five seconds to a cap of fifteen minutes,
/// `jitter` (0 to 1) adding up to 20% so devices that lost signal together do not come back together.
public enum RetryPolicy {
    public static func delaySeconds(failures: Int, jitter: Double = 0) -> Double {
        precondition(failures >= 0, "failures cannot be negative")
        let base = min(15 * 60, 5 * pow(2, Double(min(failures, 30))))
        return base * (1 + 0.2 * min(1, max(0, jitter)))
    }
}
