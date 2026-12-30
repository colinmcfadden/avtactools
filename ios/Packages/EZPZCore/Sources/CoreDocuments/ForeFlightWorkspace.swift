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
/// The mission is this session's: the LZ/PZs open, the route sets open, the control measures open and the local points shown. While a
/// mission pack is open it is the pack's: every LZ/PZ, route set and set of points in it, never the person's own, which are set aside. The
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
    /// A document that can go with the mission: the open pack's, else the Library's.
    public struct DocumentChoice: Identifiable, Equatable, Sendable {
        public var id: DocumentKey
        public var name: String
        public var detail: String

        public init(id: DocumentKey, name: String, detail: String) {
            self.id = id
            self.name = name
            self.detail = detail
        }
    }
    /// The documents there are to send, the ones ticked, and the LZ/PZ whose waypoint they go on (nil: the first). Ticked each time and
    /// never remembered, since what a paper says is not for every pack.
    @ObservationIgnored public var documents: () -> [DocumentChoice] = { [] }
    @ObservationIgnored public var documentPdf: (DocumentKey) async throws -> Data = { _ in throw CocoaError(.fileNoSuchFile) }
    public var ticked: Set<DocumentKey> = []
    public var documentsOn: String?
    /// The LZ/PZs open that have a waypoint to hang a document on, in order.
    public private(set) var places: [(id: String, name: String)] = []
    /// The open mission pack, its items as the person sees them; nil outside one.
    public struct OpenMission {
        public struct Item {
            let id: String
            let kind: String
            let name: String
            let data: JSONTree

            public init(id: String, kind: String, name: String, data: JSONTree) {
                (self.id, self.kind, self.name, self.data) = (id, kind, name, data)
            }
        }
        let name: String
        let items: [Item]

        public init(name: String, items: [Item]) { (self.name, self.items) = (name, items) }

        func data(_ kind: String) -> [JSONTree] {
            items.filter { $0.kind == kind }.compactMap { $0.data.objectValue?.setting("name", .string($0.name)) }.map(JSONTree.object)
        }
    }
    @ObservationIgnored public var openPack: () -> OpenMission? = { nil }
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

    /// The name the pack is offered: the open mission pack's, else the open LZ/PZ's, else the open set of routes', else MISSION.
    public var defaultName: String {
        if let pack = openPack() { return pack.name }
        let lzName = Js.trim(lz.session.active?.name ?? "")
        if !lzName.isEmpty && !LzNames.isMadeUp(lzName) { return lzName }
        let setName = Js.trim(routes.session.active?.name ?? "")
        if !setName.isEmpty && !RouteSetNames.isMadeUp(setName) { return setName }
        return "MISSION"
    }

    // MARK: The mission

    /// The LZ/PZs open, in their order: a document's place here is the `lz` of its attachment.
    private func diagrams() async -> [Diagram] {
        if let pack = openPack() {
            return pack.items.filter { $0.kind == "lz" }.map {
                DiagramNormalizer.normalize($0.data, options: .init(id: $0.id, name: $0.name, dirty: false))
            }
        }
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
        guard choices.pack.lzs else { return [] }
        return await cards(&skipped) + papers(&skipped)
    }

    private func cards(_ skipped: inout [String]) async -> [ContentPack.Attachment] {
        guard choices.cards, let drawCard else { return [] }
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

    /// The documents ticked, on the waypoint of the LZ/PZ chosen. One that could not be had is left out and named.
    private func papers(_ skipped: inout [String]) async -> [ContentPack.Attachment] {
        let chosen = documents().filter { ticked.contains($0.id) }
        let targets = await diagrams().enumerated().filter { $1.target != nil }
        guard !chosen.isEmpty, let on = targets.first(where: { $1.id == documentsOn }) ?? targets.first else { return [] }
        var out: [ContentPack.Attachment] = []
        for document in chosen {
            doing = "Fetching \(document.name)…"
            if let bytes = try? await documentPdf(document.id) {
                out.append(ContentPack.Attachment(lz: on.offset, title: document.name, bytes: bytes))
            } else {
                skipped.append("\(document.name): it is not on this device and could not be fetched")
            }
        }
        return out
    }

    /// The mission in the web's shape (`contentPack.js`), from what is open now.
    public func mission(name: String) async -> JSONTree {
        let lzs = await diagrams().map { JSONTree.object(DiagramJson.encode(DiagramNormalizer.serialize($0))) }
        let pack = openPack()
        var sets: [JSONTree] = pack?.data("route") ?? []
        for id in pack == nil ? routes.open.ids : [] {
            let set = routes.session.active?.id == id ? routes.session.active : try? await routes.repository.read(id)
            if let set { sets.append(.object(RouteSets.serialize(set).setting("name", .string(set.name)))) }
        }
        for open in pack == nil ? measures.sets : [] where !sets.contains(where: { $0["id"]?.stringValue == open.id }) {
            sets.append(.object(RouteSets.serialize(open.set).setting("name", .string(open.name))))
        }
        let pointSets: [JSONTree] =
            pack?.data("pointset")
            ?? points.sets.filter(\.shown).map {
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
        let open = await diagrams()
        cardCount = drawCard == nil ? 0 : open.filter(Self.hasCard).count
        places = open.filter { $0.target != nil }.map { ($0.id, $0.name) }
        ticked.formIntersection(documents().map(\.id))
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
