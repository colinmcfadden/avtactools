import CoreJS
import CoreNetwork
import Foundation

/// Keeps one mission pack in step with the server: the web's packClient.js (docs/MISSION_PACKS.md §5), with the device's own copy behind
/// it (Android's `PackClient`). It loads the pack, sends the edits made here in order, one batch at a time, and takes everyone else's
/// from the live stream, or by asking every few seconds where there is none or while it is down. The state lives in `PackSessions`; this
/// is the plumbing, with the network, the device's copy, the library and the clock passed in.
///
/// Open, it loads the pack and follows it. Stopped, or started not open (a drain: the app was ended with edits waiting), it only sends
/// what waits, retried until it is taken or refused, then keeps in the library whatever the pack would not take and halts; opened again
/// before then (`reopen`), it follows the pack once more, with the same batch in flight. `halt` stops at once and gives nothing up.
///
/// Where it is not like the web, by the owner's decisions (2026-10-08):
///  - Nothing made here lives only in memory. Every change to the session is written to the store before anyone sees it: `edit` returns
///    once the edits are on the device, and a batch is written as sent before it goes. A pack read back after the app was ended is shown at
///    once (`offline`) and can be edited; a batch that was out then first waits for a catch-up from the stored `seq`, whose events confirm
///    whatever of it the server took, and only the rest goes again.
///  - A failure about the account pauses: the edits wait, whole, and nothing is retried until the engine starts a client again. The live
///    service's 4403 is asked of the API, whose own answer decides; the web reads it as the pack gone.
///  - Edits the pack would not take are kept in the library whenever the pack is not open: when a drain halts, and when the pack is gone.
///  - A 429's Retry-After holds every send until it is over. After any other failure a new edit or a catch-up sends at once.
///
/// Everything here runs on the main actor, so its flags read as the web's do; a change to the session also takes `lock`, because writing it
/// to the store suspends and another handler may run meanwhile. The network is never asked under the lock.
@MainActor
final class PackClient {
    private enum Mode { case open, draining }
    private enum Timer: CaseIterable { case poll, reconnect, send, presence, load }

    let uuid: String
    /// The account it sends as, and the only one whose copy of the pack it reads or writes.
    let me: PackUser
    private let api: any PackApi
    private let store: any PackStore
    private let keeper: any PackKeeper
    private let clock: PackClock
    private let timing: PackTiming
    private let newId: () -> String
    private let notify: (PackNotice) -> Void
    private let requestBackgroundDrain: () -> Void
    // Every new state, as it is set: the engine shows the open pack's by it.
    private let onState: (PackClient, PackState) -> Void
    // Whenever `stalled` changes: a background drain stops waiting for a client that cannot get through.
    private let onStalled: () -> Void

    /// The pack as the person sees it. Every session in it is on the device already.
    private(set) var state: PackState

    private let lock = AsyncLock()
    private var mode: Mode
    // Nothing more is written: the client halted, drained, or the pack is gone. Set before the last write (the kept edits).
    private var ended = false
    private var paused = false
    private var visible: Bool

    // Loading: the device's copy has been read; a batch it had out waits for a catch-up first; in step with the server since; the pack
    // itself taken from the server (a drain never asks for it).
    private var storeRead = false
    private var needsCatchUp = false
    private var requeueStored = false
    private var ready = false
    private var fetched = false
    private var loading = false
    private var sending = false

    // The server asked for a pause (a 429 with Retry-After): nothing is sent until the send timer fires.
    private var askedToWait = false
    private var catchingUp = false
    private var catchUpAgain = false
    private var catchUpAgainInBackground = true
    private var askedForBackground = false
    private var loadRetry = 0
    private var sendRetry = 0
    private var socketRetry = 0

    // One number for each stream asked for: what an older one still says is passed over.
    private var streams = 0
    private var stream: Int?
    private var socket: (any PackLiveConnection)?
    private var welcomed = false
    private var focus: JSONObject?
    private var focusSent = true
    private var timers: [Timer: Task<Void, Never>] = [:]

    private var tasks: [Int: Task<Void, Never>] = [:]
    private var nextTask = 0
    private var joining: [CheckedContinuation<Void, Never>] = []
    private var holding: [CheckedContinuation<Bool, Never>] = []

    /// Whether it has stopped for good: halted, drained, paused while draining, or gone.
    private(set) var halted = false

    /// Whether it waits to try again, after a try to send (or to read what it must before sending) that got no answer or met the server
    /// busy or down. Not while the next try is on its way, which may get through.
    private(set) var stalled = false

    init(
        uuid: String, me: PackUser, api: any PackApi, store: any PackStore, keeper: any PackKeeper, clock: PackClock = .system,
        timing: PackTiming = PackTiming(), newId: @escaping () -> String = { UUID().uuidString.lowercased() },
        notify: @escaping (PackNotice) -> Void = { _ in }, requestBackgroundDrain: @escaping () -> Void = {}, open: Bool = true,
        foreground: Bool = true, onState: @escaping (PackClient, PackState) -> Void = { _, _ in }, onStalled: @escaping () -> Void = {}
    ) {
        self.uuid = uuid
        self.me = me
        self.api = api
        self.store = store
        self.keeper = keeper
        self.clock = clock
        self.timing = timing
        self.newId = newId
        self.notify = notify
        self.requestBackgroundDrain = requestBackgroundDrain
        self.onState = onState
        self.onStalled = onStalled
        mode = open ? .open : .draining
        visible = foreground
        state = PackState(uuid: uuid)
    }

    // MARK: - What the engine and the screens call

    /// Reads the device's copy and, open, the server's; then sends what waits.
    func start() { launch { await self.prepare() } }

    /// Edits made here: shown at once, sent in order. Returns why they were refused (`closed`, `gone`, `loading`, `paused`, or the
    /// session's own refusals), or nil once they are on the device. Throws when the device could not hold them.
    func edit(_ ops: [JSONTree]) async throws -> String? {
        if state.status == .gone { return "gone" }
        if ended || mode != .open { return "closed" }
        if state.session == nil { return "loading" }
        if paused { return "paused" }
        var refused: String?
        let taken = try await transition { session in
            let edited = PackSessions.edit(session, ops, newId: self.newId)
            refused = edited.refused
            return edited.refused == nil ? edited.session : nil
        }
        if taken == nil { return "closed" }
        if refused == nil { flush() }
        return refused
    }

    /// Closes the stream and asks nothing more; what is still waiting is sent first, then what the pack would not take is kept.
    func stop() {
        guard !ended, mode == .open else { return }
        mode = .draining
        for timer in [Timer.poll, .reconnect, .presence, .load] { clear(timer) }
        closeSocket()
        if paused {
            end()  // the next enable sends what waits
            return
        }
        if !ready, !loading { start() }
        drained()
    }

    /// Follows the pack again: the person opened it while it was still sending what waited. The batch in flight stays the one batch in
    /// flight. False when it has stopped for good, or is stopping (keeping what the pack refused): a new client is needed then.
    func reopen() -> Bool {
        if ended || halted { return false }
        if mode == .open { return true }
        mode = .open
        if loading {
            // The load under way goes on as an open one, and takes the pack.
        } else if !ready {
            clear(.load)
            start()
        } else if !fetched {
            ready = false
            start()
        } else {
            startPolling()
            connect()
            catchUp()
        }
        return true
    }

    /// Stops at once, giving nothing up: what waits stays on the device. Once this returns, nothing more is written.
    func halt() async {
        if !ended {
            ended = true
            clearTimers()
            closeSocket()
        }
        // A change being written finishes first; every later one sees that it is over.
        await lock.run { self.finish() }
    }

    /// Waits until the client has stopped for good.
    func join() async {
        if halted { return }
        await withCheckedContinuation { joining.append($0) }
    }

    /// Waits until the device holds the pack (true), or the client has stopped for good without it (false).
    func onDevice() async -> Bool {
        if state.session != nil { return true }
        if halted { return false }
        return await withCheckedContinuation { holding.append($0) }
    }

    /// The app came to the front or went to the back, where it neither follows the pack nor asks for anything new.
    func foreground(_ visible: Bool) {
        self.visible = visible
        if ended || paused || mode != .open { return }
        if !visible {
            for timer in [Timer.poll, .presence, .load, .reconnect] { clear(timer) }
            closeSocket()
            publish {
                if $0.status == .live { $0.status = .polling }
                $0.people = []
            }
        } else if ready {
            connect()
            if state.status != .live { startPolling() }
            catchUp()
        } else if !loading {
            clear(.load)
            start()
        }
    }

    /// The connection is back, or the app came to the front: a pack that could not be loaded is tried now, and a send waiting to be tried
    /// again goes (unless the server asked for the wait).
    func wake() {
        if ended || paused { return }
        if !ready {
            if !loading {
                clear(.load)
                start()
            }
        } else if timers[.send] != nil, !askedToWait {
            clear(.send)
            flush()
        }
    }

    /// What this person has open, for everyone else's presence (nil for nothing). Small: a few fields.
    func setFocus(_ next: JSONObject?) {
        focus = next
        sendPresence()
    }

    /// Asks for whatever is new now: after a change made outside the operation stream (a copy from the library).
    func refresh() { catchUp() }

    /// Keeps in the library the person's version of whatever the pack would not take, and lets those edits go. What came of it is
    /// answered, never told: the person asked. An empty answer: the edits were let go with nothing of them to keep. Nil: nothing was
    /// done, and what waits stays.
    func keepDropped() async -> [PackNotice]? { ended ? nil : await keepNow(tell: false) }

    /// Lets go of the edits the pack would not take, without keeping them: those named by `ids` (the ones the person was shown), or all
    /// of them. How many were let go.
    func discardDropped(_ ids: Set<String>? = nil) async throws -> Int {
        try await lock.run {
            guard let session = state.session, !ended, !session.dropped.isEmpty else { return 0 }
            let waiting = Set(session.dropped.compactMap(\.id))
            let going = ids.map { waiting.intersection($0) } ?? waiting
            if going.isEmpty { return 0 }
            try await commit(session, PackSessions.withoutDropped(session, going))
            return going.count
        }
    }

    // MARK: - Loading

    // The web's load, with the device's copy first: read it and show it; when it had a batch out or edits the server took, catch up from
    // its seq (whose events confirm them, ahead of any finish or role change); then, open, take the pack again, keeping what is pending on
    // top. A drain does not take the pack: it only sends.
    private func prepare() async {
        if ended || paused || loading || ready { return }
        loading = true
        var failure: PackFailure?
        do {
            if !storeRead {
                let stored = try await store.load(uuid, me: me.id)
                storeRead = true
                if let stored, !ended {
                    needsCatchUp = PackSessions.hasSentOrAcked(stored)
                    requeueStored = stored.pending.contains { $0.state == .sent }
                    publish {
                        $0.status = .offline
                        $0.session = stored
                        $0.items = PackSessions.visible(stored)
                    }
                }
            }
            if needsCatchUp, state.session != nil {
                catchingUp = true
                failure = await fetch(background: mode != .open)
                catchingUp = false
                if failure == nil { needsCatchUp = false }
            }
            if failure == nil, mode == .open, !ended {
                let pack = try await api.getPack(uuid, asUser: me.id)
                try await change { before in
                    try before.map { try PackSessions.reload($0, pack) } ?? PackSessions.open(pack, me: self.me.id)
                }
                fetched = true
            }
        } catch {
            failure = PackFailure(error)
        }
        loading = false
        if ended || paused { return }
        if let failure {
            await loadFailed(failure)
            return
        }
        ready = true
        loadRetry = 0
        publish { $0.error = nil }
        // What waits goes first (a batch the app had out when it was ended, then what was queued): its send is the next thing to run, and
        // marks the batch out before anything that arrives can settle it. A drain with nothing to send halts.
        flush()
        if mode == .open {
            startPolling()
            connect()
        }
        drained()
    }

    private func loadFailed(_ failure: PackFailure) async {
        if failure.pauses {
            pause(failure)
        } else if failure.status == 403 || failure.status == 404 {
            await lost(failure)
        } else {
            publish {
                $0.status = $0.session != nil ? .offline : .error
                $0.error = failure
            }
            // A server down or no connection: tried again, as sends are. While open and in the back, not until the app is shown again; a
            // drain carries on, as sending does.
            later(.load, timing.pause(loadRetry)) { [weak self] in
                guard let self else { return }
                if self.mode == .draining || self.visible { self.start() }
            }
            loadRetry += 1
            if mode == .draining { askForBackgroundDrain() }
        }
    }

    // MARK: - Catching up

    // Pages of the log from the session's seq until there are no more. Nil when in step, else why not. A copy that disagrees with the
    // server (it never should) takes the server's again, keeping what is pending.
    private func fetch(background: Bool) async -> PackFailure? {
        var more = true
        while more, !ended, !paused {
            guard let since = state.session?.seq else { return nil }
            do {
                let page = try await api.events(uuid, since: since, limit: timing.eventsPage, background: background, asUser: me.id)
                more = Js.truthy(page["has_more"])
                guard let after = try await receive(PackSessions.objects(page["events"])) else { return nil }
                if after.diverged {
                    await reload()
                    more = false
                } else if after.seq == since {
                    more = false  // a page that brought nothing would be asked for again for ever
                }
            } catch {
                return PackFailure(error)
            }
        }
        return nil
    }

    private func receive(_ events: [JSONObject]) async throws -> PackSession? {
        if events.isEmpty { return state.session }
        var skipped = 0
        var gap = false
        let after = try await transition { session in
            skipped = Self.ownSkipped(session, events, [.queued, .sent])
            let received = PackSessions.receive(session, events)
            gap = received.gap
            return received.session
        }
        guard let after else { return nil }
        if skipped > 0 { notify(.ownSkipped(pack: uuid, count: skipped)) }
        if gap { catchUp() }
        return after
    }

    private func reload() async {
        // One that fails is tried again by the next poll, event or reconnect.
        guard let pack = try? await api.getPack(uuid, asUser: me.id) else { return }
        _ = try? await transition { try PackSessions.reload($0, pack) }
    }

    private func catchUp(background: Bool = false) { launch { await self.catchUpNow(background) } }

    // One at a time; one asked for meanwhile runs once more after it. While open only: a drain only sends.
    private func catchUpNow(_ background: Bool) async {
        if ended || paused || !ready || mode != .open { return }
        if catchingUp {
            catchUpAgain = true
            if !background { catchUpAgainInBackground = false }
            return
        }
        catchingUp = true
        var failure: PackFailure?
        var inBackground = background
        repeat {
            catchUpAgain = false
            catchUpAgainInBackground = true
            failure = await fetch(background: inBackground)
            inBackground = catchUpAgainInBackground
        } while failure == nil && catchUpAgain && !ended && !paused
        catchingUp = false
        if let failure, !ended {
            if failure.pauses {
                pause(failure)
            } else if failure.status == 403 || failure.status == 404 {
                await lost(failure)
            }
            // Anything else: the next poll, event or reconnect tries again.
        }
        flush()
    }

    private func startPolling() {
        if ended || paused || mode != .open { return }
        if state.status != .polling { publish { $0.status = .polling } }
        if timers[.poll] == nil { poll() }
    }

    private func poll() {
        if ended || paused || mode != .open || !visible || state.status != .polling { return }
        // Going to the back clears this timer, so it never fires there.
        later(.poll, timing.poll) { [weak self] in
            self?.catchUp(background: true)
            self?.poll()
        }
    }

    // MARK: - The live stream

    private func connect() {
        guard !ended, !paused, mode == .open, visible, stream == nil, let url = state.session?.liveUrl else { return }
        welcomed = false
        streams += 1
        let mine = streams
        stream = mine
        launch {
            let live = await self.api.openLive(url, self.uuid, asUser: self.me.id)
            guard self.stream == mine, let live else {
                // Closed meanwhile; or no stream for this account now, or at that address. The polls carry on, and their own answer pauses
                // the client when the account is why.
                if self.stream == mine { self.stream = nil }
                live?.close(1000)
                return
            }
            self.socket = live
            for await message in live.messages where self.stream == mine { await self.heard(message) }
        }
    }

    private func heard(_ message: LiveMessage) async {
        guard !ended, !paused, let seq = state.session?.seq else { return }
        switch message {
        case .welcome(let head):
            welcomed = true
            socketRetry = 0
            clear(.poll)
            publish { $0.status = .live }
            if head > seq { catchUp() }
            if focus != nil { sendPresence() }
        case .event(let number, let event):
            if number == seq + 1, !catchingUp {
                // Not on the device: the next event is a gap, and fetches it.
                guard let after = try? await receive([event]) else { return }
                if after.diverged { launch { await self.reload() } }
                flush()
            } else if number > seq {
                catchUp()
            }
        case .head(let number): if number > seq { catchUp() }
        case .resync: catchUp()
        case .presence(let people): publish { $0.people = people }
        case .closed(let closed): await self.closed(closed)
        }
    }

    private func closed(_ closed: LiveClosed) async {
        socket = nil
        stream = nil
        welcomed = false
        if mode != .open { return }
        publish { $0.people = [] }
        if closed.packGone {
            await lost(PackFailure(status: 404, code: "pack_not_found"))
        } else if closed.code == 4403 {
            // The API refused the account, not the pack: ask it, and its own answer decides (a pause, never a drop).
            startPolling()
            catchUp()
        } else {
            startPolling()
            if closed.reconnect {
                later(.reconnect, timing.pause(socketRetry)) { [weak self] in self?.connect() }
                socketRetry += 1
            }
        }
    }

    private func closeSocket() {
        let live = socket
        socket = nil
        stream = nil
        welcomed = false
        live?.close(1000)
    }

    private func sendPresence() {
        guard let socket, welcomed else { return }
        if timers[.presence] != nil {
            focusSent = false
            return
        }
        socket.presence(focus)  // a focus over 1 KB is not sent: the service would drop it
        focusSent = true
        later(.presence, timing.presence) { [weak self] in if self?.focusSent == false { self?.sendPresence() } }
    }

    // MARK: - Sending

    private func flush() { launch { await self.flushNow() } }

    // One batch in flight. It is written as sent before it goes, so a batch out when the app is ended is known to have gone.
    private func flushNow() async {
        if ended || sending || paused || !ready || askedToWait { return }
        sending = true
        var batch: JSONObject?
        // The batch the app had out when it was ended, or whose answer could not be written, got no answer here: it goes again,
        // unchanged, with what is queued. The flag is let go only once that is on the device: a write that fails leaves the batch sent in
        // the session, where nothing else would ever send it.
        let requeue = requeueStored
        do {
            _ = try await transition { session in
                let base = requeue ? PackSessions.restored(session) : session
                let next = PackSessions.nextBatch(base)
                batch = next?.batch
                return next?.session ?? (requeue ? base : nil)
            }
            if requeue { requeueStored = false }
        } catch {
            sending = false
            retrySend(PackFailure(status: 0))
            return
        }
        guard let batch, !ended else {
            sending = false
            drained()
            return
        }
        let answer: JSONObject
        do {
            answer = try await api.sendOps(uuid, batch, asUser: me.id)
        } catch {
            sending = false
            await sendFailed(PackFailure(error))
            return
        }
        sending = false
        sendRetry = 0
        if ended { return }
        var skipped = 0
        var catchUpNeeded = false
        do {
            let applied = try await transition { session in
                skipped = Self.ownSkipped(session, PackSessions.objects(answer["results"]), [.sent])
                let answered = PackSessions.batchAnswered(session, answer)
                catchUpNeeded = answered.catchUp
                return answered.session
            }
            if applied == nil { return }
        } catch {
            // Not on the device: as if the answer were lost. The batch goes again and the server answers it from its log.
            requeueStored = true
            retrySend(PackFailure(status: 0))
            return
        }
        if skipped > 0 { notify(.ownSkipped(pack: uuid, count: skipped)) }
        if catchUpNeeded, mode == .open { catchUp() }
        flush()
        drained()
    }

    private func sendFailed(_ failure: PackFailure) async {
        if ended { return }
        if failure.pauses {
            // About the account: the batch waits with the rest, whole.
            if await transitionOrNil({ PackSessions.batchFailed($0, PackFailure(status: 0)) }) == nil { requeueStored = true }
            pause(failure)
        } else if failure.retryable {
            if await transitionOrNil({ PackSessions.batchFailed($0, failure) }) == nil { requeueStored = true }
            retrySend(failure)
        } else {
            var skipped = 0
            let after = await transitionOrNil { session in
                skipped = Self.ownSkipped(session, PackSessions.objects(failure.taken), [.sent])
                return PackSessions.batchFailed(session, failure)
            }
            guard let after else {
                if !ended {
                    requeueStored = true
                    retrySend(PackFailure(status: 0))
                }
                return
            }
            if skipped > 0 { notify(.ownSkipped(pack: uuid, count: skipped)) }
            // What the refusal says the pack took the first time waits for its events, as an answer's results do.
            if mode == .open, after.pending.contains(where: { $0.state == .acked }) { catchUp() }
            flush()
        }
        drained()
    }

    private func retrySend(_ failure: PackFailure) {
        if ended || paused { return }
        let asked = (failure.retryAfterSeconds ?? 0) * 1000
        later(.send, max(timing.pause(sendRetry), asked)) { [weak self] in self?.flush() }
        sendRetry += 1
        askedToWait = failure.status == 429
        // Draining, the app may be ended before the next try: the background sync takes over then.
        if mode == .draining { askForBackgroundDrain() }
    }

    private func askForBackgroundDrain() {
        if askedForBackground { return }
        askedForBackground = true
        requestBackgroundDrain()
    }

    // MARK: - Stopping

    // Draining, and nothing is left to send or waiting to be sent again: keep what the pack would not take, and halt.
    private func drained() {
        if ended || mode != .draining || !storeRead || loading || sending || timers[.send] != nil { return }
        if state.session?.hasUntaken == true { return }
        ended = true
        clearTimers()
        closeSocket()
        launch {
            // What could not be kept is still on the device: kept by the next client of this pack, or at the next enable.
            _ = await self.keepNow(tell: true)
            self.finish()
        }
    }

    private func pause(_ failure: PackFailure) {
        if ended || paused { return }
        paused = true
        clearTimers()
        closeSocket()
        publish {
            $0.status = .paused
            $0.error = failure
            $0.people = []
        }
        notify(.paused(pack: uuid, code: failure.code ?? "http_\(failure.status)"))
        if mode == .draining { end() }
    }

    // A 403 or 404 about the pack, on load, catch-up or from the stream: what waits is dropped as gone, then kept. A copy that was gone
    // already (its edits could not be kept last time) is gone again.
    private func lost(_ failure: PackFailure) async {
        publish { $0.error = failure }
        if state.session?.gone == nil { _ = await transitionOrNil { PackSessions.batchFailed($0, failure) } }
        await goneNow(failure)
    }

    // The pack was deleted, or is not this person's any more: what it had not taken is kept, and the device forgets it.
    private func goneNow(_ failure: PackFailure?) async {
        if ended || state.status == .gone { return }
        ended = true
        clearTimers()
        closeSocket()
        let why = state.session?.gone ?? (failure?.status == 403 ? "forbidden" : "not_found")
        publish {
            $0.status = .gone
            if let failure { $0.error = failure }
            $0.people = []
        }
        notify(.gone(pack: uuid, why: why))
        _ = await keepNow(tell: true)
        // Only once nothing of the person's is left in it: a drop that could not be written leaves the edits waiting.
        if !halted, state.session.map({ $0.dropped.isEmpty && !$0.hasUntaken }) ?? true { try? await store.forget(uuid) }
        finish()
    }

    private func end() {
        ended = true
        clearTimers()
        closeSocket()
        finish()
    }

    // Over for good: whatever is still out is let go of.
    private func finish() {
        if halted { return }
        halted = true
        tasks.values.forEach { $0.cancel() }
        joining.forEach { $0.resume() }
        joining = []
        holding.forEach { $0.resume(returning: state.session != nil) }
        holding = []
    }

    // What the pack would not take, as the person's own version of each item, saved to the library; then let go. One whose version is not
    // kept (the library failed) stays, to be kept later. Under the lock, so no edit lands between reading and letting go.
    private func keepNow(tell: Bool) async -> [PackNotice]? {
        let notices: [PackNotice]? = await lock.run {
            guard !halted, let session = state.session, !session.dropped.isEmpty else { return nil }
            // Each item's version is named for good by its first dropped edit, so keeping it again makes no second record.
            var firstDropped: [String: String] = [:]
            for dropped in session.dropped {
                if let item = dropped.op.text("item"), let id = dropped.id, firstDropped[item] == nil { firstDropped[item] = id }
            }
            let versions = PackSessions.droppedVersions(session).map { version in
                (
                    item: version.uuid,
                    kept: KeptVersion(
                        key: "\(uuid):\(version.uuid):\(firstDropped[version.uuid] ?? "")", kind: version.kind,
                        name: PackSentences.myEditsName(version.name), data: version.data)
                )
            }
            do {
                let outcomes = versions.isEmpty ? [] : try await keeper.keep(uuid, versions.map(\.kept))
                let answered = Set(outcomes.map(\.key))
                let waiting = Set(versions.filter { !answered.contains($0.kept.key) }.map(\.item))
                let letGo = session.dropped.filter { !waiting.contains($0.op.text("item") ?? "") }
                try await commit(session, PackSessions.withoutDropped(session, Set(letGo.compactMap(\.id))))
                let saved = outcomes.compactMap { if case .saved(let saved) = $0 { saved } else { nil } }
                var told: [PackNotice] = []
                if !saved.isEmpty {
                    told.append(.kept(pack: uuid, packName: session.name, saved: saved, reasons: Set(letGo.map(\.reason))))
                }
                for case .nothingToKeep(let key, let reason) in outcomes {
                    told.append(.nothingToKeep(pack: uuid, key: key, reason: reason))
                }
                return told
            } catch {
                return nil
            }
        }
        if tell { notices?.forEach(notify) }
        return notices
    }

    // MARK: - The session

    // Every change to the session: computed on the latest one, written to the device, then shown; a step that gives nothing leaves it as
    // it is. Nil when nothing more may be written.
    @discardableResult
    private func change(_ step: (PackSession?) throws -> PackSession?) async throws -> PackSession? {
        var before: PackSession?
        let after: PackSession? = try await lock.run {
            if ended { return nil }
            before = state.session
            guard let next = try step(before) else { return before }
            try await commit(before, next)
            return next
        }
        if let after { reacted(before, after) }
        return after
    }

    private func transition(_ step: (PackSession) throws -> PackSession?) async throws -> PackSession? {
        if state.session == nil { return nil }
        return try await change { session in
            guard let session else { throw PackSessions.Unreadable() }
            return try step(session)
        }
    }

    // A change whose failure to reach the device is handled by trying again later.
    private func transitionOrNil(_ step: (PackSession) throws -> PackSession?) async -> PackSession? { try? await transition(step) }

    // Under the lock.
    private func commit(_ before: PackSession?, _ after: PackSession) async throws {
        try await store.write(before, after, me: me.id)
        publish {
            $0.session = after
            $0.items = PackSessions.visible(after)
        }
        holding.forEach { $0.resume(returning: true) }
        holding = []
    }

    // What a change means beyond the session: edits the pack would not take while it is open, and the pack gone.
    private func reacted(_ before: PackSession?, _ after: PackSession) {
        if after.gone != nil {
            if before?.gone == nil { launch { await self.goneNow(nil) } }
            return
        }
        let dropped = after.dropped.count - (before?.dropped.count ?? 0)
        if dropped > 0, mode == .open {
            notify(.dropped(pack: uuid, count: dropped, reasons: Set(after.dropped.suffix(dropped).map(\.reason))))
        }
    }

    private func publish(_ change: (inout PackState) -> Void) {
        change(&state)
        onState(self, state)
    }

    // How many of `entries` (an answer's results, a refusal's `taken`, events) say one of this person's edits in `states` was skipped: it
    // reached the pack after what it changed was gone, and changed nothing.
    private static func ownSkipped(_ session: PackSession, _ entries: [JSONObject], _ states: Set<PendingState>) -> Int {
        let ours = Set(session.pending.filter { states.contains($0.state) }.compactMap(\.id))
        if ours.isEmpty { return 0 }
        return entries.count { $0.text("status") == "skipped" && ($0.text("client_op_id").map(ours.contains) ?? false) }
    }

    // MARK: - Work and timers

    // Work of this client's, let go of when it stops for good.
    private func launch(_ body: @escaping @MainActor () async -> Void) {
        if halted { return }
        nextTask += 1
        let id = nextTask
        tasks[id] = Task { [weak self] in
            await body()
            self?.tasks[id] = nil
        }
    }

    private func later(_ timer: Timer, _ milliseconds: Int, _ fire: @escaping @MainActor () -> Void) {
        clear(timer)
        timers[timer] = Task { [weak self, clock] in
            guard (try? await clock.sleep(milliseconds)) != nil, !Task.isCancelled, let self else { return }
            self.timers[timer] = nil
            if timer == .send { self.askedToWait = false }
            self.retrying()
            fire()
        }
        retrying()
    }

    private func clear(_ timer: Timer) {
        timers.removeValue(forKey: timer)?.cancel()
        if timer == .send { askedToWait = false }
        retrying()
    }

    private func clearTimers() { Timer.allCases.forEach(clear) }

    // `stalled` as the timers have it: a send, or a load before sending, waits to be tried again only after a try that failed.
    private func retrying() {
        let waiting = timers[.send] != nil || timers[.load] != nil
        if stalled == waiting { return }
        stalled = waiting
        onStalled()
    }
}
