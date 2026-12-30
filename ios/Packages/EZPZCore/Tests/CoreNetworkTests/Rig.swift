import CoreJS
import CoreTesting
import Foundation
import Synchronization

@testable import CoreNetwork

/// The responses recorded from the real server (`contracts/fixtures/network/responses.json`), by name.
enum Recorded {
    struct Entry {
        let name: String
        let method: String
        let path: String
        let status: Int
        let headers: [String: String]
        let body: JSONTree?
    }

    static let all: [Entry] = {
        let file = try! Fixtures.load("network/responses.json")
        return file["responses"]!.arrayValue!.map { tree in
            let o = tree.objectValue!
            var headers: [String: String] = [:]
            for entry in o["headers"]?.objectValue ?? JSONObject() { headers[entry.key] = entry.value.stringValue }
            return Entry(
                name: o["name"]!.stringValue!, method: o["method"]!.stringValue!, path: o["path"]!.stringValue!,
                status: Int(o["status"]!.numberValue!.value), headers: headers, body: o["body"])
        }
    }()

    static func entry(_ name: String) -> Entry {
        guard let found = all.first(where: { $0.name == name }) else { fatalError("no recorded response \(name)") }
        return found
    }

    static func body(_ name: String) -> JSONTree { entry(name).body! }

    /// The recorded answer, as the transport would bring it.
    static func response(_ name: String) -> HTTPResponse {
        let e = entry(name)
        let bytes = e.body.map { Data($0.serializedUTF8) } ?? Data()
        return HTTPResponse(status: e.status, headers: e.headers.merging(["Content-Type": "application/json"]) { a, _ in a }, body: bytes)
    }

    static func user() -> ApiUser { try! ApiUser.read(body("me")) }
}

/// A transport that answers with a script, and keeps every request it was sent.
final class ScriptedTransport: Transport, Sendable {
    typealias Handler = @Sendable (HTTPRequest) async throws -> HTTPResponse
    private let handler: Mutex<Handler>
    private let log = Mutex<[HTTPRequest]>([])

    init(_ handler: @escaping Handler = { _ in HTTPResponse(status: 500) }) { self.handler = Mutex(handler) }

    func serve(_ handler: @escaping Handler) { self.handler.withLock { $0 = handler } }

    var requests: [HTTPRequest] { log.withLock { $0 } }

    func requests(to path: String) -> [HTTPRequest] { requests.filter { $0.url.path == path } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        log.withLock { $0.append(request) }
        let handler = self.handler.withLock { $0 }
        return try await handler(request)
    }
}

extension HTTPRequest {
    var path: String { url.path }
    var bearer: String? { header("Authorization").map { String($0.dropFirst("Bearer ".count)) } }
    var text: String { String(decoding: body ?? Data(), as: UTF8.self) }
    var json: JSONTree? { body.flatMap { try? JSONTree.parse(utf8: $0) } }
    var query: [String: String] {
        var out: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { out[item.name] = item.value }
        return out
    }
}

/// A session store that says what was done to it, in order.
actor RecordingSessionStore: SessionStore {
    private(set) var current: StoredSession?
    private(set) var note: EndedSession?
    private(set) var events: [String] = []

    init(_ initial: StoredSession?) { current = initial }

    func read() -> StoredSession? { current }
    func write(_ session: StoredSession) {
        current = session
        note = nil
        events.append("write \(session.accessToken)/\(session.refreshToken ?? "-")")
    }
    func clear() {
        current = nil
        note = nil
        events.append("clear")
    }
    func end(_ ended: EndedSession) {
        current = nil
        note = ended
        events.append("end \(ended.code ?? "-")")
    }
    func ended() -> EndedSession? { note }
}

/// Virtual time: a wait moves the clock on at once.
final class VirtualClock: Sendable {
    private let seconds = Mutex<Double>(0)
    var elapsed: Double { seconds.withLock { $0 } }
    var clock: ClientClock {
        ClientClock(
            now: { [self] in Date(timeIntervalSince1970: 1_800_000_000 + elapsed) },
            sleep: { [self] wait in self.seconds.withLock { $0 += wait } })
    }
}

struct Rig {
    let transport: ScriptedTransport
    let store: RecordingSessionStore
    let client: ApiClient
    let time: VirtualClock

    init(signedIn: Bool = true, session: StoredSession? = Rig.session()) {
        transport = ScriptedTransport()
        store = RecordingSessionStore(signedIn ? session : nil)
        time = VirtualClock()
        client = ApiClient(
            base: URL(string: "https://api.example.test/")!, transport: transport, clientInfo: ClientInfo.ios(version: "0.1.0", build: 7)!,
            sessions: store, clock: time.clock)
    }

    static func session(_ access: String = "access-1", _ refresh: String? = "refresh-1") -> StoredSession {
        StoredSession(accessToken: access, refreshToken: refresh, refreshExpiresAtEpochSeconds: nil, user: Recorded.user())
    }

    static func json(_ status: Int, _ text: String, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a }, body: Data(text.utf8))
    }

    static let expired = json(401, #"{"msg": "Token has expired"}"#)

    /// The server's answer to a refresh, with the account from the recorded sign-in.
    static func refreshed(_ access: String, _ refresh: String?) -> HTTPResponse {
        var body = Recorded.body("refresh").objectValue!.setting("access_token", .string(access))
        body = refresh.map { body.setting("refresh_token", .string($0)) } ?? body.removing("refresh_token")
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data(JSONTree.object(body).serializedUTF8))
    }

    static func lost() -> ApiError { .network("Connection reset", requestMayHaveBeenSent: true) }
    static func refused() -> ApiError { .network("Connection refused", requestMayHaveBeenSent: false) }
}
