import Foundation
import Synchronization

/// What is kept between launches so the person stays signed in: the access token, the refresh token (native apps only) and the
/// account it belongs to. The app keeps it in the Keychain, this device only; nothing here assumes how.
public struct StoredSession: Codable, Sendable, Equatable {
    public var accessToken: String
    /// Spent on use: every refresh replaces it, and the replacement must be stored before it is relied on.
    public var refreshToken: String?
    /// When the refresh token stops working (epoch seconds), from the server's `refresh_expires_in`.
    public var refreshExpiresAtEpochSeconds: Int64?
    public var user: ApiUser
    /// When the server last vouched for this account (epoch seconds): a sign-in, a refresh, or an answer to "who is this". Nothing
    /// ends a session by it: a device kept offline stays signed in however long (the owner, 2026-10-28), and the server ends a session
    /// unused for 30 days, which the device hears at its next call.
    public var verifiedAtEpochSeconds: Int64?

    public init(
        accessToken: String, refreshToken: String?, refreshExpiresAtEpochSeconds: Int64?, user: ApiUser,
        verifiedAtEpochSeconds: Int64? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.refreshExpiresAtEpochSeconds = refreshExpiresAtEpochSeconds
        self.user = user
        self.verifiedAtEpochSeconds = verifiedAtEpochSeconds
    }
}

/// Kept in place of a session the server ended, with the `code` it gave, so that a launch in a later process can still say why the
/// person has to sign in again: the session may be ended by a sync the system ran in the background.
public struct EndedSession: Codable, Sendable, Equatable {
    public var code: String?
    public init(code: String? = nil) { self.code = code }
}

/// Where the session is kept. Holds the session or the note of an ended one, never both, so ending a session is one write.
public protocol SessionStore: Sendable {
    func read() async -> StoredSession?
    /// Keeps `session` in place of whatever was kept, a note of an ended session included.
    func write(_ session: StoredSession) async
    /// Forgets the session and any note: the person signed out, and there is nothing to tell them at the next launch.
    func clear() async
    /// Forgets the session and keeps `ended` in its place.
    func end(_ ended: EndedSession) async
    /// The note `end` kept, until a session is written or the store is cleared.
    func ended() async -> EndedSession?
}

/// A store that lives only as long as the process: for tests and previews.
public actor InMemorySessionStore: SessionStore {
    private var session: StoredSession?
    private var note: EndedSession?
    public private(set) var writes = 0

    public init(_ initial: StoredSession? = nil) { session = initial }

    public func read() -> StoredSession? { session }
    public func write(_ session: StoredSession) {
        self.session = session
        note = nil
        writes += 1
    }
    public func clear() {
        session = nil
        note = nil
    }
    public func end(_ ended: EndedSession) {
        session = nil
        note = ended
    }
    public func ended() -> EndedSession? { note }
}

/// Why there is no session.
public enum SignedOutReason: String, Sendable, Equatable {
    /// Nobody has signed in on this device yet, or they signed out.
    case notSignedIn
    /// The server ended the session (a password reset, a sign-out from another device, a suspension, 30 days unused).
    case sessionEnded
}

public enum AuthState: Sendable, Equatable {
    /// The store has not been read yet.
    case unknown
    case signedOut(SignedOutReason, code: String?)
    case signedIn(ApiUser)

    public var user: ApiUser? { if case .signedIn(let user) = self { user } else { nil } }
}

/// A value that changes and can be followed: the current one is always there (`value`), and `values()` yields it and then every
/// change, as a StateFlow does. Each follower has its own stream.
public final class StateStream<Value: Sendable & Equatable>: Sendable {
    private struct State {
        var value: Value
        var followers: [UUID: AsyncStream<Value>.Continuation] = [:]
    }
    private let state: Mutex<State>

    public init(_ value: Value) { state = Mutex(State(value: value)) }

    public var value: Value { state.withLock { $0.value } }

    /// Sets `value`, telling the followers when it is a change. They are told inside the lock, so two sets made at once reach
    /// every follower in the order they were made.
    public func set(_ value: Value) {
        state.withLock { s in
            guard s.value != value else { return }
            s.value = value
            for follower in s.followers.values { follower.yield(value) }
        }
    }

    /// Sets `value` only if the current one is `expected`, and returns what is set now.
    public func set(_ value: Value, ifStill expected: Value) -> Value {
        state.withLock { s in
            guard s.value == expected, s.value != value else { return s.value }
            s.value = value
            for follower in s.followers.values { follower.yield(value) }
            return value
        }
    }

    /// The value now, then every change, newest kept when a follower is behind.
    public func values() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        state.withLock { s in
            s.followers[id] = continuation
            continuation.yield(s.value)
        }
        continuation.onTermination = { [weak self] _ in _ = self?.state.withLock { $0.followers.removeValue(forKey: id) } }
        return stream
    }
}
