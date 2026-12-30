import CoreJS
import CoreNetwork
import Foundation

/// What a drain in the background came to.
public enum DrainOutcome: Sendable {
    /// Everything the account made has reached its pack, and whatever a pack refused is kept in the library.
    case done
    /// Something is still waiting that a later try may send (no connection, the server busy or down): try again later.
    case retry
    /// Something is still waiting that only the account can let go: nothing was dropped, and trying again changes nothing until then.
    case paused
}

/// Every mission pack this device is working on, for the account signed in (`enable`): the one open, as on the web one at a time; those
/// closed with edits still on their way, which send them and then keep whatever the pack refused; and those `enable` or a background sync
/// (`drainAll`) finds with edits waiting on the device. One client per pack, ever, so there is only ever one batch in flight for a pack,
/// whichever of these holds it: a pack opened again while it is still sending is the same client, opened again. Android's `PackEngine`.
///
/// Where it is not like the web, by the owner's decisions (2026-10-08): signing out (`disable`) stops everything at once and gives nothing
/// up, what waits staying on the device for that account only; what a pack refused is kept in the library whenever the pack is not open;
/// and a failure about the account pauses a pack's client with every edit kept, until the next `enable` or the pack opened again.
///
/// It lives on the main actor with its clients and the editors, so `open` is what the open client last set, never behind it: an editor that
/// reads it once an edit has returned sees that edit. What takes time is off it: the network, reading answers, and the device's store.
@MainActor
public final class PackEngine {
    private let api: any PackApi
    private let store: any PackStore
    private let keeper: any PackKeeper
    private let requestBackgroundDrain: () -> Void
    private let clock: PackClock
    private let timing: PackTiming
    private let newId: () -> String

    private let lock = AsyncLock()

    /// Who the packs are for: the account enabled, or nil.
    public let me = Relay<PackUser?>(nil)
    /// The open pack as the person sees it, or nil when none is. It stays on a pack that is gone until another is opened, or it is closed.
    public let open = Relay<PackState?>(nil)
    /// What happened to a pack that the person should hear about, from every client: the open one's and those closing or draining.
    public let notices = Announcer<PackNotice>()

    // Every client there is, one per pack at most. A client that has stopped for good is taken out by its watcher.
    private var clients: [String: PackClient] = [:]
    // The open pack's client; it stays on a client that stopped (a pack gone) until it is let go.
    private var openClient: PackClient?
    private var visible = true
    // The packs whose last client paused for the account's sake, until a new one starts: what a drain says paused for.
    private var paused: Set<String> = []
    // Moves on whenever a client starts, stops for good, opens, closes, or stalls or gets through again: what a drain waits on.
    private var changes = 0
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextWaiter = 0

    // What this person has open and where they are pointing, for everyone else's presence: kept apart, and said together (the web's
    // `{item, at}`), so neither part wipes the other, and said again to whichever client is open next.
    private var focusItem: PackItemRef?
    private var focusAt: [Double]?

    public init(
        api: any PackApi, store: any PackStore, keeper: any PackKeeper, requestBackgroundDrain: @escaping () -> Void = {},
        clock: PackClock = .system, timing: PackTiming = PackTiming(), newId: @escaping () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.api = api
        self.store = store
        self.keeper = keeper
        self.requestBackgroundDrain = requestBackgroundDrain
        self.clock = clock
        self.timing = timing
        self.newId = newId
    }

    // MARK: - Who it is for

    /// Packs for `user`: whatever the device holds of theirs starts going again. Each pack with edits waiting is drained; a pack holding
    /// only what it refused is kept; and a client paused for the account's sake is tried again. Another account's clients stop first, and
    /// everything of theirs stays on the device for them.
    public func enable(_ user: PackUser) async throws {
        try await lock.run {
            await halt(clients.values.filter { $0.me.id != user.id })
            if let openClient, openClient.me.id != user.id { follow(nil) }
            me.set(user)
            // Only with nothing running: a client still writing a pack would bring back half of what pruning forgot.
            if clients.isEmpty { try await store.prune(user.id, keep: 10) }
            // Paused for the account's sake: the account is back, so each is asked again, by a new client.
            for client in clients.values where client.state.status == .paused {
                let wasOpen = client === openClient
                await halt([client])
                if wasOpen { follow(start(client.uuid, user, open: true)) }
            }
            for pack in try await due(user.id) where clients[pack] == nil { start(pack, user, open: false) }
        }
    }

    /// Nobody is signed in for packs any more: every client stops at once, the open pack is let go, and nothing is given up.
    public func disable() async {
        await lock.run {
            follow(nil)
            await halt(Array(clients.values))
            me.set(nil)
            focusAt = nil
        }
    }

    // MARK: - The open pack

    /// Opens `uuid`, closing the pack open before it (which goes on sending what waits). A pack still sending since it was closed is
    /// opened again, the same client; one paused, or stopping, is replaced. Nothing opens while nobody is signed in for packs.
    public func openPack(_ uuid: String) async {
        await lock.run {
            guard let user = me.value else { return }
            let at = clock.now()
            if let current = openClient, current.uuid == uuid, usable(current) {
                noteOpened(current, at)
                return
            }
            if let current = openClient, current.uuid != uuid { current.stop() }
            // Another pack: where this person was pointing belongs to what they were doing before, not to it.
            focusAt = nil
            var client = clients[uuid]
            if let known = client, !usable(known) || !known.reopen() {
                // Paused (opening it again is asking again) or stopping (keeping what the pack refused): let it finish, then a new one.
                await halt([known])
                client = nil
            }
            let opened = client ?? start(uuid, user, open: true)
            follow(opened)
            noteOpened(opened, at)
        }
    }

    /// Closes the open pack: it stops following everyone else's edits, sends what waits, then keeps whatever the pack refused.
    public func closePack() async {
        await lock.run {
            guard let current = openClient else { return }
            follow(nil)
            current.stop()
        }
    }

    /// Edits made here to `pack`, which must be the open one: shown at once, sent in order. Returns why they were refused (`closed`: it is
    /// not open; `loading`, `paused`, `gone`, `read_only`, or a malformed operation's reason), or nil once they are on the device.
    public func edit(_ pack: String, _ ops: [JSONObject]) async throws -> String? {
        guard let client = openClient, client.uuid == pack, me.value != nil else { return "closed" }
        return try await client.edit(ops.map(JSONTree.object))
    }

    /// What this person has open in the open pack, for everyone else's presence; nil for nothing. Said only to its own pack.
    public func setFocusItem(_ ref: PackItemRef?) {
        if focusItem == ref { return }
        focusItem = ref
        tellFocus()
    }

    /// Where this person is pointing on the map, for everyone else's presence: kept to 1e-5 degrees, about a metre, as the web keeps it, so
    /// the same place is not said again. Nil for nowhere.
    public func setPointer(_ lat: Double?, _ lon: Double?) {
        // `Math.round(x * 1e5) / 1e5`; never -0, which JSON would write as one.
        func rounded(_ degrees: Double) -> Double { Js.round(degrees * 1e5) / 1e5 + 0.0 }
        var at: [Double]?
        if let lat, let lon, lat.isFinite, lon.isFinite { at = [rounded(lat), rounded(lon)] }
        if at == focusAt { return }
        focusAt = at
        tellFocus()
    }

    private func tellFocus() { if let openClient { openClient.setFocus(focus(for: openClient.uuid)) } }

    private func focus(for pack: String) -> JSONObject? {
        var fields: [(String, JSONTree)] = []
        if let focusItem, focusItem.pack == pack { fields.append(("item", .string(focusItem.item))) }
        if let focusAt { fields.append(("at", .array(focusAt.map { .number($0) }))) }
        return fields.isEmpty ? nil : JSONObject(fields)
    }

    /// Asks the open pack for whatever is new now: after a change made outside the operation stream (a copy from the library).
    public func refresh() { openClient?.refresh() }

    /// Keeps in the library the person's version of what the open pack refused, and lets those edits go: what came of it, answered to the
    /// screen that asked. Nil for a pack not open, or when nothing was done.
    public func keepDropped(_ pack: String) async -> [PackNotice]? {
        guard let client = openClient, client.uuid == pack else { return nil }
        let told = await client.keepDropped()
        // What was kept is a new record in the library, which the library's own sync sends up.
        if told?.contains(where: { if case .kept = $0 { true } else { false } }) == true { requestBackgroundDrain() }
        return told
    }

    /// Lets go of what the open pack refused, without keeping it: those named by `ids`, or all. How many were let go.
    public func discardDropped(_ pack: String, _ ids: Set<String>? = nil) async throws -> Int {
        guard let client = openClient, client.uuid == pack else { return 0 }
        return try await client.discardDropped(ids)
    }

    // MARK: - The app

    /// The app came to the front or went to the back, where the open pack is not followed but edits still go.
    public func foreground(_ visible: Bool) {
        self.visible = visible
        clients.values.forEach { $0.foreground(visible) }
    }

    /// The connection is back, or the app is: a pack that could not be loaded is tried now, and a send waiting to be tried again goes.
    public func wake() { clients.values.forEach { $0.wake() } }

    /// How many of the account's edits have not reached a pack, or were refused and are not kept yet.
    public func unsentCount() async throws -> Int {
        guard let user = me.value else { return 0 }
        return try await store.unsentCount(user.id)
    }

    // MARK: - The background sync

    /// Sends everything `user` made that waits on the device, in every pack but the open one (whose client sends by itself), and keeps
    /// whatever a pack refused: the background sync's part, in a process the app may not have started as well as in one where it has. A
    /// pack with a client already sending is waited for; any other gets a client of its own, for at most `timeout` milliseconds. A pack
    /// whose client waits to try again is not waited for: the run says retry at once, and the next run tries again.
    ///
    /// A client it started that nobody else will follow (nobody is signed in for packs here) stops when it returns, leaving what it had not
    /// sent on the device for the next try.
    public func drainAll(_ user: PackUser, timeout: Int = 60_000) async throws -> DrainOutcome {
        var started: [PackClient] = []
        var someoneElse = false
        // Each pack is drained once here: one whose client paused, or could not get through, waits for the next try.
        var handled: Set<String> = []
        var timedOut = false
        let deadline = Task { [clock] in
            guard (try? await clock.sleep(timeout)) != nil else { return }
            timedOut = true
            self.changed()
        }
        defer { deadline.cancel() }
        while !timedOut {
            let seen = changes
            let sending: [PackClient] = try await lock.run {
                if let signedIn = me.value, signedIn.id != user.id {
                    someoneElse = true
                    return []
                }
                // The open pack has its client already, so it is never given another, nor waited for.
                for pack in try await due(user.id) where handled.insert(pack).inserted {
                    if clients[pack] == nil { started.append(start(pack, user, open: false)) }
                }
                return clients.values.filter { $0 !== openClient && $0.me.id == user.id && !$0.halted && !$0.stalled }
            }
            if sending.isEmpty { break }
            if changes == seen { await nextChange() }
        }
        let signedIn = me.value
        if signedIn?.id != user.id { await lock.run { await halt(started.filter { !$0.halted }) } }
        if someoneElse || (signedIn != nil && signedIn?.id != user.id) { return .paused }
        let opened = openClient.flatMap { $0.halted ? nil : $0.uuid }
        let left = try await due(user.id).filter { $0 != opened }
        if left.contains(where: { !paused.contains($0) }) { return .retry }
        return left.isEmpty ? .done : .paused
    }

    // MARK: - How it is done

    private func due(_ me: Int) async throws -> [String] {
        let owed = try await store.owed(me)
        return owed + (try await store.withDropped(me)).filter { !owed.contains($0) }
    }

    private func changed() {
        changes += 1
        let told = waiting
        waiting = [:]
        told.values.forEach { $0.resume() }
    }

    private func nextChange() async {
        nextWaiter += 1
        let id = nextWaiter
        await withTaskCancellationHandler {
            await withCheckedContinuation { if Task.isCancelled { $0.resume() } else { waiting[id] = $0 } }
        } onCancel: {
            Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume() }
        }
    }

    // A client that can be opened as it is: not stopped for good, and not paused for the account's sake.
    private func usable(_ client: PackClient) -> Bool { !client.halted && client.state.status != .paused }

    @discardableResult
    private func start(_ pack: String, _ user: PackUser, open: Bool) -> PackClient {
        let client = PackClient(
            uuid: pack, me: user, api: api, store: store, keeper: keeper, clock: clock, timing: timing, newId: newId,
            notify: { [weak self] in self?.heard($0) }, requestBackgroundDrain: requestBackgroundDrain, open: open, foreground: visible,
            onState: { [weak self] client, state in if self?.openClient === client { self?.open.set(state) } },
            onStalled: { [weak self] in self?.changed() })
        clients[pack] = client
        paused.remove(pack)
        Task {
            await client.join()
            if self.clients[pack] === client { self.clients[pack] = nil }
            self.changed()
        }
        client.start()
        changed()
        return client
    }

    // Under the lock. Each stops at once, keeping everything; once this returns, none of them writes anything more.
    private func halt(_ stopping: [PackClient]) async {
        if stopping.isEmpty { return }
        for client in stopping where clients[client.uuid] === client { clients[client.uuid] = nil }
        for client in stopping { await client.halt() }
        changed()
    }

    // `client`'s pack was opened at `at`, which pruning keeps the latest of: noted once the device holds it, since a pack opened for the
    // first time is stored only when its first load is written. Not noted: the pack is pruned sooner, that is all.
    private func noteOpened(_ client: PackClient, _ at: Int) {
        Task { if await client.onDevice() { try? await store.touch(client.uuid, at: at) } }
    }

    // `client`'s state is what `open` shows from now on (none for nil).
    private func follow(_ client: PackClient?) {
        openClient = client
        open.set(client?.state)
        changed()
        // A pack opened (or a client that replaced one) hears where this person is, as the one before did.
        if let client { client.setFocus(focus(for: client.uuid)) }
    }

    // Passed on to the screens. Something kept in the library is a new record there, which the library's own sync sends up.
    private func heard(_ notice: PackNotice) {
        if case .paused(let pack, _) = notice { paused.insert(pack) }
        notices.say(notice)
        if case .kept = notice { requestBackgroundDrain() }
    }
}
