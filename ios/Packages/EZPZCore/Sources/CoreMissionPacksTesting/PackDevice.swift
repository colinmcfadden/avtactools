import CoreJS
import CoreMissionPacks
import CoreModel
import CoreNetwork
import CoreSyncTesting
import Foundation

/// Someone with an account that has Mission Packs: who they are to the packs, and the address they are invited at.
public struct PackPerson: Sendable, Equatable {
    public var user: PackUser
    public var email: String

    public init(user: PackUser, email: String) {
        self.user = user
        self.email = email
    }
}

/// Something a test holds back until it says.
@MainActor
public final class Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func open() {
        isOpen = true
        let told = waiting
        waiting = []
        told.forEach { $0.resume() }
    }

    public func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
}

/// One device's connection, as a scenario sets it: no signal at all (`offline`), the answer to a batch lost after the server took it, or
/// held until the scenario lets it go.
@MainActor
public final class Network {
    /// Nothing leaves the device: every call fails before it is sent.
    public var offline = false
    private var losses = 0
    private var held: Gate?

    public init() {}

    /// The answers to the next `count` batches are lost once the server has taken them.
    public func loseNextAnswers(_ count: Int = 1) { losses += count }

    /// The answer to the next batch waits, once the server has taken it, until the scenario opens what this returns; then it is lost.
    public func holdNextAnswer() -> Gate {
        let gate = Gate()
        held = gate
        return gate
    }

    func reach() throws { if offline { throw ApiError.network("No connection.", requestMayHaveBeenSent: false) } }

    // The answer to a batch the server just took: held, then lost, or lost at once, or let through.
    func answered() async throws {
        if let gate = held {
            held = nil
            await gate.wait()
            throw ApiError.network("The answer was held, then lost.", requestMayHaveBeenSent: true)
        }
        if losses > 0 {
            losses -= 1
            throw ApiError.network("The answer was lost.", requestMayHaveBeenSent: true)
        }
    }
}

/// `api` as one device reaches it, through its own connection.
@MainActor
public final class DeviceApi: PackApi {
    private let api: any PackApi
    private let network: Network

    public init(_ api: any PackApi, _ network: Network) {
        self.api = api
        self.network = network
    }

    public func getPack(_ uuid: String, asUser: Int) async throws -> JSONObject {
        try network.reach()
        return try await api.getPack(uuid, asUser: asUser)
    }

    public func events(_ uuid: String, since: Int, limit: Int, background: Bool, asUser: Int) async throws -> JSONObject {
        try network.reach()
        return try await api.events(uuid, since: since, limit: limit, background: background, asUser: asUser)
    }

    public func sendOps(_ uuid: String, _ batch: JSONObject, asUser: Int) async throws -> JSONObject {
        try network.reach()
        let answer = try await api.sendOps(uuid, batch, asUser: asUser)
        try await network.answered()
        return answer
    }

    public func openLive(_: String, _: String, asUser _: Int) async -> (any PackLiveConnection)? { nil }
}

/// One device of one person: its own copy of their packs, its own library, and the engine the app runs, which `restart` replaces as an
/// app that was ended and started again would (`drainInBackground`: a background sync in a process with no screens).
@MainActor
public final class PackDevice {
    public let label: String
    public let person: PackPerson
    public let network: Network
    public let store: any PackStore
    /// The device's library: what it kept of edits a pack refused.
    public let keeper = RecordingKeeper()
    /// Every notice the device's engines gave, in order.
    public private(set) var notices: [PackNotice] = []
    /// Every `client_op_id` the device made, in order.
    public private(set) var opIds: [String] = []
    /// How many times an engine asked for a sync in the background.
    public private(set) var backgroundSyncs = 0
    /// The engine the app runs now.
    public private(set) var engine: PackEngine!

    private let api: any PackApi
    private let timing: PackTiming
    private var opened: String?
    private var listening: Task<Void, Never>?

    public init(_ label: String, _ person: PackPerson, api: any PackApi, network: Network, store: any PackStore, timing: PackTiming) {
        self.label = label
        self.person = person
        self.network = network
        self.store = store
        self.api = api
        self.timing = timing
        engine = makeEngine()
    }

    /// The open pack as the screens see it, and one of its items.
    public var state: PackState? { engine.open.value }
    public func item(_ uuid: String) -> PackItemView? { state?.item(uuid) }

    /// What the device holds of `pack` for its person.
    public func stored(_ pack: String) async throws -> PackSession? { try await store.load(pack, me: person.user.id) }

    /// Signed in, with Mission Packs on: the engine goes.
    public func enable() async throws { try await engine.enable(person.user) }

    public func open(_ pack: String) async {
        opened = pack
        await engine.openPack(pack)
    }

    public func close() async {
        await engine.closePack()
        opened = nil
    }

    /// Edits to the open pack; why they were refused, or nil.
    public func edit(_ ops: JSONObject...) async throws -> String? { try await edit(ops) }
    public func edit(_ ops: [JSONObject]) async throws -> String? {
        try await engine.edit(try required(opened, "\(label)'s open pack"), ops)
    }

    /// The connection is back: the engine hears so at once, as the app's network watcher tells it.
    public func online() {
        network.offline = false
        engine.wake()
    }

    /// The app was ended and started again: the engine stopped where it was, a new one over the same copy, the same pack open.
    public func restart() async throws {
        await engine.disable()
        engine = makeEngine()
        try await engine.enable(person.user)
        if let opened { await engine.openPack(opened) }
    }

    /// The app was ended, or signed out: the engine stops where it is, giving nothing up.
    public func quit() async {
        await engine.disable()
        opened = nil
    }

    /// The app was ended, and a background sync ran in a process with no screens: a new engine, nobody signed in for it, drains.
    public func drainInBackground(timeout: Int) async throws -> DrainOutcome {
        await quit()
        engine = makeEngine()
        return try await engine.drainAll(person.user, timeout: timeout)
    }

    private func makeEngine() -> PackEngine {
        listening?.cancel()
        let made = PackEngine(
            api: api, store: store, keeper: keeper, requestBackgroundDrain: { [weak self] in self?.backgroundSyncs += 1 }, timing: timing,
            newId: { [weak self] in self?.nextId() ?? "" })
        // Listening before anything can be said.
        let said = made.notices.values()
        listening = Task { [weak self] in for await notice in said { self?.notices.append(notice) } }
        return made
    }

    // Unique across devices and runs, since the server answers an id it has seen from its log whoever sent it.
    private func nextId() -> String {
        opIds.append("\(label)-\(opIds.count + 1)-\(UUID().uuidString.prefix(8).lowercased())")
        return opIds.last!
    }
}

/// Waits, in real time, until `check` holds, for at most `timeout` seconds; fails saying `what` did not happen.
@MainActor
public func eventually(_ what: String, timeout: Double = 20, line: Int = #line, _ check: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while try await !check() {
        try expect(ContinuousClock.now < deadline, "never happened: \(what)", line: line)
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// A pack's item open in an editor on `device`, kept in step with the pack by `PackItemSync`'s decisions over `kind`, as the app's
/// editors are, without their timing: a scenario `look`s where the app would. What the map would draw is `document`.
@MainActor
public final class PackItemEditor<K: PackKind> {
    private let device: PackDevice
    private let item: String
    private let kind: K
    private let localId: String
    private var base: PackBaseline?
    /// The document as the editor has it. Nil once the pack has no such item.
    public private(set) var document: K.Document?

    /// Opens the item as the device holds it.
    public init(_ device: PackDevice, _ pack: String, _ item: String, _ kind: K) throws {
        self.device = device
        self.item = item
        self.kind = kind
        localId = PackRef.localId(pack, item)
        let view = try required(device.item(item), "\(device.label)'s \(item)")
        document = kind.fromItem(localId, view, own: nil)
        base = PackItemSync.settled(kind, localId, view)
    }

    /// A change made here, as the app's tools make one.
    public func change(_ edit: (K.Document) -> K.Document) { document = document.map(edit) }

    /// What the editor does now, until it is in step. Why a send was refused, or nil.
    @discardableResult
    public func look() async throws -> String? {
        for _ in 0..<10 {
            guard let doc = document else { return nil }
            let view = device.item(item)
            switch PackItemSync.reconcile(kind, localId, base, view, doc, readOnly: device.state?.readOnly == true) {
            case .nothing: return nil
            case .settle: base = PackItemSync.settled(kind, localId, view!)
            case .sendLater, .flushFirst:
                guard let plan = try PackItemSync.flushPlan(kind, localId, base!, view!, doc, actor: device.person.user.name) else {
                    return nil
                }
                if let refused = try await device.edit(plan.ops) { return refused }
                base = PackItemSync.sent(base!, plan)
            case .takeTheirs: take(PackItemSync.takeTheirs(kind, localId, base, view!), doc)
            case .putBack: take(PackItemSync.putBack(kind, localId, view!), doc)
            case .removed:
                document = nil
                return nil
            }
        }
        throw ScenarioFailure(description: "\(device.label)'s editor and the pack never settle")
    }

    // The baseline first, then the document, as an editor here takes a version: the look after finds nothing to send back.
    private func take(_ taken: TakeTheirs<K.Document>, _ doc: K.Document) {
        base = taken.baseline
        document = taken.apply(doc)
    }
}
