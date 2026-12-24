import CoreJS
import CoreModel
import CoreNetwork
import Foundation
import Observation

/// The server, as the terrain mask and the threats file need it.
public protocol ThreatApi: Sendable {
    func threatMask(at: LatLon, radars: JSONTree) async throws -> ThreatMaskDto
    func threatsKmz(_ body: JSONTree) async throws -> Data
}

extension ApiClient: ThreatApi {
    public func threatMask(at: LatLon, radars: JSONTree) async throws -> ThreatMaskDto {
        try await threatMask(at: LatLonPoint(at.lat, at.lon), radars: radars)
    }
}

/// One radar's mask, as a picture to lay over the map.
public struct ThreatMaskImage: Equatable, Sendable {
    public var type: Int
    public var dataUri: String
}

/// What a threat's radars could see over the terrain, and what it was worked out for: a threat moved since, or whose radars were changed, is
/// not what this shows.
public struct ThreatMask: Equatable, Sendable {
    public var south: Double
    public var west: Double
    public var north: Double
    public var east: Double
    public var images: [ThreatMaskImage]

    /// A saved mask (`{bounds, radars, for}`) as one to draw, or nil for one that cannot be read.
    static func read(_ saved: JSONObject) -> ThreatMask? {
        guard let rows = saved["bounds"]?.arrayValue, let radars = saved["radars"]?.arrayValue else { return nil }
        func at(_ row: Int, _ column: Int) -> Double? {
            guard case .number(let n)? = rows[safe: row]?.arrayValue?[safe: column], n.value.isFinite else { return nil }
            return n.value
        }
        guard let south = at(0, 0), let west = at(0, 1), let north = at(1, 0), let east = at(1, 1) else { return nil }
        var images: [ThreatMaskImage] = []
        for radar in radars {
            guard let radar = radar.objectValue, case .number(let type)? = radar["type"], let png = radar["png"]?.stringValue,
                type.value.isFinite, abs(type.value) < 1000
            else { return nil }
            images.append(ThreatMaskImage(type: Int(type.value), dataUri: png))
        }
        return ThreatMask(south: south, west: west, north: north, east: east, images: images)
    }

    /// A mask as the web keeps it, `for` being what it was worked out for.
    static func saved(_ answer: ThreatMaskDto, for threat: Threat) -> JSONObject {
        JSONObject([
            ("bounds", .array(answer.bounds.map { .array($0.map { JSONTree.number($0) }) })),
            ("radars", .array(answer.radars.map { .object(["type": .number(Double($0.type)), "png": .string($0.png)]) })),
            ("for", .object(ThreatSets.subjectOf(threat))),
        ])
    }
}

/// Where a threat's mask is.
public enum MaskState: Equatable, Sendable {
    /// None, and none asked for.
    case none
    case working
    case ready(ThreatMask)
    /// Worked out for the threat as it was: kept, not drawn, until a new one comes.
    case outOfDate
    /// It could not be had, in the app's words (a server's own text is never shown).
    case failed(String)
    /// Turned off on this device.
    case off
}

/// The terrain masks of the threats: what each threat's radars can see, worked out by the server. **Each shown threat's mask is asked for by
/// itself** while `automatic` is on (the owner's request of 2026-11-22, as the web works them out as a set opens): one at a time, once the
/// threats have been still a moment, for a threat that wants one, has none that is still its own, and whose mask this device has not been
/// told to leave off. What goes up is the threat's place and its radars, nothing else about it, and the server keeps nothing. One that could
/// not be had is not asked for again by itself until the threat changes. The answer is kept with its threat in its set, so it comes back
/// when the set is opened; for an account that cannot save threats it is held in memory only.
@MainActor
@Observable
public final class ThreatMasks {
    private let api: ThreatApi
    private let store: ThreatStore
    private let display: ThreatDisplay
    private var working: Set<String> = []
    private var failures: [String: (message: String, threat: Threat)] = [:]

    /// Whether masks are asked for by themselves: while the signed-in account has threats.
    @ObservationIgnored public var automatic = false { didSet { if automatic != oldValue { changed() } } }
    @ObservationIgnored private var read: [String: (raw: JSONObject, mask: ThreatMask?)] = [:]
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var still: [String: Threat] = [:]
    @ObservationIgnored private var running = false
    @ObservationIgnored private let wait: @Sendable (Duration) async throws -> Void

    public nonisolated static let nothingToShow =
        "None of this threat's radars shows a mask. Turn on a radar's mask and an altitude band in its settings."
    public nonisolated static let couldNot = "The mask could not be worked out."
    /// How long the threats are still before their masks are asked for by themselves.
    public nonisolated static let autoPause = Duration.seconds(1)

    public init(
        api: ThreatApi, store: ThreatStore, display: ThreatDisplay,
        wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.api = api
        self.store = store
        self.display = display
        self.wait = wait
        store.changed = { [weak self] in self?.changed() }
        display.changed = { [weak self] in self?.changed() }
    }

    public static func wantsMask(_ threat: Threat) -> Bool {
        threat.radars.contains { $0.showMask && $0.bands.contains(where: \.viewable) }
    }

    /// Where the mask of the threat `id` is.
    public func state(_ id: String) -> MaskState {
        guard let entry = store.entry(id) else { return .none }
        if !display.maskOn(id) { return .off }
        if working.contains(id) { return .working }
        if let failed = failures[id] { return .failed(failed.message) }
        guard let raw = store.masks[id] else { return .none }
        return mask(id, raw, entry.threat).map(MaskState.ready) ?? .outOfDate
    }

    /// The masks to draw, by the threat's id: of shown threats, still their own, and not turned off on this device.
    public var drawn: [String: ThreatMask] {
        var out: [String: ThreatMask] = [:]
        for set in store.held {
            for t in set.document.threats where t.entry.visible && display.maskOn(t.entry.id) && failures[t.entry.id] == nil {
                if let raw = t.mask, let mask = mask(t.entry.id, raw, t.entry.threat) { out[t.entry.id] = mask }
            }
        }
        return out
    }

    private func mask(_ id: String, _ raw: JSONObject, _ threat: Threat) -> ThreatMask? {
        guard ThreatSets.maskFits(threat, raw) else { return nil }
        if let kept = read[id], kept.raw === raw { return kept.mask }
        let mask = ThreatMask.read(raw)
        read[id] = (raw, mask)
        return mask
    }

    /// The threats, their masks or what this device leaves off changed: a threat that is gone takes what was said of its mask with it, and the
    /// masks wanted are asked for once the threats have been still.
    private func changed() {
        let present = Set(store.entries.map(\.id))
        if failures.contains(where: { !present.contains($0.key) }) { failures = failures.filter { present.contains($0.key) } }
        read = read.filter { present.contains($0.key) }
        pause?.cancel()
        guard automatic else { return }
        let wait = wait
        pause = Task { [weak self] in
            do { try await wait(Self.autoPause) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.still = Dictionary(self.store.entries.map { ($0.id, $0.threat) }, uniquingKeysWith: { a, _ in a })
            Task { await self.run() }
        }
    }

    /// One at a time: the next is worked out only once the last has answered, from the threats as they are then.
    private func run() async {
        if running { return }
        running = true
        defer { running = false }
        while automatic, let next = nextWanted() { await request(next) }
    }

    private func nextWanted() -> String? {
        for set in store.held {
            for t in set.document.threats {
                let id = t.entry.id
                let threat = t.entry.threat
                guard t.entry.visible, display.maskOn(id), Self.wantsMask(threat), threat.lat.isFinite, threat.lon.isFinite,
                    still[id] == threat, !working.contains(id), failures[id]?.threat != threat
                else { continue }
                if t.mask == nil || !ThreatSets.maskFits(threat, t.mask) { return id }
            }
        }
        return nil
    }

    /// Asks the server what the threat `id`'s radars can see. A threat with no radar that shows a mask is told so without asking: there is
    /// nothing to ask for.
    public func request(_ id: String) async {
        guard let threat = store.entry(id)?.threat, !working.contains(id) else { return }
        guard Self.wantsMask(threat) else {
            failures[id] = (Self.nothingToShow, threat)
            return
        }
        working.insert(id)
        var message: String?
        var saved: JSONObject?
        do {
            let subject = ThreatSets.subjectOf(threat)
            let answer = try await api.threatMask(at: LatLon(lat: threat.lat, lon: threat.lon), radars: subject["radars"] ?? .array([]))
            if answer.bounds.count >= 2, answer.bounds[0].count >= 2, answer.bounds[1].count >= 2 {
                saved = ThreatMask.saved(answer, for: threat)
            } else {
                message = Self.couldNot
            }
        } catch let error as ApiError {
            // The server's own words are not shown: a failure inside it can be a Python exception's text.
            message =
                if case .network = error.kind {
                    "There is no connection to the server, so the mask could not be worked out."
                } else if error.status == 502 { "There is no terrain data for this area." } else { Self.couldNot }
        } catch {
            message = Self.couldNot
        }
        working.remove(id)
        // A threat taken away while the server worked has no mask to keep.
        guard store.entry(id) != nil else { return }
        failures[id] = message.map { ($0, threat) }
        if let saved { store.setMask(id, saved) }
    }

    /// Shows a threat's mask on this device, and asks for it when there is none that is still the threat's (or again, after a failure or when
    /// a new one is wanted).
    public func show(_ id: String) {
        let wasOff = !display.maskOn(id)
        display.setMask(id, true)
        if wasOff, case .ready = state(id) { return }
        failures[id] = nil
        Task { await request(id) }
    }

    public func hide(_ id: String) { display.setMask(id, false) }
}
