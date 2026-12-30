import CoreJS
import Foundation
import Synchronization

// A mission pack's live stream (docs/MISSION_PACKS.md §6; the service is backend/realtime/service.py; Android's `PackLive.kt`): everyone
// else's changes to the pack as they are made, and who else has it open. It is only ever a reason to fetch sooner. Every event on it is
// also in `GET …/events`, which a client falls back on whenever the stream is down, so this has to be prompt and never wrong, not reliable.

/// What the live service says, as a client acts on it.
public enum LiveMessage: Sendable {
    /// Access granted. `headSeq` is the pack's newest event: fetch from your own `seq` if it is ahead.
    case welcome(headSeq: Int)
    /// One event, exactly as `GET …/events` gives it.
    case event(seq: Int, JSONObject)
    /// Event `seq` exists but was too large to carry: fetch it.
    case head(seq: Int)
    /// Announcements may have been lost: fetch from your `seq`.
    case resync
    /// Who has the pack open, this socket included: `{session, user_id, name, focus}` each.
    case presence([JSONObject])
    /// The stream is over, whoever ended it: always the last message, and only one.
    case closed(LiveClosed)
}

/// Why a stream ended. `code` is the service's close code (§6), or one of these from this side: 1006 the connection dropped, never
/// opened, or stopped answering pings; 1013 the reader fell 1,000 messages behind; 4401 with `signedOut` the account it was opened for is
/// no longer the one signed in here; or whatever `close` was given.
public struct LiveClosed: Sendable, Equatable {
    /// The reason this side gives when the stream's account is no longer the one signed in; the service never sends it.
    public static let signedOut = "signed_out"

    public var code: Int
    public var reason: String?

    public init(_ code: Int, _ reason: String? = nil) {
        self.code = code
        self.reason = reason
    }

    /// 4404 or 4410: the pack is not this person's to see any more, or it was deleted.
    public var packGone: Bool { code == 4404 || code == 4410 }

    /// Whether to open the stream again later, with growing pauses, polling meanwhile. After every close but these: the pack gone; 4400,
    /// a bad hello, which trying again would repeat; 4403, which the service sends when the API's access check answers 403, and that route
    /// gives 403 only about the account (`feature_disabled`, `affiliation_required`), so the API is asked and its own code says to pause
    /// (the web takes it as the pack gone, which would drop queued edits); and 4401 `signedOut`, which only the account's own next sign-in
    /// ends.
    public var reconnect: Bool { !packGone && code != 4400 && code != 4403 && !(code == 4401 && reason == Self.signedOut) }
}

/// One pack's live stream, open.
public protocol PackLiveConnection: Sendable {
    /// What the service says, in order, ending with one `closed`. For one reader.
    var messages: AsyncStream<LiveMessage> { get }

    /// Tells everyone else what this person has open (nil for nothing). Nothing is sent, and the answer is false, before the welcome,
    /// after the end, and for a focus over 1 KB, which the service would drop without a word. Sending no more than every 100 ms is the
    /// caller's part.
    @discardableResult func presence(_ focus: JSONObject?) -> Bool

    /// Closes the stream; `messages` then ends with `closed`.
    func close(_ code: Int)
}

extension ApiClient {
    /// Opens a pack's live stream at `liveUrl` for `asUser`, who must be the person signed in now. Nil, with nothing opened, when nobody
    /// is signed in or someone else is, when the address is not `ws://` or `wss://`, or when the id is not a pack's.
    ///
    /// The hello, with the access token stored now, is the first frame. Every token the session gets after it is passed on, because the
    /// service checks access again with the last one it was given. When its account is no longer the one signed in here, the stream ends
    /// (4401, `signedOut`), and nobody else's token ever goes on it.
    public func openPackLive(_ liveUrl: String, pack: String, asUser: Int) async -> (any PackLiveConnection)? {
        guard (try? PackPaths.pack(pack)) != nil, let url = URL(string: liveUrl), ["ws", "wss"].contains(url.scheme?.lowercased()),
            url.host() != nil, let session = await storedSession(), session.user.id == asUser
        else { return nil }
        var request = URLRequest(url: url)
        request.setValue(clientInfo.value, forHTTPHeaderField: ClientInfo.header)
        let live = PackLiveSocket(request, pack: pack, user: asUser)
        live.start(token: session.accessToken, following: self)
        return live
    }
}

/// One open stream over URLSession's own WebSocket.
final class PackLiveSocket: NSObject, PackLiveConnection, URLSessionWebSocketDelegate {
    /// As many as the service keeps waiting for one socket before it closes it as too slow (MAX_QUEUE).
    static let maxBuffered = 1000
    /// The largest focus the service passes on (MAX_FOCUS), measured as it measures it (`serviceLength`).
    static let maxFocus = 1024
    static let pingSeconds: Double = 25

    private struct State {
        var ended = false
        var welcomed = false
        var tasks: [Task<Void, Never>] = []
        var session: URLSession?
        var socket: URLSessionWebSocketTask?
    }

    let messages: AsyncStream<LiveMessage>
    private let out: AsyncStream<LiveMessage>.Continuation
    private let request: URLRequest
    private let pack: String
    private let user: Int
    private let state = Mutex(State())

    init(_ request: URLRequest, pack: String, user: Int) {
        self.request = request
        self.pack = pack
        self.user = user
        // Two places more than may wait: the message that is one too many, and the end, which must never be refused for want of room.
        (messages, out) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(Self.maxBuffered + 2))
        super.init()
    }

    func start(token: String, following client: ApiClient) {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 16 * 1024 * 1024
        state.withLock {
            $0.session = session
            $0.socket = socket
        }
        socket.resume()
        // What is sent before the socket opens goes first once it does, so the hello is the first frame whatever comes next.
        send(Self.frame("hello", [("pack", .string(pack)), ("token", .string(token))]))
        let reading = Task { [weak self] in
            while let self, !Task.isCancelled {
                do {
                    guard case .string(let text) = try await socket.receive() else { continue }  // the service sends text only
                    self.heard(text)
                } catch {
                    // The close frame's code comes to the delegate, which may be told a moment after the reader.
                    try? await Task.sleep(for: .milliseconds(200))
                    let code = socket.closeCode
                    self.end(code == .invalid ? LiveClosed(1006) : Self.closed(code.rawValue, socket.closeReason))
                    return
                }
            }
        }
        let pinging = Task { [weak self] in
            while !Task.isCancelled {
                guard (try? await Task.sleep(for: .seconds(Self.pingSeconds))) != nil else { return }
                socket.sendPing { [weak self] error in if error != nil { self?.end(LiveClosed(1006)) } }
            }
        }
        // Every token the session gets while it is this account's; once it is nobody's, or someone else's, the stream ends.
        let following = Task { [weak self, user] in
            var last = token
            for await _ in client.sessionChanges() {
                let now = await client.storedSession()
                guard let self else { return }
                guard let now, now.user.id == user else {
                    self.end(LiveClosed(4401, LiveClosed.signedOut))
                    return
                }
                if now.accessToken != last {
                    self.send(Self.frame("token", [("token", .string(now.accessToken))]))
                    last = now.accessToken
                }
            }
        }
        let late = state.withLock {
            $0.tasks = [reading, pinging, following]
            return $0.ended
        }
        if late { [reading, pinging, following].forEach { $0.cancel() } }
    }

    func presence(_ focus: JSONObject?) -> Bool {
        guard state.withLock({ $0.welcomed && !$0.ended }) else { return false }
        if let focus, Self.serviceLength(focus) > Self.maxFocus { return false }
        send(Self.frame("presence", [("focus", focus.map(JSONTree.object) ?? .null)]))
        return true
    }

    func close(_ code: Int) { end(LiveClosed(code)) }

    private func send(_ text: String) {
        // A send that fails is a socket that is going: the reader hears why.
        state.withLock { $0.ended ? nil : $0.socket }?.send(.string(text)) { _ in }
    }

    private func heard(_ text: String) {
        guard let message = Self.read(text, pack: pack) else { return }
        // Before it is handed over: the reader answers a welcome with its presence at once.
        if case .welcome = message { state.withLock { $0.welcomed = true } }
        let full = state.withLock { state -> Bool in
            guard !state.ended else { return false }
            if case .enqueued(let left) = out.yield(message) { return left <= 1 }
            return true
        }
        if full { end(LiveClosed(1013, "too_slow")) }
    }

    private func end(_ closed: LiveClosed) {
        let was = state.withLock { state -> State? in
            guard !state.ended else { return nil }
            state.ended = true
            out.yield(.closed(closed))
            out.finish()
            defer {
                state.tasks = []
                state.session = nil
                state.socket = nil
            }
            return state
        }
        guard let was else { return }
        was.tasks.forEach { $0.cancel() }
        was.socket?.cancel(with: .normalClosure, reason: nil)
        was.session?.finishTasksAndInvalidate()
    }

    func urlSession(
        _: URLSession, webSocketTask _: URLSessionWebSocketTask, didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        end(Self.closed(code.rawValue, reason))
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if error != nil { end(LiveClosed(1006)) }
    }

    private static func closed(_ code: Int, _ reason: Data?) -> LiveClosed {
        let text = reason.map { String(decoding: $0, as: UTF8.self) }
        return LiveClosed(code, text?.isEmpty == false ? text : nil)
    }

    static func frame(_ type: String, _ fields: [(String, JSONTree)]) -> String {
        JSONTree.object(JSONObject([("type", .string(type))] + fields)).serialized
    }

    /// One frame from the service, or nil for one to pass over: unreadable, for another pack, the `closed` notice (the close frame after
    /// it says the same), or a type this version does not know.
    static func read(_ text: String, pack: String) -> LiveMessage? {
        guard let frame = try? JSONTree.parse(text).objectValue, frame["pack"]?.stringValue == pack else { return nil }
        func whole(_ key: String) -> Int? { frame["\(key)"]?.numberValue.flatMap { Int(exactly: $0.value) } }
        switch frame["type"]?.stringValue {
        case "welcome": return whole("head_seq").map { .welcome(headSeq: $0) }
        case "event":
            guard let seq = whole("seq"), let event = frame["event"]?.objectValue else { return nil }
            return .event(seq: seq, event)
        case "head": return whole("seq").map { .head(seq: $0) }
        case "resync": return .resync
        case "presence": return (frame["people"]?.arrayValue).map { .presence($0.compactMap(\.objectValue)) }
        default: return nil
        }
    }

    /// How long `focus` is as the service measures it: Python's `json.dumps` with no spaces, which writes every character outside
    /// printable ASCII as a six-character `\uXXXX` (a character beyond the BMP as two).
    static func serviceLength(_ focus: JSONObject) -> Int {
        JSONTree.object(focus).serialized.utf16.reduce(0) { $0 + ($1 < 0x7F ? 1 : 6) }
    }
}
