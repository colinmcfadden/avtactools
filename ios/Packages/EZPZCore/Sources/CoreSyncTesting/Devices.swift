import CoreJS
import CoreNetwork
import CoreSync
import Foundation
import Synchronization

/// Predictable identities and keys, so a test can say which one it means: `A-uuid-1`, `A-key-1`.
public final class SequentialIds: IdSource {
    private let prefix: String
    private let counts = Mutex((uuids: 0, keys: 0))

    public init(_ prefix: String) { self.prefix = prefix }

    public func newUuid() -> String { "\(prefix)-uuid-\(counts.withLock { $0.uuids += 1; return $0.uuids })" }
    public func newKey() -> String { "\(prefix)-key-\(counts.withLock { $0.keys += 1; return $0.keys })" }
}

/// One device: its own store, its repository, and an engine talking to some server.
public struct Device: Sendable {
    public let label: String
    public let store: any SyncStore
    public let repository: SyncRepository
    public let engine: SyncEngine

    /// The time a device's engine sees, 2026-10-02 14:32 UTC, so a conflict copy's name is known.
    public static let fixedNow = Date(timeIntervalSince1970: 1_790_951_520)

    public init(_ label: String, api: any SyncApi, ids: (any IdSource)? = nil, store: any SyncStore = InMemorySyncStore()) {
        let ids = ids ?? SequentialIds(label)
        self.label = label
        self.store = store
        repository = SyncRepository(store: store, ids: ids)
        engine = SyncEngine(
            api: api, store: store, ids: ids, deviceLabel: label, now: { Device.fixedNow }, zone: TimeZone(identifier: "UTC")!)
    }

    @discardableResult public func sync() async -> SyncReport { await engine.sync() }

    /// The names of the records of a kind that are not deleted, sorted.
    public func names(_ kind: RecordKind) async throws -> [String] { try await repository.records(kind).map(\.name).sorted() }
    public func record(_ kind: RecordKind, _ uuid: String) async throws -> LocalRecord? { try await repository.record(kind, uuid) }
    public func outbox() async throws -> [OutboxEntry] { try await store.transaction { try $0.outbox() } }
}

/// A document of plain fields: numbers as numbers, the rest as text.
public func doc(_ pairs: (String, Any)...) -> JSONObject {
    JSONObject(
        pairs.map { key, value in
            switch value {
            case let n as Int: (key, JSONTree.number(Double(n)))
            case let n as Double: (key, JSONTree.number(n))
            default: (key, JSONTree.string("\(value)"))
            }
        })
}
