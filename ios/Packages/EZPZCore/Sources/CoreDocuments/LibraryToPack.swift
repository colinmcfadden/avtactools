import CoreJS
import CoreMissionPacks
import CoreModel
import CoreNetwork
import CoreSync
import Foundation

/// What an upload of the Library's waiting changes came to: whether it ran at all (signed in as them, their plans on the device, the app
/// not too old), and what the engine reported.
public struct Uploaded: Sendable {
    public var ran: Bool
    public var report: SyncReport

    public init(ran: Bool, report: SyncReport = SyncReport()) {
        self.ran = ran
        self.report = report
    }
}

/// What a copy into a pack came to.
public enum CopyIn: Equatable, Sendable {
    /// In the pack under this name; `again` when the server had made it already (asked again after an answer that was lost).
    case copied(name: String, again: Bool)
    /// It is no longer in the Library.
    case gone
    /// Its last change has not reached the server, so the server cannot copy it: why the upload stopped, or none when it ran and this
    /// record still did not go, or when none could run.
    case notUploaded(why: StopReason?, ran: Bool)
    /// It is open, and its last change could not be written.
    case unsaved
    /// Another device changed it too: the record is now that version, and this device's is a copy beside it to settle first.
    case conflicted
    /// The server will not take its last change, so it cannot go in a pack as it is.
    case refused
}

/// What adding a Library route set's routes into one of a pack's route sets came to.
public enum RoutesInto: Equatable, Sendable {
    case added
    /// The Library item holds no route, FLOT or phase line to add.
    case nothingToAdd
    case gone
    case unsaved
    /// The set chosen is no longer in that pack: nothing was added, and choosing again is safe.
    case setGone
    /// The open pack would not take it, for the engine's reason.
    case refused(String)
}

/// Copies one of the person's own Library records into a mission pack, as an item of its own or, for a route set, into one the pack has
/// (Android's `LibraryToPack` and `RoutesIntoPack`; the web's `copyFromLibrary` and `addRoutesInto`).
///
/// The server copies the version it holds, so the record's last change goes first: the open document is written, and a record with changes
/// the server has not had is uploaded and looked at again. One whose change cannot be uploaded is not copied in an older version. The copy
/// is asked for with an item id the caller keeps through every try, so a try after a lost answer finds the first copy rather than making a
/// second. A record seen moving to a new uuid (kept under a new id, or recreated by the upload) is remembered, so a try made again finds it.
@MainActor
public final class LibraryToPack {
    private let records: SyncRepository
    private let engine: PackEngine
    private let api: any PackApi
    private let upload: (_ user: Int) async -> Uploaded
    private let copy:
        (_ pack: String, _ kind: String, _ record: String, _ item: String, _ user: Int) async throws -> (name: String, created: Bool)
    private let lz: LzWorkspace
    private let routes: RouteWorkspace
    private let threats: ThreatStore
    private let workspace: PackWorkspace
    private let newId: () -> String

    private var moved: [String: String] = [:]
    /// The batches made for a set going into another pack's set, kept until the pack has taken them all: tried again after a lost answer,
    /// the same operations are answered from the server's log, so the routes never go in twice.
    private var kept: [String: [[JSONTree]]] = [:]

    public init(
        records: SyncRepository, api: any PackApi, workspace: PackWorkspace, upload: @escaping (_ user: Int) async -> Uploaded,
        copy:
            @escaping (_ pack: String, _ kind: String, _ record: String, _ item: String, _ user: Int) async throws -> (
                name: String, created: Bool
            ), newId: @escaping () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.records = records
        self.api = api
        self.workspace = workspace
        self.upload = upload
        self.copy = copy
        self.newId = newId
        engine = workspace.engine
        lz = workspace.lz
        routes = workspace.routes
        threats = workspace.threats
    }

    /// What can go in a pack, as the server names it: an imported mission cannot.
    public static func word(_ kind: RecordKind) -> String? {
        switch kind {
        case .lz: "lz"
        case .route: "route"
        case .pointSet: "pointset"
        case .threatSet: "threatset"
        case .document: "document"
        case .mission, .aircraft, .brief: nil
        }
    }

    /// The uuid `uuid` is held under now.
    public func currentId(_ uuid: String) -> String {
        var id = uuid
        for _ in 0..<16 {
            guard let next = moved[id] else { return id }
            id = next
        }
        return id
    }

    private func move(_ from: String, _ to: String) { if from != to { moved[from] = to } }

    /// Copies record `uuid` into `pack` as `item`, for account `user`. A refusal from the server is thrown.
    public func copyIn(_ pack: String, _ kind: RecordKind, _ uuid: String, item: String, user: Int) async throws -> CopyIn {
        guard let word = Self.word(kind) else { return .refused }
        switch await ready(kind, uuid, user) {
        case .not(let why): return why
        case .missing: return .gone
        case .up(let id):
            let made = try await copy(pack, word, id, item, user)
            if engine.open.value?.uuid == pack { engine.refresh() }
            return .copied(name: made.name, again: !made.created)
        }
    }

    /// Before a copy is updated from its original: its last change written and on the server (nil), or why not. One this device does not
    /// hold is left to the server, which says what it has of it.
    public func readyOriginal(_ kind: RecordKind, _ uuid: String, user: Int) async -> CopyIn? {
        if case .not(let why) = await ready(kind, uuid, user) { return why }
        return nil
    }

    private enum Ready {
        case up(String)
        case missing
        case not(CopyIn)
    }

    private func ready(_ kind: RecordKind, _ uuid: String, _ user: Int) async -> Ready {
        guard var id = await write(kind, uuid) else { return .not(.unsaved) }
        func record() async -> LocalRecord? { (try? await records.record(kind, id)) ?? nil }
        func isUp(_ r: LocalRecord) -> Bool { r.serverId != nil && !r.dirty && !r.deleted }
        guard let first = await record() else { return .missing }
        if isUp(first) { return .up(id) }
        let result = await upload(user)
        for (from, to) in result.report.recreated { move(from, to) }
        if result.report.conflicts.contains(where: { $0.original == id }) { return .not(.conflicted) }
        id = result.report.recreated[id] ?? id
        guard let now = await record() else { return .missing }
        if isUp(now) { return .up(id) }
        let blocked = result.report.blocked.contains { $0.uuid == id }
        return .not(blocked ? .refused : .notUploaded(why: result.report.stopped, ran: result.ran))
    }

    /// Writes the open document now if it is `uuid`, and says the uuid it is held under afterwards; nil when it could not be written.
    private func write(_ kind: RecordKind, _ uuid: String) async -> String? {
        let asked = currentId(uuid)
        do {
            switch kind {
            case .lz where lz.session.activeId == asked:
                try await lz.session.flush()
                if let id = lz.session.activeId { move(asked, id) }
            case .route where routes.session.activeId == asked:
                try await routes.session.flush()
                if let id = routes.session.activeId { move(asked, id) }
            case .threatSet: await threats.flush()  // a change may be in its pause
            default: break
            }
        } catch { return nil }
        return currentId(asked)
    }

    // MARK: A route set into one the pack has

    /// The route sets of `pack` a Library set can join: the open pack's as the device holds it, another's as the server has it.
    public func setsOf(_ pack: String, user: Int) async throws -> [PackRoutes.RouteSetChoice] {
        PackRoutes.routeSets(of: try await items(pack, user))
    }

    private func openState(_ pack: String, _ user: Int) -> PackState? {
        engine.open.value.flatMap { $0.uuid == pack && $0.session != nil && engine.me.value?.id == user ? $0 : nil }
    }

    private func items(_ pack: String, _ user: Int) async throws -> [PackItemView] {
        if let state = openState(pack, user) { return state.items }
        return (try await api.getPack(pack, asUser: user)["items"]?.arrayValue ?? JSONArray()).compactMap { item in
            guard let uuid = item["uuid"]?.stringValue, let kind = item["kind"]?.stringValue else { return nil }
            return PackItemView(uuid: uuid, kind: kind, name: item["name"]?.stringValue ?? "", data: item["data"] ?? .null)
        }
    }

    /// Adds the routes of Library set `uuid` after the last route of `into`, and its lines to the pack's control measures.
    public func addInto(_ pack: String, _ uuid: String, _ into: PackRoutes.RouteSetChoice, user: Int) async throws -> RoutesInto {
        let key = "\(user)|\(pack)|\(into.uuid)|\(uuid)"
        let here = openState(pack, user) != nil
        if here || kept[key] == nil {
            guard let id = await write(.route, uuid) else { return .unsaved }
            guard let record = try await records.record(.route, id) else { return .gone }
            // Whatever the editors hold of it goes first, so the routes go in after the set's last route as the person sees it.
            if here { try await workspace.flushOpen() }
            let items = try await items(pack, user)
            guard PackRoutes.routeSets(of: items).contains(where: { $0.uuid == into.uuid }) else { return .setGone }
            let me = engine.me.value.flatMap { $0.id == user ? $0.name : nil }
            let ops = PackRoutes.routesIntoSetOps(.object(record.data), record: record.name, into: into, items: items, actor: me) {
                "\($0)-\(newId())"
            }
            if ops.isEmpty { return .nothingToAdd }
            if here { return try await engine.edit(pack, ops).map { .refused($0) } ?? .added }
            let named = ops.map { JSONTree.object($0.setting("client_op_id", .string(newId()))) }
            kept[key] = stride(from: 0, to: named.count, by: PackSessions.maxBatch).map {
                Array(named[$0..<min(named.count, $0 + PackSessions.maxBatch)])
            }
        }
        for ops in kept[key] ?? [] {
            let answer = try await api.sendOps(pack, JSONObject([("ops", .array(JSONArray(ops)))]), asUser: user)
            // Taken, but not applied: the set went from the pack meanwhile. Nothing is sent again.
            if answer["results"]?.arrayValue?.contains(where: { $0["status"]?.stringValue != "applied" }) == true {
                kept[key] = nil
                return .setGone
            }
        }
        kept[key] = nil
        return .added
    }
}
