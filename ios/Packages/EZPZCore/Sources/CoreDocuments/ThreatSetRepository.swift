import CoreJS
import CoreModel
import CoreSync
import Foundation

/// The saved sets of threats (Android's `ThreatSetRepository`): a record of kind `threatSet` whose document is `{version, threats}`
/// (`ThreatSets`), terrain masks with their threats, synced as any record.
public struct ThreatSetRepository: Sendable {
    let sync: SyncRepository
    let requests: any SyncRequests
    let newId: @Sendable () -> String

    public init(
        sync: SyncRepository, requests: any SyncRequests = NoSyncRequests(),
        newId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.sync = sync
        self.requests = requests
        self.newId = newId
    }

    public func records() async throws -> [LocalRecord] { try await sync.records(.threatSet) }

    public func record(_ uuid: String) async throws -> LocalRecord? { try await sync.record(.threatSet, uuid) }

    public func summaries() async throws -> [ThreatSetListing] {
        try await records().map {
            ThreatSetListing(
                uuid: $0.uuid, name: $0.name, threatCount: ThreatSets.countIn($0.data), sync: $0.status, conflictOf: $0.conflictOf,
                updatedAt: $0.updatedAt)
        }
    }

    func create(_ uuid: String, name: String, document: JSONObject) async throws {
        try await sync.create(.threatSet, name: name, data: document, uuid: uuid)
    }

    /// Writes a changed name or document (nil for one not changed).
    func edit(_ uuid: String, name: String?, document: JSONObject?) async throws {
        try await sync.edit(.threatSet, uuid, name: name, data: document)
    }

    func rename(_ uuid: String, to name: String) async throws {
        try await sync.edit(.threatSet, uuid, name: name)
        requests.requestSync()
    }

    func delete(_ uuid: String) async throws {
        try await sync.delete(.threatSet, uuid)
        requests.requestSync()
    }

    /// A copy of a saved set under an identity of its own, called `NAME 2` (the next free). Nil when the set is not there.
    @discardableResult
    public func duplicate(_ uuid: String) async throws -> String? {
        guard let record = try await record(uuid) else { return nil }
        let copy = newId()
        try await create(copy, name: try await freeName(record.name), document: record.data)
        requests.requestSync()
        return copy
    }

    /// `name`, or the next `NAME 2` no saved set has.
    func freeName(_ name: String) async throws -> String { LzNames.free(name, try await records().map(\.name)) }
}

/// One saved set of threats in a list.
public struct ThreatSetListing: Sendable, Equatable, Identifiable {
    public var uuid: String
    public var name: String
    public var threatCount: Int
    public var sync: SyncStatus
    public var conflictOf: String?
    public var updatedAt: String?
    public var id: String { uuid }
}
