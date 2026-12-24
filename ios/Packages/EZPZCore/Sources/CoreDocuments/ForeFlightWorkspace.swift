import CoreFormats
import CoreJS
import CoreModel
import ForeFlight
import Foundation
import Observation

/// Send to ForeFlight (docs/IOS_PLAN.md §3.3 and §3.6): the open mission as one ForeFlight content pack, built on the device from the
/// documents as the person sees them (unsaved edits included), as the web's `ForeFlightPackDialog` builds it. The threats go to the
/// server only when they are ticked, to have their masks traced into KML; nothing else leaves the device but what the person shares.
///
/// The mission is this session's: the LZ/PZs open, the route sets open, the control measures open and the local points shown. The
/// choices and each pack's version are kept on this device.
@MainActor
@Observable
public final class ForeFlightWorkspace {
    /// What can be sent: the content pack's choices, and the threats, which the server traces.
    public struct Choices: Equatable, Sendable, Codable {
        public var pack = ContentPack.Choices(routes: true, lzs: true, measures: true, grid: false, points: true)
        public var threats = true

        public init() {}
    }

    public var choices: Choices { didSet { save() } }
    public private(set) var contents = ContentPack.Contents(routes: 0, routePoints: 0, lzs: 0, lines: 0, points: 0)
    public private(set) var building = false
    public var error: String?
    /// What the last pack made had to leave out, in words (the grid over too large an area, a threat file the server would not draw).
    public private(set) var leftOut: String?

    @ObservationIgnored let lz: LzWorkspace
    @ObservationIgnored let routes: RouteWorkspace
    @ObservationIgnored let measures: MeasuresWorkspace
    @ObservationIgnored let points: PointsWorkspace
    @ObservationIgnored let threats: ThreatsWorkspace?
    @ObservationIgnored let defaults: UserDefaults

    static let choicesKey = "ezpz.foreflightPack"
    static func versionKey(_ name: String) -> String { "ezpz.foreflightPack.version.\(name)" }

    public init(
        lz: LzWorkspace, routes: RouteWorkspace, measures: MeasuresWorkspace, points: PointsWorkspace, threats: ThreatsWorkspace?,
        defaults: UserDefaults = .standard
    ) {
        self.lz = lz
        self.routes = routes
        self.measures = measures
        self.points = points
        self.threats = threats
        self.defaults = defaults
        choices =
            defaults.data(forKey: Self.choicesKey).flatMap { try? JSONDecoder().decode(Choices.self, from: $0) } ?? Choices()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(choices) { defaults.set(data, forKey: Self.choicesKey) }
    }

    /// How many threats are open, for the sheet; none for an account without threats.
    public var threatCount: Int { threats.map { $0.offered ? ThreatSend.count($0.groups()) : 0 } ?? 0 }

    /// The name the pack is offered: the open LZ/PZ's, else the open set of routes', else MISSION.
    public var defaultName: String {
        let lzName = Js.trim(lz.session.active?.name ?? "")
        if !lzName.isEmpty && !LzNames.isMadeUp(lzName) { return lzName }
        let setName = Js.trim(routes.session.active?.name ?? "")
        if !setName.isEmpty && !RouteSetNames.isMadeUp(setName) { return setName }
        return "MISSION"
    }

    // MARK: The mission

    /// The mission in the web's shape (`contentPack.js`), from what is open now.
    public func mission(name: String) async -> JSONTree {
        var lzs: [JSONTree] = []
        for id in lz.open.ids {
            let diagram = lz.session.active?.id == id ? lz.session.active : try? await lz.repository.open(id)
            if let diagram { lzs.append(.object(DiagramJson.encode(DiagramNormalizer.serialize(diagram)))) }
        }
        var sets: [JSONTree] = []
        for id in routes.open.ids {
            let set = routes.session.active?.id == id ? routes.session.active : try? await routes.repository.read(id)
            if let set { sets.append(.object(RouteSets.serialize(set).setting("name", .string(set.name)))) }
        }
        for open in measures.sets where !sets.contains(where: { $0["id"]?.stringValue == open.id }) {
            sets.append(.object(RouteSets.serialize(open.set).setting("name", .string(open.name))))
        }
        let pointSets: [JSONTree] = points.sets.filter(\.shown).map {
            .object(JSONObject([("name", .string($0.set.name)), ("points", PointSets.serialize($0.set)["points"] ?? .array([]))]))
        }
        let rotors = JSONObject(lz.aircraft.profiles.map { ($0.slug, JSONTree.number($0.rotorDiameterM)) })
        return .object(
            JSONObject([
                ("name", .string(name)), ("lzs", .array(lzs)), ("rotors", .object(rotors)), ("routeSets", .array(sets)),
                ("pointSets", .array(pointSets)), ("grid", .null),
            ]))
    }

    /// Counts what each choice carries, for the sheet.
    public func refresh() async {
        contents = ContentPack.contents(await mission(name: defaultName))
    }

    /// The next version of the pack of this name, so a pack sent again is newer.
    public func nextVersion(_ name: String) -> Int { max(1, defaults.integer(forKey: Self.versionKey(name)) + 1) }

    /// Builds the pack under `name`, the zip to share; nil, with the reason in `error`, when it cannot be made.
    public func send(name typed: String, now: Date = Date()) async -> ExportFile? {
        guard !building else { return nil }
        let name = Js.trim(typed).isEmpty ? "MISSION" : Js.trim(typed)
        building = true
        defer { building = false }
        error = nil
        leftOut = nil
        let mission = await mission(name: name)
        var threatsKml: String?
        if choices.threats, let threats, threatCount > 0 {
            guard let file = await threats.kmz(nil, format: .kml) else {
                error = threats.error ?? "The threats could not be made into a layer. Try again, or send without them."
                threats.error = nil
                return nil
            }
            threatsKml = String(decoding: file.bytes, as: UTF8.self)
        }
        let version = nextVersion(name)
        // A grid needs somewhere to be drawn: with nothing placed it is not asked for, rather than said to be too large.
        let placed = ContentPack.contents(mission)
        var chosen = choices.pack
        chosen.grid = chosen.grid && placed.routes + placed.lzs + placed.points > 0
        let pack = ContentPack.files(mission, choices: chosen, threatsKml: threatsKml, version: version, now: now)
        if pack.files.count <= 1 {
            error = "There is nothing to send: choose what goes."
            return nil
        }
        guard let zip = ContentPack.zip(pack, now: now) else {
            error = "The content pack could not be written."
            return nil
        }
        defaults.set(version, forKey: Self.versionKey(name))
        leftOut = pack.skipped.isEmpty ? nil : "Left out of the pack: \(pack.skipped.joined(separator: "; "))."
        return ExportFile(fileName: "\(pack.root).zip", bytes: zip)
    }
}
