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
        /// Each analysed LZ/PZ's card, a PDF on its waypoint.
        public var cards = true

        public init() {}

        public init(from decoder: any Decoder) throws {
            // Choices kept by a version from before one of them was offered keep the rest.
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pack = try c.decodeIfPresent(ContentPack.Choices.self, forKey: .pack) ?? pack
            threats = try c.decodeIfPresent(Bool.self, forKey: .threats) ?? true
            cards = try c.decodeIfPresent(Bool.self, forKey: .cards) ?? true
        }
    }

    public var choices: Choices { didSet { save() } }
    public private(set) var contents = ContentPack.Contents(routes: 0, routePoints: 0, lzs: 0, lines: 0, points: 0)
    public private(set) var building = false
    public var error: String?
    /// What the last pack made had to leave out, in words (the grid over too large an area, a threat file the server would not draw).
    public private(set) var leftOut: String?

    /// How many LZ/PZs open have a card: the analysed ones.
    public private(set) var cardCount = 0
    /// What is being done, while a pack is built.
    public private(set) var doing: String?
    /// Draws an LZ/PZ's card as a PDF (the app's, since it draws the map); without one no card is offered.
    @ObservationIgnored public var drawCard: (@MainActor (Diagram, LzCardForm) async throws -> Data)?

    /// The pause before a card's map is asked for again; none in a test.
    @ObservationIgnored public var retryAfter = Duration.seconds(1)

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

    /// The LZ/PZs open, in their order: a document's place here is the `lz` of its attachment.
    private func diagrams() async -> [Diagram] {
        var out: [Diagram] = []
        for id in lz.open.ids {
            if let d = lz.session.active?.id == id ? lz.session.active : try? await lz.repository.open(id) { out.append(d) }
        }
        return out
    }

    private static func hasCard(_ d: Diagram) -> Bool { d.status == .analyzed && d.target != nil }

    /// The documents that go on the mission's waypoints: each analysed LZ/PZ's card. One that cannot be drawn is left out and named. A map
    /// service that refuses at once is asked again (USGS's answers an odd 502 under load); one that does not answer ends them all, rather
    /// than each card waiting for its map in turn. (The brief's PDF joins this list when iOS has briefs.)
    private func attachments(_ skipped: inout [String]) async -> [ContentPack.Attachment] {
        guard choices.cards, choices.pack.lzs, let drawCard else { return [] }
        var out: [ContentPack.Attachment] = []
        var silent = false
        for (i, diagram) in await diagrams().enumerated() where Self.hasCard(diagram) {
            let form = LzCardForm(lz.flown(diagram), named: !LzNames.isMadeUp(diagram.name))
            var page: Data?
            for attempt in 0..<3 where page == nil && !silent {
                doing = "Drawing \(diagram.name)'s card…"
                if attempt > 0 { try? await Task.sleep(for: retryAfter * attempt) }
                let begun = ContinuousClock.now
                page = try? await drawCard(diagram, form)
                silent = page == nil && ContinuousClock.now - begun > .seconds(30)
            }
            if let page {
                out.append(ContentPack.Attachment(lz: i, title: "\(form.label) card", bytes: page))
            } else {
                skipped.append("\(diagram.name)'s card: its map could not be drawn")
            }
        }
        return out
    }

    /// The mission in the web's shape (`contentPack.js`), from what is open now.
    public func mission(name: String) async -> JSONTree {
        let lzs = await diagrams().map { JSONTree.object(DiagramJson.encode(DiagramNormalizer.serialize($0))) }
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
        cardCount = drawCard == nil ? 0 : await diagrams().filter(Self.hasCard).count
    }

    /// The next version of the pack of this name, so a pack sent again is newer.
    public func nextVersion(_ name: String) -> Int { max(1, defaults.integer(forKey: Self.versionKey(name)) + 1) }

    /// Builds the pack under `name`, the zip to share; nil, with the reason in `error`, when it cannot be made.
    public func send(name typed: String, now: Date = Date()) async -> ExportFile? {
        guard !building else { return nil }
        let name = Js.trim(typed).isEmpty ? "MISSION" : Js.trim(typed)
        building = true
        defer { (building, doing) = (false, nil) }
        error = nil
        leftOut = nil
        let mission = await mission(name: name)
        var threatsKml: String?
        if choices.threats, let threats, threatCount > 0 {
            doing = "Asking the server to draw the threats…"
            guard let file = await threats.kmz(nil, format: .kml) else {
                error = threats.error ?? "The threats could not be made into a layer. Try again, or send without them."
                threats.error = nil
                return nil
            }
            threatsKml = String(decoding: file.bytes, as: UTF8.self)
        }
        var skipped: [String] = []
        let documents = await attachments(&skipped)
        let version = nextVersion(name)
        // A grid needs somewhere to be drawn: with nothing placed it is not asked for, rather than said to be too large.
        let placed = ContentPack.contents(mission)
        var chosen = choices.pack
        chosen.grid = chosen.grid && placed.routes + placed.lzs + placed.points > 0
        let pack = ContentPack.files(mission, choices: chosen, threatsKml: threatsKml, attachments: documents, version: version, now: now)
        skipped = pack.skipped + skipped
        if pack.files.count <= 1 {
            error = "There is nothing to send: choose what goes."
            return nil
        }
        guard let zip = ContentPack.zip(pack, now: now) else {
            error = "The content pack could not be written."
            return nil
        }
        defaults.set(version, forKey: Self.versionKey(name))
        leftOut = skipped.isEmpty ? nil : "Left out of the pack: \(skipped.joined(separator: "; "))."
        return ExportFile(fileName: "\(pack.root).zip", bytes: zip)
    }
}
