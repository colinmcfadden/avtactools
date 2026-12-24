import Foundation
import Synchronization

/// A store that says when records change, so a list a screen shows updates itself: a sync that brings one in, an edit, a delete
/// (Android's `RecordFeed`, which Room's queries give it). It wraps any store and notes, in each transaction, which kinds it put or
/// removed; once the transaction has committed it tells everyone listening. A transaction that only read says nothing, so a reader
/// that reads again when told is never told of its own reading.
public final class ObservedSyncStore: SyncStore {
    private let inner: any SyncStore
    private let listeners = Mutex<[UUID: AsyncStream<Set<RecordKind>>.Continuation]>([:])

    public init(_ inner: any SyncStore) { self.inner = inner }

    public func transaction<T: Sendable>(_ block: @Sendable (any SyncTransaction) throws -> T) async throws -> T {
        let (result, touched) = try await inner.transaction { tx in
            let noting = Noting(tx)
            let result = try block(noting)
            return (result, noting.touched)
        }
        if !touched.isEmpty { tell(touched) }
        return result
    }

    /// The kinds changed by each transaction that changed records, from now on. Ends when the caller stops iterating.
    public func changes() -> AsyncStream<Set<RecordKind>> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Set<RecordKind>.self, bufferingPolicy: .unbounded)
        continuation.onTermination = { [weak self] _ in _ = self?.listeners.withLock { $0.removeValue(forKey: id) } }
        listeners.withLock { $0[id] = continuation }
        return stream
    }

    private func tell(_ kinds: Set<RecordKind>) {
        for listener in listeners.withLock({ Array($0.values) }) { listener.yield(kinds) }
    }

    private final class Noting: SyncTransaction {
        let tx: any SyncTransaction
        var touched = Set<RecordKind>()
        init(_ tx: any SyncTransaction) { self.tx = tx }

        func record(_ kind: RecordKind, _ uuid: String) throws -> LocalRecord? { try tx.record(kind, uuid) }
        func records(_ kind: RecordKind) throws -> [LocalRecord] { try tx.records(kind) }
        func put(_ record: LocalRecord) throws {
            try tx.put(record)
            touched.insert(record.kind)
        }
        func remove(_ kind: RecordKind, _ uuid: String) throws {
            try tx.remove(kind, uuid)
            touched.insert(kind)
        }
        func outbox() throws -> [OutboxEntry] { try tx.outbox() }
        func entryFor(_ kind: RecordKind, _ uuid: String, _ operation: SyncOperation) throws -> OutboxEntry? {
            try tx.entryFor(kind, uuid, operation)
        }
        func enqueue(_ entry: OutboxEntry) throws -> OutboxEntry { try tx.enqueue(entry) }
        func update(_ entry: OutboxEntry) throws { try tx.update(entry) }
        func dequeue(_ seq: Int64) throws { try tx.dequeue(seq) }
        func cursor() throws -> Int { try tx.cursor() }
        func setCursor(_ cursor: Int) throws { try tx.setCursor(cursor) }
        func blob(_ id: String) throws -> Data? { try tx.blob(id) }
        func putBlob(_ id: String, _ bytes: Data) throws { try tx.putBlob(id, bytes) }
    }
}
