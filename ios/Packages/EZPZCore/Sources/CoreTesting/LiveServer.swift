#if os(macOS)
    import CoreJS
    import Foundation
    import Synchronization

    /// The real Flask server (`backend/tests/live_server.py`) in a child process, for tests that want the actual routes and token rotation
    /// behind a real socket, as Android's `LiveServer`. Needs a Python with the server's packages: set `EZPZ_LIVE_PYTHON` to it. Without
    /// it, `start` returns nil and the tests that use it are skipped.
    public final class LiveServer: Sendable {
        public static let password = "a secure flight password"

        /// True when the live tests can run here.
        public static var available: Bool { !(ProcessInfo.processInfo.environment["EZPZ_LIVE_PYTHON"] ?? "").isEmpty }

        let process: Process
        public let port: Int
        public var base: URL { URL(string: "http://127.0.0.1:\(port)/")! }

        private init(process: Process, port: Int) {
            self.process = process
            self.port = port
        }

        /// Starts a server whose access tokens live `accessTokenSeconds`.
        public static func start(accessTokenSeconds: Int = 2) throws -> LiveServer? {
            guard let python = ProcessInfo.processInfo.environment["EZPZ_LIVE_PYTHON"], !python.isEmpty else { return nil }
            let backend = Fixtures.repositoryRoot.appending(path: "backend")
            let script = backend.appending(path: "tests/live_server.py")
            guard FileManager.default.fileExists(atPath: script.path) else { throw LiveServerError("no live server at \(script.path)") }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = ["-B", script.path]
            process.currentDirectoryURL = backend
            var env = ProcessInfo.processInfo.environment
            env["EZPZ_ACCESS_TOKEN_SECONDS"] = String(accessTokenSeconds)
            env["PYTHONUNBUFFERED"] = "1"
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            // A developer's own setting would hand every pack a live stream that is not running here.
            env.removeValue(forKey: "REALTIME_PUBLIC_URL")
            process.environment = env
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            let found = Mutex<(port: Int?, output: String, ended: Bool)>((nil, "", false))
            let ready = DispatchSemaphore(value: 0)
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    if found.withLock({ s in
                        let first = !s.ended && s.port == nil; s.ended = true; return first
                    }) {
                        ready.signal()
                    }
                    return
                }
                let signal = found.withLock { s -> Bool in
                    s.output += String(decoding: data, as: UTF8.self)
                    guard s.port == nil else { return false }
                    for line in s.output.split(separator: "\n") where line.hasPrefix("READY ") {
                        s.port = Int(line.dropFirst("READY ".count).trimmingCharacters(in: .whitespaces))
                        return s.port != nil
                    }
                    return false
                }
                if signal { ready.signal() }
            }
            try process.run()
            if ready.wait(timeout: .now() + 90) == .timedOut || found.withLock({ $0.port }) == nil {
                process.terminate()
                throw LiveServerError("The live server did not start:\n\(found.withLock { $0.output })")
            }
            return LiveServer(process: process, port: found.withLock { $0.port }!)
        }

        @discardableResult
        private func post(_ path: String, _ body: JSONTree) async throws -> JSONTree {
            var request = URLRequest(url: base.appending(path: path))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(body.serializedUTF8)
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                throw LiveServerError("POST \(path) answered \(status): \(String(decoding: data, as: UTF8.self))")
            }
            return (try? JSONTree.parse(utf8: data)) ?? .null
        }

        /// A verified account, and its id. `approved` false leaves it outside the `.mil` / approval gate; `features` are its
        /// entitlements as an admin would store them.
        @discardableResult
        public func makeAccount(
            _ email: String, password: String = LiveServer.password, approved: Bool = true, features: [String: Bool]? = nil,
            name: String? = nil
        ) async throws -> Int {
            var pairs: [(String, JSONTree)] = [("email", .string(email)), ("password", .string(password)), ("approved", .bool(approved))]
            if let features {
                pairs.append(("features", .object(JSONObject(features.sorted { $0.key < $1.key }.map { ($0.key, .bool($0.value)) }))))
            }
            if let name { pairs.append(("name", .string(name))) }
            let answer = try await post("__test__/account", .object(JSONObject(pairs)))
            return Int(answer["id"]?.numberValue?.value ?? -1)
        }

        /// The newest secret the real routes "emailed": a link token for `kind` `verify` or `reset` sent to `to`, or a `.mil` code (`mil`).
        public func emailed(_ kind: String, to: String = "") async throws -> String {
            var parts = URLComponents(url: base.appending(path: "__test__/email"), resolvingAgainstBaseURL: false)!
            parts.queryItems = [URLQueryItem(name: "kind", value: kind), URLQueryItem(name: "to", value: to)]
            let (data, response) = try await URLSession.shared.data(from: parts.url!)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let secret = (try? JSONTree.parse(utf8: data))?["secret"]?.stringValue
            else { throw LiveServerError("nothing was emailed (\(kind), \(to))") }
            return secret
        }

        /// Forgets the sign-in rate limiter's counts: every client in a test comes from one address.
        public func clearRateLimits() async throws { try await post("__test__/clear-rate-limits", .object([:])) }

        /// Moves every spent refresh token this many seconds into the past: time passing, for the 30 s grace period.
        /// Moves every spent refresh token on the server `seconds` into the past: every account's, so a suite that calls it runs its
        /// tests one at a time (`.serialized`), or it ages another test's token past the grace period mid-refresh.
        public func ageSpentRefreshTokens(_ seconds: Int) async throws {
            try await post("__test__/age-refresh", .object(JSONObject([("seconds", .number(JSONNumber(Double(seconds))))])))
        }

        public func stop() async {
            _ = try? await post("__test__/stop", .object([:]))
            for _ in 0..<50 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            if process.isRunning { process.terminate() }
        }
    }

    /// One server per token lifetime for the whole test run, started when first asked for and stopped when the run ends.
    public actor LiveServers {
        public static let shared = LiveServers()
        private var started: [Int: Task<LiveServer?, Error>] = [:]

        public func server(accessTokenSeconds: Int) async throws -> LiveServer? {
            if let task = started[accessTokenSeconds] { return try await task.value }
            let task = Task { try LiveServer.start(accessTokenSeconds: accessTokenSeconds) }
            started[accessTokenSeconds] = task
            let server = try await task.value
            if let server { LiveServer.running.withLock { $0.append(server.process) } }
            return server
        }
    }

    extension LiveServer {
        static let running: Mutex<[Process]> = {
            atexit { LiveServer.running.withLock { $0.forEach { $0.terminate() } } }
            return Mutex([])
        }()
    }

    public struct LiveServerError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }
#endif
