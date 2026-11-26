import CoreJS
import CoreModel
import CorePlanning
import CoreSync
import Foundation

/// One saved set of routes, or one imported mission, in a list: enough to show and pick it without opening it.
public struct RouteSetSummary: Sendable, Equatable, Identifiable {
    /// The record's identity (its `client_uuid`).
    public var uuid: String
    public var name: String
    /// How many routes it holds, those this version cannot read included (they are kept, so they count).
    public var routeCount: Int
    public var sync: SyncStatus
    public var conflictOf: String?
    /// An imported AMPS mission (its file is what is saved), not a set drawn here.
    public var isMission = false
    /// Every point of its routes, shaping points included; nil for a mission, whose file is not read to draw a list.
    public var pointCount: Int?
    /// A mission's file name as imported (`GOAT_SUCKER.msnx`).
    public var fileName: String?
    public var updatedAt: String?
    public var id: String { uuid }
}

/// The saved sets of routes on this device (Android's `RouteRepository`): made, opened, changed and deleted offline, and synced when
/// there is signal. A set is stored as the JSON the web saves in a route's `route_data` (`RouteSets`), whole, so one made here opens
/// on the web and back and a field a newer release adds survives. An imported AMPS mission (its file the document) is kept here too.
public struct RouteRepository: Sendable {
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

    /// The sets and missions as a list: sets first, in the order the store holds them.
    public func summaries() async throws -> [RouteSetSummary] {
        try await sync.records(.route).map(summarize) + sync.records(.mission).map(summarizeMission)
    }

    /// A new set of `routes` named `name`, queued for the server at once.
    public func create(name: String, routes: [SketchRoute] = []) async throws -> RouteSet {
        let set = RouteSet(id: newId(), name: name, routes: routes)
        try await sync.create(.route, name: name, data: RouteSets.serialize(set), uuid: set.id)
        requests.requestSync()
        return set
    }

    /// The set, or nil if there is none (deleted, or never here).
    public func open(_ uuid: String) async throws -> RouteSet? {
        try await sync.record(.route, uuid).map(setOf)
    }

    /// Writes the set's changes to its record. Returns it as now stored: the same, unless its record was deleted while it was open;
    /// then the work is kept under a new id, since the server holds the old one as a deletion (an edit outlives a delete).
    public func save(_ set: RouteSet) async throws -> RouteSet {
        if try await sync.record(.route, set.id) == nil {
            var restored = set
            restored.id = newId()
            restored.savedId = nil
            try await sync.create(.route, name: restored.name, data: RouteSets.serialize(restored), uuid: restored.id)
            requests.requestSync()
            return restored
        }
        try await sync.edit(.route, set.id, name: set.name, data: RouteSets.serialize(set))
        requests.requestSync()
        return set
    }

    public func rename(_ uuid: String, to name: String) async throws {
        if try await sync.record(.mission, uuid) != nil {
            // Only the name: the file is neither read nor written again.
            try await sync.edit(.mission, uuid, name: name)
            requests.requestSync()
            return
        }
        guard var set = try await open(uuid) else { return }
        set.name = name
        _ = try await save(set)
    }

    public func delete(_ uuid: String) async throws {
        let kind: RecordKind = try await sync.record(.mission, uuid) != nil ? .mission : .route
        try await sync.delete(kind, uuid)
        requests.requestSync()
    }

    /// A copy named `name` under an identity of its own (a set's routes whole, a mission with its file as stored now), as the web's
    /// *Duplicate*. Its id, or nil when there is nothing to copy.
    public func duplicate(_ uuid: String, name: String) async throws -> String? {
        let copy = newId()
        if let mission = try await sync.record(.mission, uuid) {
            guard let bytes = try await sync.file(.mission, uuid) else { return nil }
            try await sync.create(
                .mission, name: name, data: mission.data, uuid: copy,
                file: FilePart(name: mission.file?.name ?? "\(name).msnx", bytes: bytes))
        } else {
            guard let record = try await sync.record(.route, uuid) else { return nil }
            try await sync.create(.route, name: name, data: record.data, uuid: copy)
        }
        requests.requestSync()
        return copy
    }

    /// `record` as a set, as `open` reads one.
    public func setOf(_ record: LocalRecord) -> RouteSet {
        RouteSets.parse(id: record.uuid, savedId: record.serverId, name: record.name, data: record.data)
    }

    private func summarize(_ record: LocalRecord) -> RouteSetSummary {
        let set = setOf(record)
        return RouteSetSummary(
            uuid: record.uuid, name: record.name, routeCount: set.routes.count + set.unreadable.count, sync: record.status,
            conflictOf: record.conflictOf, pointCount: set.routes.reduce(0) { $0 + $1.points.count }, updatedAt: record.updatedAt)
    }

    /// A mission's count comes from the summary kept beside its file: the file is not read to draw a list.
    private func summarizeMission(_ record: LocalRecord) -> RouteSetSummary {
        RouteSetSummary(
            uuid: record.uuid, name: record.name, routeCount: record.data["routes"]?.arrayValue?.count ?? 0, sync: record.status,
            conflictOf: record.conflictOf, isMission: true, fileName: record.file?.name, updatedAt: record.updatedAt)
    }
}

/// The open set of routes: a `DocumentSession` of route sets. Nothing in a set follows from anything else, so there is nothing to tidy.
public typealias RouteSession = DocumentSession<RouteSet>

extension DocumentSession where D == RouteSet {
    public static func routes(
        _ repository: RouteRepository,
        wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) -> RouteSession {
        RouteSession(
            store: DocumentStore(open: { try await repository.open($0) }, save: { try await repository.save($0) }),
            idOf: { $0.id },
            reidentify: { set, saved in
                var set = set
                set.id = saved.id
                set.savedId = saved.savedId
                return set
            },
            wait: wait)
    }
}

extension RouteSet {
    /// The set with point `pointId` of route `routeId` moved to where `to` puts it, as a person moves one (the plan's nudge, the
    /// crosshair, a typed grid, a drag). It forgets a charted elevation the point had snapped to and the ground elevation fetched for
    /// the old place, which is not this place's (altitudes above the ground would be measured from the wrong ground): the web keeps the
    /// fetched one; here it is dropped until the next fetch. The same set when the route has no such point.
    public func withPointMoved(_ routeId: String, _ pointId: String, _ to: (LatLon) -> LatLon) -> RouteSet {
        mapRoute(routeId) { route in
            guard let point = route.points.first(where: { $0.id?.utf16.elementsEqual(pointId.utf16) == true }) else { return route }
            let at = to(LatLon(lat: point.lat, lon: point.lon))
            var moved = SketchOps.move(route, pointId, at.lat, at.lon, nil)
            moved.elevations[pointId] = nil
            return moved
        }
    }
}
