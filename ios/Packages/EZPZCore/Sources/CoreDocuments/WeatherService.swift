import CoreJS
import CoreModel
import CoreNetwork
import Foundation
import Observation

/// The one server call weather makes.
public protocol WeatherApi: Sendable {
    func weather(at: LatLon) async throws -> WeatherReportDto
}

extension ApiClient: WeatherApi {
    public func weather(at: LatLon) async throws -> WeatherReportDto { try await weather(at: LatLonPoint(at.lat, at.lon)) }
}

/// Where the last weather for each diagram is kept between launches: a device with no signal shows what it has, with its age.
public protocol WeatherCache: Sendable {
    func load() -> [String: WeatherSnapshot]
    func save(_ snapshots: [String: WeatherSnapshot])
}

public final class InMemoryWeatherCache: WeatherCache, @unchecked Sendable {
    public var kept: [String: WeatherSnapshot]
    public init(_ kept: [String: WeatherSnapshot] = [:]) { self.kept = kept }
    public func load() -> [String: WeatherSnapshot] { kept }
    public func save(_ snapshots: [String: WeatherSnapshot]) { kept = snapshots }
}

/// What is known of the weather at a diagram's target: the last answer (which may be old), whether one is being fetched, and why the
/// last try failed, in words. A failed try never takes away what was known.
public struct WeatherState: Equatable, Sendable {
    public var snapshot: WeatherSnapshot?
    public var fetching = false
    public var failure: String?
    public init(snapshot: WeatherSnapshot? = nil, fetching: Bool = false, failure: String? = nil) {
        self.snapshot = snapshot
        self.fetching = fetching
        self.failure = failure
    }
}

/// The weather at each diagram's target (Android's `WeatherService`). Fetched data: not part of the diagram, not synced; the last
/// answer for each is kept with the time it was fetched, so a crew with no signal sees the old report with its age.
@MainActor
@Observable
public final class WeatherService {
    /// A report older than this is fetched again when a diagram is opened.
    public static let refetchAfterMs: Int64 = 30 * 60_000
    /// After a failure, opening the diagram again does not try again for this long.
    public static let retryAfterMs: Int64 = 60_000
    /// A target that has moved this far is another place.
    public static let movedMetres = 1_000.0
    public static let maxKept = 40

    public private(set) var states: [String: WeatherState]

    @ObservationIgnored private let api: any WeatherApi
    @ObservationIgnored private let cache: any WeatherCache
    @ObservationIgnored private let clock: @Sendable () -> Int64
    @ObservationIgnored private var failedAt: [String: Int64] = [:]
    @ObservationIgnored private var generation = 0

    public init(
        api: any WeatherApi, cache: any WeatherCache,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.api = api
        self.cache = cache
        self.clock = clock
        states = cache.load().mapValues { WeatherState(snapshot: $0) }
    }

    public func state(of diagramId: String) -> WeatherState { states[diagramId] ?? WeatherState() }

    /// Fetches now unless one is already running for this diagram.
    public func refresh(_ diagramId: String, at: LatLon) {
        var state = state(of: diagramId)
        if state.fetching { return }
        state.fetching = true
        state.failure = nil
        states[diagramId] = state
        let generation = self.generation
        Task { await fetch(diagramId, at, generation) }
    }

    /// Fetches only if what is held is missing, old, for somewhere else, and has not just failed.
    public func ensureFresh(_ diagramId: String, at: LatLon) {
        let state = state(of: diagramId)
        if state.fetching { return }
        let now = clock()
        if let failed = failedAt[diagramId], (0..<Self.retryAfterMs).contains(now - failed) { return }
        let current =
            state.snapshot.map { now - $0.fetchedAtMillis <= Self.refetchAfterMs && Self.metres($0.at, at) <= Self.movedMetres } ?? false
        if !current { refresh(diagramId, at: at) }
    }

    /// Forgets everything, as at sign-out: where a landing zone is does not stay on a device for the next person.
    public func clear() {
        generation += 1
        failedAt = [:]
        states = [:]
        cache.save([:])
    }

    private func fetch(_ diagramId: String, _ at: LatLon, _ generation: Int) async {
        do {
            let report = try await api.weather(at: at)
            guard generation == self.generation else { return }
            failedAt[diagramId] = nil
            states[diagramId] = WeatherState(snapshot: WeatherMapping.snapshot(report, at: at, now: clock()))
            persist()
        } catch {
            guard generation == self.generation else { return }
            failedAt[diagramId] = clock()
            var state = state(of: diagramId)
            state.fetching = false
            state.failure = (error is CancellationError) ? nil : Self.reason(error)
            states[diagramId] = state
        }
    }

    private func persist() {
        // The newest few only: a device that has planned a hundred landing zones does not keep a hundred reports.
        let kept = states.compactMap { id, s in s.snapshot.map { (id, $0) } }.sorted { $0.1.fetchedAtMillis > $1.1.fetchedAtMillis }
            .prefix(Self.maxKept)
        cache.save(Dictionary(uniqueKeysWithValues: kept.map { ($0.0, $0.1) }))
    }

    static func reason(_ error: any Error) -> String {
        guard let e = error as? ApiError else { return "The weather could not be updated. Try again in a moment." }
        switch e.kind {
        case .network: return "No connection, so the weather could not be updated."
        case .sessionEnded: return "Sign in again to update the weather."
        case .rateLimited: return "Too many requests. Wait a moment and try again."
        default: return "The weather service could not answer. Try again in a moment."
        }
    }

    static func metres(_ a: LatLon, _ b: LatLon) -> Double {
        let r = 6_378_137.0
        let north = (b.lat - a.lat) * .pi / 180 * r
        let east = (b.lon - a.lon) * .pi / 180 * r * cos((a.lat + b.lat) / 2 * .pi / 180)
        return (north * north + east * east).squareRoot()
    }
}

/// Reading what `/api/weather` says (Android's `WeatherMapping`). The services behind it pass on what they are given, so every field
/// can be a number, text or missing: a number that is not one is none (never zero), and an answer not understood is "nothing known".
public enum WeatherMapping {
    /// The `station_id` the server uses when no station answered.
    static let noStation = "TIMEOUT"
    /// What the server says when the FAA search found nothing.
    static let clearKey = "Clear"

    public static func snapshot(_ report: WeatherReportDto, at: LatLon, now: Int64) -> WeatherSnapshot {
        WeatherSnapshot(at: at, fetchedAtMillis: now, observation: observation(report), notams: notams(report.notams))
    }

    static func observation(_ r: WeatherReportDto) -> WeatherObservation? {
        if r.stationId == noStation { return nil }
        let variable = r.windDir?.stringValue.map { $0.caseInsensitiveCompare("VRB") == .orderedSame } ?? false
        return WeatherObservation(
            stationId: r.stationId.isBlank ? "UNKNOWN" : r.stationId,
            stationName: r.name.isBlank ? r.stationId : r.name,
            distanceMiles: number(r.distanceMiles) ?? 0,
            windFromDegrees: number(r.windDir).map { Int(($0 + 0.5).rounded(.down)) },
            windVariable: variable,
            windSpeedKt: number(r.windSpeedKts),
            windGustKt: number(r.windGustKts),
            tempC: number(r.tempC),
            dewpointC: number(r.dewpC),
            altimeterInHg: number(r.pressure),  // `--` when there is none: text, so none
            visibility: visibility(r.visSm),
            flightCategory: r.flightCategory.flatMap { $0.isBlank ? nil : $0 },
            rawReport: r.rawMetar.flatMap { $0.isBlank ? nil : $0 })
    }

    static func visibility(_ v: JSONTree?) -> String? {
        switch v {
        case .string(let s)?:
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case .number(let n)?:
            guard n.value.isFinite else { return nil }
            let d = n.value
            return d == d.rounded(.down) && abs(d) < 1e9 ? String(Int64(d)) : JsNumber.toText(d)
        default: return nil
        }
    }

    /// An object of lists of text by what they are about; `{"Clear": [...]}` when there are none; or a sentence when the search could
    /// not be done, which is `unavailable`, not "there are none": the crew must be told which.
    static func notams(_ value: JSONTree?) -> Notams {
        guard case .object(let obj)? = value else { return .unavailable }
        let groups: [NotamGroup] = obj.entries.compactMap { title, texts in
            if title == clearKey { return nil }
            let list = (texts.arrayValue ?? JSONArray()).compactMap { t -> String? in
                guard let s = t.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
                return s
            }
            return list.isEmpty ? nil : NotamGroup(title: title, texts: list)
        }
        return groups.isEmpty ? .clear : .listed(groups)
    }

    static func number(_ v: JSONTree?) -> Double? {
        if case .number(let n)? = v, n.value.isFinite { return n.value }
        return nil
    }
}

extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
