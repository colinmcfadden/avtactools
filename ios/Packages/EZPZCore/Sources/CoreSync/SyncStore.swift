import CoreJS
import CryptoKit
import Foundation
import Synchronization

/// Where records, the outbox and the pull cursor live: SQLite through GRDB in the app (`CoreDatabase`), memory in tests. Each
/// `transaction` is atomic and excludes every other, so a change made while a sync runs never sees half of it. A transaction is
/// synchronous: nothing in one waits for the network (GRDB's writes are synchronous too).
public protocol SyncStore: Sendable {
    func transaction<T: Sendable>(_ block: @Sendable (any SyncTransaction) throws -> T) async throws -> T
}

public protocol SyncTransaction {
    func record(_ kind: RecordKind, _ uuid: String) throws -> LocalRecord?
    /// The records of a kind, in the order the store holds them (the order they were first put: an edit keeps its place).
    func records(_ kind: RecordKind) throws -> [LocalRecord]
    func put(_ record: LocalRecord) throws
    func remove(_ kind: RecordKind, _ uuid: String) throws

    /// Every entry, oldest first.
    func outbox() throws -> [OutboxEntry]
    func entryFor(_ kind: RecordKind, _ uuid: String, _ operation: SyncOperation) throws -> OutboxEntry?
    /// Adds the entry, assigning its sequence number (never one used before).
    @discardableResult func enqueue(_ entry: OutboxEntry) throws -> OutboxEntry
    func update(_ entry: OutboxEntry) throws
    func dequeue(_ seq: Int64) throws

    func cursor() throws -> Int
    func setCursor(_ cursor: Int) throws

    /// The bytes of a file, by `FileRef.id`; nil if the store has none by that name.
    func blob(_ id: String) throws -> Data?
    /// Keeps `bytes` under `id`, which must be `FileHash.of` them. A file no record and no send in progress refers to is dropped when
    /// the transaction ends.
    func putBlob(_ id: String, _ bytes: Data) throws
}

/// What names a file in the store: the SHA-256 of its bytes, in lower-case hex.
public enum FileHash {
    public static func of(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
}

public struct StoreError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// A store that lives in memory: for tests.
public final class InMemorySyncStore: SyncStore {
    struct Key: Hashable {
        var kind: RecordKind
        var uuid: String
    }

    struct State {
        var order: [Key] = []
        var records: [Key: LocalRecord] = [:]
        var entries: [Int64: OutboxEntry] = [:]
        var blobs: [String: Data] = [:]
        var nextSeq: Int64 = 1
        var cursor = 0
        var transactions = 0
    }

    private let state = Mutex(State())

    public init() {}

    /// How many transactions have run, for tests that look at what was batched.
    public var transactions: Int { state.withLock { $0.transactions } }
    /// How many files the store holds.
    public var blobCount: Int { state.withLock { $0.blobs.count } }

    final class Tx: SyncTransaction {
        var s: State
        init(_ s: State) { self.s = s }

        func record(_ kind: RecordKind, _ uuid: String) -> LocalRecord? { s.records[Key(kind: kind, uuid: uuid)] }
        func records(_ kind: RecordKind) -> [LocalRecord] { s.order.compactMap { s.records[$0] }.filter { $0.kind == kind } }
        func put(_ record: LocalRecord) {
            let key = Key(kind: record.kind, uuid: record.uuid)
            if s.records[key] == nil { s.order.append(key) }
            s.records[key] = record
        }
        func remove(_ kind: RecordKind, _ uuid: String) {
            let key = Key(kind: kind, uuid: uuid)
            if s.records.removeValue(forKey: key) != nil { s.order.removeAll { $0 == key } }
        }
        func outbox() -> [OutboxEntry] { s.entries.values.sorted { $0.seq < $1.seq } }
        func entryFor(_ kind: RecordKind, _ uuid: String, _ operation: SyncOperation) -> OutboxEntry? {
            outbox().first { $0.kind == kind && $0.uuid == uuid && $0.operation == operation }
        }
        func enqueue(_ entry: OutboxEntry) -> OutboxEntry {
            var added = entry
            added.seq = s.nextSeq
            s.nextSeq += 1
            s.entries[added.seq] = added
            return added
        }
        func update(_ entry: OutboxEntry) throws {
            guard s.entries[entry.seq] != nil else { throw StoreError("no such entry") }
            s.entries[entry.seq] = entry
        }
        func dequeue(_ seq: Int64) { s.entries.removeValue(forKey: seq) }
        func cursor() -> Int { s.cursor }
        func setCursor(_ cursor: Int) { s.cursor = cursor }
        func blob(_ id: String) -> Data? { s.blobs[id] }
        func putBlob(_ id: String, _ bytes: Data) { s.blobs[id] = bytes }

        func dropUnreferencedBlobs() {
            var used = Set<String>()
            for r in s.records.values { if let f = r.file { used.insert(f.id) } }
            for e in s.entries.values { if let f = e.sent?.file { used.insert(f.id) } }
            s.blobs = s.blobs.filter { used.contains($0.key) }
        }
    }

    public func transaction<T: Sendable>(_ block: @Sendable (any SyncTransaction) throws -> T) async throws -> T {
        try state.withLock { s in
            s.transactions += 1
            // All or nothing: a block that throws leaves the store as it was.
            let tx = Tx(s)
            let result = try block(tx)
            tx.dropUnreferencedBlobs()
            s = tx.s
            return result
        }
    }
}
