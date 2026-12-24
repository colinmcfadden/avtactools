import Observation

/// Whether this device draws each threat's range rings and terrain mask (Android's `ThreatDisplay`, the owner's request of 2026-11-22).
/// **Both are on unless the person turned them off**, so a threat new to this device shows its rings and, once worked out, its mask.
///
/// The person's own, as whether a threat is hidden is: never saved with a threat or synced. It only takes away: a radar whose own settings
/// show no ring or mask still shows none. Ids only, which name no place, the newest `max` of each kept.
@MainActor
@Observable
public final class ThreatDisplay {
    public private(set) var ringsOff: [String]
    public private(set) var masksOff: [String]
    @ObservationIgnored private let rings: IdListStore
    @ObservationIgnored private let masks: IdListStore
    @ObservationIgnored var changed: () -> Void = {}

    public static let max = 500

    public init(rings: IdListStore = InMemoryIdListStore(), masks: IdListStore = InMemoryIdListStore()) {
        self.rings = rings
        self.masks = masks
        ringsOff = Array(rings.load().suffix(Self.max))
        masksOff = Array(masks.load().suffix(Self.max))
    }

    public func ringsOn(_ id: String) -> Bool { !ringsOff.contains(id) }
    public func maskOn(_ id: String) -> Bool { !masksOff.contains(id) }

    public func setRings(_ id: String, _ on: Bool) {
        ringsOff = Self.toggled(ringsOff, id, on)
        rings.save(ringsOff)
    }

    public func setMask(_ id: String, _ on: Bool) {
        masksOff = Self.toggled(masksOff, id, on)
        masks.save(masksOff)
        changed()
    }

    private static func toggled(_ off: [String], _ id: String, _ on: Bool) -> [String] {
        let rest = off.filter { $0 != id }
        return on ? rest : Array((rest + [id]).suffix(max))
    }
}
