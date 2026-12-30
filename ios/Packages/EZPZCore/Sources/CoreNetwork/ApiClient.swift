import CoreJS
import Foundation

/// How important a call is. Background work waits while heavy server work is in flight (`PriorityGate`).
public enum CallPriority: Sendable { case normal, background }

/// How the client reads the time and waits, so tests can drive both.
public struct ClientClock: Sendable {
    public var now: @Sendable () -> Date
    public var sleep: @Sendable (TimeInterval) async throws -> Void

    public init(now: @escaping @Sendable () -> Date, sleep: @escaping @Sendable (TimeInterval) async throws -> Void) {
        self.now = now
        self.sleep = sleep
    }

    public static let system = ClientClock(now: { Date() }, sleep: { seconds in try await Task.sleep(for: .seconds(seconds)) })
}

/// The answer to a call that succeeded (2xx).
public struct ApiResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public func header(_ name: String) -> String? { HTTPResponse(status: status, headers: headers).header(name) }
}

/// The transport for every call to the server, and the session behind it (Android's `ApiClient`, rule for rule).
///
/// - Every request carries `X-EZPZ-Client` and, where it is needed, the access token.
/// - A request refused because the access token has lapsed or been revoked is retried once with a new one. Many requests failing at
///   once cause **one** refresh, not many.
/// - The server spends a refresh token on use. So the new one is **stored before** anything relies on it, a refresh is never
///   abandoned half-way when the caller goes away (it runs in a task of its own, not a child of the caller's), and a refresh whose
///   answer may have been lost is repeated with the same token for a short while, which the server accepts as a lost response
///   inside its 30 s grace period (`refresh_reuse_detected` otherwise: a copy of a token).
/// - A session the server ended is replaced by a note of why (`EndedSession`), announced on `state`, and raised as
///   `ApiError.sessionEnded`.
/// - Errors are `ApiError`; a body the server did not write (a proxy's error page) is still an `ApiError` with the status.
public actor ApiClient {
    public nonisolated let base: URL
    public nonisolated let clientInfo: ClientInfo
    public nonisolated let priority: PriorityGate
    private let transport: Transport
    private let sessions: SessionStore
    private let clock: ClientClock
    private let refreshTimeout: TimeInterval
    private let stateStream = StateStream<AuthState>(.unknown)
    // Moves on whenever the stored session is replaced, cleared or ended: a refresh changes no `state`, but a pack's live stream has to
    // pass the new token on.
    private let sessionStream = StateStream<Int>(0)

    // One refresh at a time, and an edit of the stored user never between a refresh's write and the call waiting on it.
    private var locked = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(
        base: URL, transport: Transport, clientInfo: ClientInfo, sessions: SessionStore, priority: PriorityGate = PriorityGate(),
        clock: ClientClock = .system, refreshTimeout: TimeInterval = ApiClient.refreshTimeoutSeconds
    ) {
        self.base = base
        self.transport = transport
        self.clientInfo = clientInfo
        self.sessions = sessions
        self.priority = priority
        self.clock = clock
        self.refreshTimeout = refreshTimeout
    }

    /// Who is signed in. `.unknown` until `restore` has read the store.
    public nonisolated var state: AuthState { stateStream.value }

    /// The state now, then every change.
    public nonisolated func states() -> AsyncStream<AuthState> { stateStream.values() }

    /// A tick now, and one each time the stored session changes (a sign-in, a refresh, a sign-out, an ended session): what it is then is
    /// read from the store (`storedSession`), which is written before the tick.
    public nonisolated func sessionChanges() -> AsyncStream<Int> { sessionStream.values() }

    /// Reads the stored session, once in the life of the process; after that it returns the state as it is. The shell asks at launch,
    /// and so does a sync the system starts, in either order or at once: a second read would put back what the first found over what
    /// has happened since (a session the server ended, a refresh's newer user). What it read is set only if nothing else set the state
    /// meanwhile; it takes no lock, so a launch never waits behind a refresh another call has in flight.
    public func restore() async -> AuthState {
        let current = stateStream.value
        if current != .unknown { return current }
        let restored: AuthState
        if let stored = await sessions.read() {
            restored = .signedIn(stored.user)
        } else if let ended = await sessions.ended() {
            restored = .signedOut(.sessionEnded, code: ended.code)
        } else {
            restored = .signedOut(.notSignedIn, code: nil)
        }
        return stateStream.set(restored, ifStill: .unknown)
    }

    /// The session as stored (for the account scope, which needs whose it is).
    public func storedSession() async -> StoredSession? { await sessions.read() }

    /// Replaces the signed-in account's details with what the server just said, under the refresh lock, so it cannot land between a
    /// refresh writing a new session and the call that is waiting on it.
    func updateUser(_ user: ApiUser) async {
        await acquire()
        if var stored = await sessions.read() {  // signed out meanwhile: there is nothing to update
            stored.user = user
            stored.verifiedAtEpochSeconds = nowSeconds()
            await sessions.write(stored)
            stateStream.set(.signedIn(user))
            sessionStream.set(sessionStream.value + 1)
        }
        release()
    }

    private func nowSeconds() -> Int64 { Int64(clock.now().timeIntervalSince1970) }

    // MARK: Sign-in, refresh and sign-out

    public func login(email: String, password: String) async throws -> ApiUser {
        try await signIn("/api/auth/login", .object(["email": .string(email), "password": .string(password)]))
    }

    public func signInWithGoogle(idToken: String) async throws -> ApiUser {
        try await signIn("/api/auth/google", .object(["token": .string(idToken)]))
    }

    private func signIn(_ path: String, _ body: JSONTree) async throws -> ApiUser {
        let response = try await execute(Call("POST", path, body: body, auth: false))
        let tokens: TokenResponse = try decode(response)
        _ = try await store(tokens, previous: nil)
        return tokens.user
    }

    /// Signs out. The device is signed out whatever the network does: the stored session is cleared even if the server cannot be
    /// reached (its copy of this session then lives on until it lapses, and the result says so). True if the server confirmed.
    @discardableResult
    public func logout() async -> Bool {
        var acknowledged = true
        if await sessions.read() != nil {
            do { _ = try await execute(Call("POST", "/api/auth/logout")) } catch { acknowledged = false }
        }
        await sessions.clear()
        stateStream.set(.signedOut(.notSignedIn, code: nil))
        sessionStream.set(sessionStream.value + 1)
        return acknowledged
    }

    /// Swaps the refresh token for a new access token. `failed` is the token whose use was refused: if the stored one has changed,
    /// another call has done the refresh and that result is used. The work runs in a task of its own, so a caller that goes away
    /// does not cut it short: an answer with nowhere to be stored would spend the token for nothing.
    private func refreshAfterRefusal(_ failed: String) async throws -> StoredSession {
        let work = Task { try await self.refreshLocked(failed) }
        return try await work.value
    }

    private func refreshLocked(_ failed: String) async throws -> StoredSession {
        await acquire()
        do {
            let session = try await refreshBody(failed)
            release()
            return session
        } catch {
            release()
            throw error
        }
    }

    private func refreshBody(_ failed: String) async throws -> StoredSession {
        guard let current = await sessions.read() else { throw await noSession() }
        if current.accessToken != failed { return current }
        guard let refresh = current.refreshToken else {
            throw await end("no_refresh_token", "This session has expired. Sign in again.")
        }
        return try await rotate(current, refresh)
    }

    private func rotate(_ current: StoredSession, _ refresh: String) async throws -> StoredSession {
        let started = clock.now()
        var attempt = 0
        while true {
            let outcome: ApiError
            do {
                let raw = try await send(
                    Call(
                        "POST", "/api/auth/refresh", body: .object(["refresh_token": .string(refresh)]), auth: false,
                        timeout: refreshTimeout),
                    accessToken: nil)
                if raw.status == 200 {
                    let tokens: TokenResponse = try decode(ApiResponse(status: raw.status, headers: raw.headers, body: raw.body))
                    return try await store(tokens, previous: current)
                }
                if raw.status == 401 || raw.status == 403 {
                    let error = Self.parseError(raw)
                    throw await end(error.code, error.message)
                }
                throw Self.map(raw)  // a 5xx is repeated below: it may have rotated first
            } catch let error as ApiError {
                switch error.kind {
                case .network(let sent):
                    if !sent { throw error }
                case .server where error.status >= 500:
                    break  // the server may have rotated the token before failing: asked again, like a lost answer
                default:
                    throw error  // the session ended, too many requests, a refusal: final
                }
                outcome = error
            }
            // The answer may have been lost with the token already spent. Asking again with the same token is safe for a short
            // while (the server's grace period); later it would look like theft.
            let wait = Self.retryDelays[min(attempt, Self.retryDelays.count - 1)]
            attempt += 1
            if clock.now().timeIntervalSince(started) + wait > Self.retryWindow { throw outcome }
            try? await clock.sleep(wait)
        }
    }

    private func store(_ tokens: TokenResponse, previous: StoredSession?) async throws -> StoredSession {
        if previous != nil && tokens.refreshToken == nil {
            // A refresh that returns no refresh token cannot be carried on: the old one is spent.
            throw await end("no_refresh_token", "This session has expired. Sign in again.")
        }
        let session = StoredSession(
            accessToken: tokens.accessToken, refreshToken: tokens.refreshToken,
            refreshExpiresAtEpochSeconds: tokens.refreshExpiresIn.map { nowSeconds() + Int64($0) }, user: tokens.user,
            verifiedAtEpochSeconds: nowSeconds())
        await sessions.write(session)  // before anything relies on it
        stateStream.set(.signedIn(tokens.user))
        sessionStream.set(sessionStream.value + 1)
        return session
    }

    /// The server ended the session. The note left in its place is what lets a later launch say so (`restore`).
    private func end(_ code: String?, _ message: String) async -> ApiError {
        await sessions.end(EndedSession(code: code))
        sessionStream.set(sessionStream.value + 1)
        return endedWithoutStoring(.sessionEnded, code, message)
    }

    /// A call that finds no session. If the server ended it, it says so again: calls refused together find the session gone once the
    /// first of them has had the refresh refused, and "not signed in" would wipe the reason the person is about to be shown.
    private func noSession() async -> ApiError {
        guard let ended = await sessions.ended() else {
            return endedWithoutStoring(.notSignedIn, nil, "You are signed out.")
        }
        return endedWithoutStoring(.sessionEnded, ended.code, "This session has expired. Sign in again.")
    }

    private func endedWithoutStoring(_ reason: SignedOutReason, _ code: String?, _ message: String) -> ApiError {
        stateStream.set(.signedOut(reason, code: code))
        return .sessionEnded(reason, code: code, message: message)
    }

    private func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { locked = false } else { waiting.removeFirst().resume() }
    }

    // MARK: One call

    /// A file in a form: the part's `field` name, the file's `name` and its `bytes`.
    public struct FormFile: Sendable {
        public var field: String
        public var name: String
        public var bytes: Data
        public var mediaType = "application/octet-stream"

        public init(field: String, name: String, bytes: Data) {
            self.field = field
            self.name = name
            self.bytes = bytes
        }
    }

    /// What to ask for. The typed endpoints build these.
    public struct Call: Sendable {
        public var method: String
        public var path: String
        public var query: [(String, String)] = []
        public var body: JSONTree?
        /// Text fields of a `multipart/form-data` body, which is how the web sends a saved route; used instead of `body`.
        public var form: [(String, String)]?
        /// A file part of the form, as the web sends a mission's `.msnx` (`msnx`). Only with `form`.
        public var file: FormFile?
        /// More of them in the same form (a mission overlay's pieces).
        public var files: [FormFile] = []
        /// The most an answer may hold; one longer is refused (`too_large`). Nil: no bound.
        public var maxBytes: Int?
        /// Whether the call needs the access token.
        public var auth = true
        public var headers: [(String, String)] = []
        public var priority: CallPriority = .normal
        /// A read timeout other than the client's. Heavy work gets a long one on its own.
        public var timeout: TimeInterval?
        /// The account this call is for. Under any other session it is refused before it is sent (`.otherAccount`).
        public var asUser: Int?

        public init(
            _ method: String, _ path: String, query: [(String, String)] = [], body: JSONTree? = nil, form: [(String, String)]? = nil,
            file: FormFile? = nil, maxBytes: Int? = nil, auth: Bool = true, headers: [(String, String)] = [],
            priority: CallPriority = .normal, timeout: TimeInterval? = nil, asUser: Int? = nil
        ) {
            self.method = method
            self.path = path
            self.query = query
            self.body = body
            self.form = form
            self.file = file
            self.maxBytes = maxBytes
            self.auth = auth
            self.headers = headers
            self.priority = priority
            self.timeout = timeout
            self.asUser = asUser
        }
    }

    public func execute(_ call: Call) async throws -> ApiResponse {
        if call.priority == .background { await priority.whenIdle() }
        let ticket = PriorityPaths.isHeavy(call.path, method: call.method) ? await priority.begin() : nil
        do {
            let raw = call.auth ? try await executeSigned(call) : try await send(call, accessToken: nil)
            if let ticket { await priority.end(ticket) }
            guard (200..<300).contains(raw.status) else { throw Self.map(raw) }
            return ApiResponse(status: raw.status, headers: raw.headers, body: raw.body)
        } catch {
            if let ticket { await priority.end(ticket) }
            throw error
        }
    }

    private func executeSigned(_ call: Call) async throws -> HTTPResponse {
        guard let session = await sessions.read() else { throw await noSession() }
        try checkAccount(call, session)
        let first = try await send(call, accessToken: session.accessToken)
        if !Self.isAuthRefusal(first) { return first }

        // The session found after a refusal may not be the one the call was sent with: someone else can have signed in meanwhile.
        let renewed = try await refreshAfterRefusal(session.accessToken)
        try Task.checkCancellation()  // the refresh is kept either way; a call nobody waits for is not sent again
        try checkAccount(call, renewed)
        let second = try await send(call, accessToken: renewed.accessToken)
        if Self.isAuthRefusal(second) {
            // A token the server has just issued is refused: there is nothing more to try.
            throw await end("unauthorized_after_refresh", "This session has expired. Sign in again.")
        }
        return second
    }

    private func checkAccount(_ call: Call, _ session: StoredSession) throws {
        if let asUser = call.asUser, session.user.id != asUser {
            throw ApiError(
                .otherAccount, status: 0, code: "other_account",
                message: "This was waiting to be sent for another account, which is no longer signed in here.")
        }
    }

    /// 401 is "this token is no good" (expired or revoked), and a 422 carrying `msg` is the token library's way of saying the token
    /// could not be read at all; the cure for both is a new one. But the server also answers 401 for its own reasons, always with a
    /// `code` (a wrong password, "confirm it's you" on a deletion), and a new token would not change those: they go to the caller.
    static func isAuthRefusal(_ raw: HTTPResponse) -> Bool {
        guard raw.status == 401 || raw.status == 422 else { return false }
        let json = parseObject(raw.body)
        if raw.status == 401 { return json?["code"] == nil }
        return json != nil && json?["msg"] != nil && json?["error"] == nil
    }

    private func send(_ call: Call, accessToken: String?) async throws -> HTTPResponse {
        var request = HTTPRequest(
            method: call.method, url: url(call), headers: [], body: nil,
            timeout: call.timeout
                ?? (PriorityPaths.isHeavy(call.path, method: call.method) ? Self.heavyTimeoutSeconds : Self.defaultTimeoutSeconds))
        request.headers.append((ClientInfo.header, clientInfo.value))
        request.headers.append(("Accept", "application/json"))
        if let form = call.form {
            let boundary = "ezpz-" + UUID().uuidString.lowercased()
            request.headers.append(("Content-Type", "multipart/form-data; boundary=\(boundary)"))
            request.body = Self.multipart(form, [call.file].compactMap { $0 } + call.files, boundary: boundary)
        } else if let body = call.body {
            request.headers.append(("Content-Type", "application/json; charset=utf-8"))
            request.body = Data(body.serializedUTF8)
        } else if call.method != "GET" && call.method != "HEAD" {
            request.body = Data()
        }
        for (name, value) in call.headers { request.headers.append((name, value)) }
        if let accessToken { request.headers.append(("Authorization", "Bearer " + accessToken)) }
        let response = try await transport.send(request)
        if let max = call.maxBytes {
            // An error's page (a proxy's, Flask's own 404) may be longer than the answer would have been, and is read for its words.
            let bound = (200..<300).contains(response.status) ? max : Swift.max(max, Self.errorBodyMaxBytes)
            if response.body.count > bound {
                throw ApiError(
                    status: response.status, code: "too_large", message: "An answer of more than the \(bound) bytes it may be.")
            }
        }
        return response
    }

    /// A file the server made, by its own link (which carries its own permission, never the access token), brought to `file`.
    func download(_ path: String, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let request = HTTPRequest(
            method: "GET", url: url(Call("GET", path)), headers: [(ClientInfo.header, clientInfo.value)], body: nil,
            timeout: Self.heavyTimeoutSeconds)
        let raw = try await transport.download(request, to: file, progress: progress)
        guard (200..<300).contains(raw.status) else { throw Self.map(raw) }
    }

    private func url(_ call: Call) -> URL {
        var url = base
        for segment in call.path.split(separator: "/") { url.append(path: String(segment)) }
        guard !call.query.isEmpty, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.percentEncodedQuery = call.query.map { Self.encode($0.0) + "=" + Self.encode($0.1) }.joined(separator: "&")
        return parts.url ?? url
    }

    private static func encode(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private static func multipart(_ form: [(String, String)], _ files: [FormFile], boundary: String) -> Data {
        var data = Data()
        func line(_ text: String) { data.append(Data((text + "\r\n").utf8)) }
        for (name, value) in form {
            line("--" + boundary)
            line("Content-Disposition: form-data; name=\"\(quoted(name))\"")
            line("")
            line(value)
        }
        for file in files {
            line("--" + boundary)
            line("Content-Disposition: form-data; name=\"\(quoted(file.field))\"; filename=\"\(quoted(file.name))\"")
            line("Content-Type: " + file.mediaType)
            line("")
            data.append(file.bytes)
            line("")
        }
        line("--" + boundary + "--")
        return data
    }

    /// A name in a part's header, with what would end the quotes or the line taken out (as OkHttp's form writes it).
    private static func quoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(
            of: "\n", with: "%0A")
    }

    // MARK: Reading answers

    func decode<T: ServerBody>(_ response: ApiResponse) throws -> T {
        do {
            let tree = try JSONTree.parse(utf8: response.body)
            return try T.read(tree)
        } catch {
            throw ApiError(status: response.status, code: "unreadable_response", message: "The server's answer could not be read.")
        }
    }

    struct ErrorBody {
        var code: String?
        var message: String
        var json: JSONObject?
    }

    static func parseError(_ raw: HTTPResponse) -> ErrorBody {
        let json = parseObject(raw.body)
        let message = ["message", "error", "msg"].lazy.compactMap { json?[$0]?.stringValue }.first
        return ErrorBody(code: json?["code"]?.stringValue, message: message ?? "The server answered \(raw.status).", json: json)
    }

    static func map(_ raw: HTTPResponse) -> ApiError {
        let error = parseError(raw)
        if raw.status == 403 && error.code == "affiliation_required" {
            return ApiError(.affiliationRequired, status: 403, code: error.code, message: error.message, body: error.json)
        }
        if raw.status == 409 && error.code == "revision_conflict" {
            return ApiError(
                .revisionConflict, status: 409, code: error.code, message: error.message, body: error.json,
                server: error.json?["server"]?.objectValue ?? JSONObject())
        }
        if raw.status == 429 {
            let after = raw.header("Retry-After").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return ApiError(
                .rateLimited(retryAfterSeconds: after), status: 429, code: "rate_limited", message: error.message, body: error.json)
        }
        return ApiError(status: raw.status, code: error.code, message: error.message, body: error.json)
    }

    static func parseObject(_ data: Data) -> JSONObject? {
        guard !data.isEmpty, let tree = try? JSONTree.parse(utf8: data) else { return nil }
        return tree.objectValue
    }

    // MARK: Settings

    /// The most of an error's body a bounded call reads.
    public static let errorBodyMaxBytes = 64 * 1024

    /// When a refresh's answer may have been lost, ask again with the same token after these pauses. The server treats a repeat
    /// within 30 s as a lost response; past that it would look like a copy of the token and end the session, so the window stops
    /// well inside it.
    public static let retryDelays: [TimeInterval] = [0.5, 1, 2, 4, 8]
    public static let retryWindow: TimeInterval = 20

    /// A refresh gives up on a silent server quickly: the grace period runs from when the server spent the token, so waiting out a
    /// long timeout before asking again would arrive after it.
    public static let refreshTimeoutSeconds: TimeInterval = 8

    /// An analysis, viewshed or export can take the server a long while; its own timeout is 180 s.
    public static let heavyTimeoutSeconds: TimeInterval = 190
    public static let defaultTimeoutSeconds: TimeInterval = 60
}
