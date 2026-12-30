import CoreJS
import CoreNetwork
import Foundation

/// Where an open pack stands with the server.
public enum PackStatus: Sendable {
    /// Nothing to show yet: the device holds no copy of the pack and the server has not answered.
    case loading
    /// The device's own copy, which can be read and edited; the server has not answered yet (no signal, or it is down).
    case offline
    /// In step with the server, asking it every few seconds what is new: there is no live stream, or it is down.
    case polling
    /// In step with the server, which tells it of every change as it is made.
    case live
    /// It could not be loaded and the device has no copy: tried again by itself, less often the longer it fails.
    case error
    /// Stopped for the account's sake, not the pack's: signed out, someone else signed in, not through the `.mil` gate, or Mission Packs
    /// turned off for this person. Every edit waits, whole, until the account can send it (owner decision, 2026-10-08).
    case paused
    /// Deleted, or no longer this person's to see. Edits it had not taken are kept in the library.
    case gone
}

/// One open pack as the screens see it. `items` is what the person sees, their own edits included, in order (each one's `data` is the
/// session's own instance, so a screen can tell cheaply whether it changed). `people` is who has it open, as the live stream says;
/// `error` is why it last could not be loaded or followed.
public struct PackState: Sendable {
    public var uuid: String
    public var status: PackStatus
    public var session: PackSession?
    public var items: [PackItemView]
    public var people: [JSONObject]
    public var error: PackFailure?

    public init(
        uuid: String, status: PackStatus = .loading, session: PackSession? = nil, items: [PackItemView] = [], people: [JSONObject] = [],
        error: PackFailure? = nil
    ) {
        self.uuid = uuid
        self.status = status
        self.session = session
        self.items = items
        self.people = people
        self.error = error
    }

    /// The item as the person sees it, or nil when it is not there (or deleted).
    public func item(_ uuid: String) -> PackItemView? { items.first { $0.uuid == uuid } }

    /// Finished, or this person may only view it: nothing they change is taken.
    public var readOnly: Bool { session?.readOnly == true }
}

/// How often the client asks, in milliseconds: `poll` for what is new when there is no live stream; `presence` at most between two of
/// this person's presence frames; `retry` the pauses before a load, a send or the stream is tried again, the last repeated; `eventsPage`
/// how many events one page of the log asks for (the server gives 500 at most).
public struct PackTiming: Sendable {
    public var poll: Int
    public var presence: Int
    public var retry: [Int]
    public var eventsPage: Int

    public init(poll: Int = 3000, presence: Int = 100, retry: [Int] = [1000, 2000, 5000, 10_000, 30_000], eventsPage: Int = 500) {
        self.poll = poll
        self.presence = presence
        self.retry = retry
        self.eventsPage = eventsPage
    }

    /// The pause before try `attempt` (0 for the first retry).
    public func pause(_ attempt: Int) -> Int { retry.isEmpty ? 30_000 : retry[min(attempt, retry.count - 1)] }
}

/// What the packs ask of time: the device's own in the app, a clock a test moves by hand in the tests.
public struct PackClock: Sendable {
    public var sleep: @MainActor @Sendable (_ milliseconds: Int) async throws -> Void
    /// Milliseconds since 1970.
    public var now: @Sendable () -> Int

    public init(sleep: @escaping @MainActor @Sendable (Int) async throws -> Void, now: @escaping @Sendable () -> Int) {
        self.sleep = sleep
        self.now = now
    }

    public static let system = PackClock(
        sleep: { try await Task.sleep(for: .milliseconds($0)) }, now: { Int(Date().timeIntervalSince1970 * 1000) })
}

/// The person signed in, as the packs know them: their id, and the name the history gives their changes.
public struct PackUser: Sendable, Equatable {
    public var id: Int
    public var name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

/// What happened to a pack that the person should hear about, whichever screen they are on. Never the server's own words.
public enum PackNotice: Sendable, Equatable {
    /// While the pack is open, it would not take `count` of the person's edits (`reasons`: `pack_finished`, `read_only`, `gone`, …).
    case dropped(pack: String, count: Int, reasons: Set<String>)
    /// The person's own version of the items the pack would not take their edits to was saved to their library.
    case kept(pack: String, packName: String?, saved: [KeptOutcome.Saved], reasons: Set<String>)
    /// A version the pack would not take had nothing to keep (`reason`: `empty_point_set`).
    case nothingToKeep(pack: String, key: String, reason: String)
    /// `count` of the person's edits reached the pack after what they changed was gone, and changed nothing.
    case ownSkipped(pack: String, count: Int)
    /// The pack was deleted or is no longer the person's to see (`why`: `not_found`, `forbidden`, `removed`).
    case gone(pack: String, why: String)
    /// Sending and following stopped for the account's sake; nothing was dropped.
    case paused(pack: String, code: String)
    /// A change made in an editor was put back to the pack's version, because the pack would not take it, or nothing was made
    /// (`localId` nil: a new item the pack refused). Said by the editors joined to the open pack, never by the engine.
    case refused(pack: String, localId: String?, reason: String)
    /// The item open in an editor left it: someone removed it, the pack is gone, or the pack is no longer the open one. `kept` is what
    /// was made of a change here that had not been sent. Said by the editors joined to the open pack, never by the engine.
    case itemRemoved(pack: String, localId: String, name: String, kept: KeptOutcome.Saved?)

    public var pack: String {
        switch self {
        case .dropped(let pack, _, _), .kept(let pack, _, _, _), .nothingToKeep(let pack, _, _), .ownSkipped(let pack, _),
            .gone(let pack, _), .paused(let pack, _), .refused(let pack, _, _), .itemRemoved(let pack, _, _, _):
            pack
        }
    }
}

/// A value that changes on the main actor and can be followed: the current one is always there, and `values()` yields it and then the
/// newest each time it changes. Unlike `StateStream` it compares nothing: a pack's state can be megabytes.
@MainActor
public final class Relay<Value: Sendable> {
    private var followers: [Int: AsyncStream<Value>.Continuation] = [:]
    private var next = 0
    private var told: [(Value) -> Void] = []
    public private(set) var value: Value

    public init(_ value: Value) { self.value = value }

    /// Calls `body` with each new value as it is set, before anything else runs, for as long as this is held.
    public func onChange(_ body: @escaping (Value) -> Void) { told.append(body) }

    public func set(_ value: Value) {
        self.value = value
        for tell in told { tell(value) }
        for follower in followers.values { follower.yield(value) }
    }

    /// The value now, then the newest after each change: a follower that is behind misses what was replaced meanwhile.
    public func values() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        next += 1
        let id = next
        followers[id] = continuation
        continuation.yield(value)
        continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.followers[id] = nil } }
        return stream
    }
}

/// Things said once, to whoever is listening then, in order.
@MainActor
public final class Announcer<Value: Sendable> {
    private var listeners: [Int: AsyncStream<Value>.Continuation] = [:]
    private var next = 0

    public init() {}

    public func say(_ value: Value) { for listener in listeners.values { listener.yield(value) } }

    public func values() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(64))
        next += 1
        let id = next
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.listeners[id] = nil } }
        return stream
    }
}
