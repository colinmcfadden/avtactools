import CoreJS
import CoreMissionPacks
import CoreSync
import Foundation

/// `PackKeeper` on the Library (Android's `LibraryPackKeeper`): the person's own version of an item a pack would not take their edits to,
/// saved as a new record of their own (already named `NAME (my edits)`), in the form the Library keeps that kind, and queued for the
/// server like any record made here. Nothing a person made is lost silently (owner decision, 2026-10-08).
///
/// A version's record is named for good by its key, so keeping it again (the app stopped between keeping it and letting the edits go)
/// finds the record and makes no second one, even if it has been deleted since and the deletion is still waiting to go.
public struct LibraryPackKeeper: PackKeeper {
    let store: any SyncStore
    /// Whether the account may keep a brief in its Library: `/api/briefs` needs `mission_brief`, and a record the server refuses for the
    /// account would wait in the outbox for good. Without it a brief is not kept, and the person is told.
    let keepsBriefs: @Sendable () async -> Bool
    /// The same for a set of threats: `/api/threatsets` needs `threats` and `cloud_save`.
    let keepsThreats: @Sendable () async -> Bool
    let clock: @Sendable () -> String

    public init(
        store: any SyncStore, keepsBriefs: @escaping @Sendable () async -> Bool = { false },
        keepsThreats: @escaping @Sendable () async -> Bool = { false }, clock: @escaping @Sendable () -> String = { isoNow() }
    ) {
        self.store = store
        self.keepsBriefs = keepsBriefs
        self.keepsThreats = keepsThreats
        self.clock = clock
    }

    public func keep(_: String, _ versions: [KeptVersion]) async throws -> [KeptOutcome] {
        var kept: [KeptOutcome] = []
        for version in versions {
            do { kept.append(try await keepOne(version)) } catch {
                // What was kept is said, so its edits go; the rest are offered again.
                if kept.isEmpty { throw error }
                break
            }
        }
        return kept
    }

    private func keepOne(_ version: KeptVersion) async throws -> KeptOutcome {
        guard let kind = Self.kinds[version.kind] else { return .nothingToKeep(key: version.key, reason: "unknown_kind") }
        if kind == .brief, !(await keepsBriefs()) { return .nothingToKeep(key: version.key, reason: "mission_brief_off") }
        if kind == .threatSet, !(await keepsThreats()) { return .nothingToKeep(key: version.key, reason: "threats_off") }
        // Only the server makes a document: a rename or a removal it refused leaves nothing of it to keep here.
        if kind.changedOnline { return .nothingToKeep(key: version.key, reason: "unreadable") }
        guard let document = Self.document(kind, version) else {
            return .nothingToKeep(key: version.key, reason: kind == .pointSet ? PackPoints.emptyPointSet : "unreadable")
        }
        let uuid = Self.uuid(for: version.key)
        let now = clock()
        return try await store.transaction { tx in
            let kept = try tx.record(kind, uuid)
            if kept == nil {
                try tx.put(
                    LocalRecord(
                        kind: kind, uuid: uuid, serverId: nil, baseRevision: nil, name: version.name, data: document, dirty: true,
                        localVersion: 1, updatedAt: now))
                _ = try tx.enqueue(OutboxEntry(kind: kind, uuid: uuid, operation: .create))
            }
            return .saved(.init(key: version.key, kind: version.kind, libraryUuid: uuid, name: kept?.name ?? version.name))
        }
    }

    /// The Library's document for each kind. A set of points as `{"points": [...]}`, and one with none cannot be saved (the server refuses
    /// it), so there is nothing to keep.
    private static func document(_ kind: RecordKind, _ version: KeptVersion) -> JSONObject? {
        if kind == .pointSet {
            guard let points = version.data.arrayValue, !points.isEmpty else { return nil }
            return JSONObject([("points", .array(points))])
        }
        // A brief's document is the person's answers, kept whole (docs/MISSION_BRIEF.md §3). **Not like the web**, whose
        // saveVersionToLibrary would save it as an empty set of routes.
        if kind == .brief || version.asIs { return version.data.objectValue }
        return PackActions.libraryData(version.kind, version.data)?.objectValue
    }

    static let kinds: [String: RecordKind] = [
        "lz": .lz, "route": .route, "pointset": .pointSet, "brief": .brief, "threatset": .threatSet, "document": .document,
    ]

    /// The Library record a kept version is saved as, named by its key so that keeping it twice makes one record.
    static func uuid(for key: String) -> String { ThreatStore.uuid(of: "ezpz-pack-kept:\(key)") }
}
