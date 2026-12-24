import CoreJS
import CoreModel
import CoreNetwork
import CoreSync
import Foundation
import Observation

/// Where the admin's master list of airframes comes from (`GET /api/aircraft-profiles`).
public protocol MasterProfileSource: Sendable {
    func fetchMasterProfiles() async throws -> [AircraftProfile]
}

extension ApiClient: MasterProfileSource {
    public func fetchMasterProfiles() async throws -> [AircraftProfile] {
        try await aircraftProfiles().map { AircraftProfile.normalize($0.json) }
    }
}

/// Where the master list is kept between launches, so the airframes are there with no signal.
public protocol MasterProfileStore: AnyObject {
    func read() -> [AircraftProfile]
    func write(_ profiles: [AircraftProfile]) throws
}

/// Which airframe this device plans with (the web keeps it in `localStorage` under `avtac.aircraftProfile`): by slug, so it survives a
/// database that renumbers ids.
public protocol AircraftChoiceStore: AnyObject {
    func slug() -> String?
    func choose(_ slug: String)
}

public final class InMemoryMasterProfileStore: MasterProfileStore {
    public var kept: [AircraftProfile]
    public init(_ kept: [AircraftProfile] = []) { self.kept = kept }
    public func read() -> [AircraftProfile] { kept }
    public func write(_ profiles: [AircraftProfile]) { kept = profiles }
}

public final class InMemoryAircraftChoice: AircraftChoiceStore {
    public var chosen: String?
    public init(_ chosen: String? = nil) { self.chosen = chosen }
    public func slug() -> String? { chosen }
    public func choose(_ slug: String) { chosen = slug }
}

/// One airframe in the list. Own profiles are the user's and sync; the master list is the admin's and does not. An own profile the
/// server has not seen has no slug yet (the server makes it from the designation) and cannot be chosen or put on a diagram until it
/// has. A `conflictOf` entry is the user's version of one another device changed: listed to be settled, never chosen.
public struct AircraftEntry: Sendable, Equatable, Identifiable {
    public var profile: AircraftProfile
    public var own: Bool
    /// The record's identity, for an own profile.
    public var uuid: String?
    public var sync: SyncStatus?
    public var conflictOf: String?

    public var usable: Bool { !profile.slug.isEmpty && conflictOf == nil }
    /// An own profile the server has not yet named: usable once it has synced.
    public var waiting: Bool { own && conflictOf == nil && profile.slug.isEmpty }
    public var id: String { uuid ?? "master:\(profile.slug)" }
}

/// The aircraft the app knows (Android's `AircraftProfiles`): the master list (the admin's, kept on the device and refreshed when
/// there is signal) and the user's own profiles (sync records, so they are made and changed offline), and the one this device plans
/// with. Until anything has loaded, and whenever the chosen one has gone, the built-in UH-60L stands in.
@MainActor
@Observable
public final class AircraftProfiles {
    public private(set) var entries: [AircraftEntry] = []

    @ObservationIgnored private let sync: SyncRepository
    @ObservationIgnored private let store: MasterProfileStore
    @ObservationIgnored private let source: any MasterProfileSource
    @ObservationIgnored private let choice: AircraftChoiceStore
    @ObservationIgnored private let requests: any SyncRequests
    private var master: [AircraftProfile]
    private var chosen: String?

    public init(
        sync: SyncRepository, store: MasterProfileStore, source: any MasterProfileSource, choice: AircraftChoiceStore,
        requests: any SyncRequests = NoSyncRequests()
    ) {
        self.sync = sync
        self.store = store
        self.source = source
        self.choice = choice
        self.requests = requests
        master = store.read().filter(\.isSystem)
        chosen = choice.slug()
        entries = master.map { AircraftEntry(profile: $0, own: false) }
    }

    /// The airframes that can be chosen and put on a diagram.
    public var profiles: [AircraftProfile] { entries.filter(\.usable).map(\.profile) }

    /// The mission aircraft.
    public var active: AircraftProfile {
        let list = profiles
        return list.first { chosen != nil && $0.slug == chosen } ?? list.first { $0.slug == AircraftProfile.fallback.slug }
            ?? .fallback
    }

    /// Reads the user's own profiles again from the store (the app calls it when aircraft records change).
    public func reload() async {
        guard let records = try? await sync.records(.aircraft) else { return }
        let own = records.map { r -> AircraftEntry in
            let raw = r.data.setting("name", .string(r.name))
            var profile = AircraftProfile.normalize(raw)
            profile.slug = raw["slug"]?.stringValue ?? ""
            profile.isSystem = false
            profile.id = r.serverId.map(Int64.init)
            return AircraftEntry(profile: profile, own: true, uuid: r.uuid, sync: r.status, conflictOf: r.conflictOf)
        }
        .sorted { $0.profile.name.lowercased() < $1.profile.name.lowercased() }
        entries = master.map { AircraftEntry(profile: $0, own: false) } + own
    }

    /// Chooses `slug` as the mission aircraft and remembers it. False, and nothing changes, if no usable airframe has it.
    @discardableResult
    public func select(_ slug: String) -> Bool {
        guard profiles.contains(where: { $0.slug == slug }) else { return false }
        choice.choose(slug)
        chosen = slug
        return true
    }

    /// Makes a profile of `draft`, at once and with no signal. Nil when made, or what is wrong with the draft in words.
    public func create(_ draft: AircraftDraft) async throws -> String? {
        switch draft.check() {
        case .refused(let message): return message
        case .valid(let name, let data):
            try await sync.create(.aircraft, name: name, data: data)
            requests.requestSync()
            await reload()
            return nil
        }
    }

    /// Changes own profile `uuid` to what `draft` says; what the form does not show is left as it was.
    public func update(_ uuid: String, _ draft: AircraftDraft) async throws -> String? {
        guard let current = try await sync.record(.aircraft, uuid) else { return "That aircraft is no longer here." }
        switch draft.check(current.data) {
        case .refused(let message): return message
        case .valid(let name, let data):
            try await sync.edit(.aircraft, uuid, name: name, data: data)
            requests.requestSync()
            await reload()
            return nil
        }
    }

    /// Deletes own profile `uuid`. As the mission aircraft the choice falls back to the UH-60L.
    public func delete(_ uuid: String) async throws {
        try await sync.delete(.aircraft, uuid)
        requests.requestSync()
        await reload()
    }

    /// Asks the server for the master list and keeps it. False if it sent no master airframes (a fault, not "there are none").
    @discardableResult
    public func refresh() async throws -> Bool {
        let fetched = try await source.fetchMasterProfiles().filter(\.isSystem)
        guard !fetched.isEmpty else { return false }
        if fetched != master {
            try? store.write(fetched)
            master = fetched
            entries = master.map { AircraftEntry(profile: $0, own: false) } + entries.filter(\.own)
        }
        return true
    }

    /// `refresh` for a caller with nobody to tell: a failure leaves the list as it was.
    public func refreshQuietly() async { _ = try? await refresh() }
}
