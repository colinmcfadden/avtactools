#if os(macOS)
    import CoreJS
    import CoreNetwork
    import CoreSync
    import CoreSyncTesting
    import CoreTesting
    import Foundation
    import Synchronization
    import Testing

    /// A transport over the real one that drops the answer to some requests *after* the server handled them.
    final class Losing: Transport, Sendable {
        let inner = URLSessionTransport()
        let loses: @Sendable (HTTPRequest) -> Bool
        private let count = Mutex(0)
        var lost: Int { count.withLock { $0 } }

        init(_ loses: @escaping @Sendable (HTTPRequest) -> Bool) { self.loses = loses }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            let response = try await inner.send(request)
            if loses(request),
                count.withLock({ n in
                    n < 1
                        ? {
                            n += 1; return true
                        }() : false
                })
            {
                throw ApiError.network("Connection reset", requestMayHaveBeenSent: true)
            }
            return response
        }
    }

    /// The scenarios against the real server: one account per scenario, a device per client. Mission briefs are ticked for the account
    /// (off for all but admins and testers until launch), so a brief record syncs as the others do.
    struct LiveEnv: Env {
        let server: LiveServer
        let email: String
        let store: @Sendable () -> any SyncStore

        static func make(store: @escaping @Sendable () -> any SyncStore = { InMemorySyncStore() }) async throws -> LiveEnv {
            let server = try #require(try await LiveServers.shared.server(accessTokenSeconds: 3600))
            let email = "sync-\(UUID().uuidString.lowercased())@example.com"
            try await server.makeAccount(email, features: ["mission_brief": true])
            return LiveEnv(server: server, email: email, store: store)
        }

        func client(_ transport: any Transport = URLSessionTransport()) async throws -> ApiClient {
            let client = ApiClient(
                base: server.base, transport: transport, clientInfo: ClientInfo.ios(version: "0.1.0", build: 1)!,
                sessions: InMemorySessionStore())
            try await server.clearRateLimits()
            _ = try await client.login(email: email, password: LiveServer.password)
            return client
        }

        func device(_ label: String) async throws -> Device {
            Device(label, api: ApiSyncApi(client: try await client()), ids: RandomIds(), store: store())
        }

        func flakyDevice(_ label: String, _ loses: @escaping @Sendable (HTTPRequest) -> Bool) async throws -> (Device, Losing) {
            let losing = Losing(loses)
            return (Device(label, api: ApiSyncApi(client: try await client(losing)), ids: RandomIds(), store: store()), losing)
        }

        func serverView() async throws -> [SyncChange] {
            let reader = try await client()
            var out: [SyncChange] = []
            var cursor = 0
            while true {
                let feed = try await reader.changes(since: cursor)
                out += feed.changes
                cursor = feed.cursor
                if !feed.hasMore { return out }
            }
        }
    }

    @Suite(.enabled(if: LiveServer.available, "set EZPZ_LIVE_PYTHON to run the live-server tests"))
    struct LiveSyncScenarios {
        @Test(arguments: ScenarioBook.cases)
        func scenario(_ c: ScenarioCase) async throws { try await c.run(try await LiveEnv.make()) }
    }

    /// What only the real server can say: its idempotency keys really do make a repeated write the same write.
    @Suite(.enabled(if: LiveServer.available, "set EZPZ_LIVE_PYTHON to run the live-server tests"))
    struct LiveSyncFailures {
        let kind = RecordKind.lz

        @Test func aCreateWhoseAnswerWasLostDoesNotMakeASecondRecord() async throws {
            let env = try await LiveEnv.make()
            let (a, lost) = try await env.flakyDevice("A") { $0.method == "POST" && $0.url.path == "/api/lz" }
            let made = try await a.repository.create(kind, name: "HAWK", data: content(kind, "one"))
            #expect(await a.sync().stopped == .offline)
            #expect(lost.lost == 1)
            #expect(try await env.live(kind).count == 1)  // it did reach the server
            #expect(await a.sync().stopped == nil)
            #expect(try await env.live(kind).map(\.name) == ["HAWK"])
            #expect(try await env.live(kind).first?.revision == 1)  // the repeat was the same write
            #expect(try await a.record(kind, made.uuid)?.status == .synced)
        }

        @Test func anUpdateWhoseAnswerWasLostThenEditedAgainSettlesWithoutAConflict() async throws {
            let env = try await LiveEnv.make()
            let (a, lost) = try await env.flakyDevice("A") { $0.method == "PUT" && $0.url.path.hasPrefix("/api/lz/") }
            let made = try await a.repository.create(kind, name: "HAWK", data: content(kind, "one"))
            await a.sync()
            try await a.repository.edit(kind, made.uuid, name: "v2")
            #expect(await a.sync().stopped == .offline)
            try await a.repository.edit(kind, made.uuid, name: "v3")
            let report = await a.sync()
            #expect(lost.lost == 1)
            #expect(report.conflicts.isEmpty)
            #expect(try await env.live(kind).map(\.name) == ["v3"])
            #expect(try await env.live(kind).first?.revision == 3)
        }

        @Test func aDeleteWhoseAnswerWasLostIsRepeatedAndTheRecordStaysDeleted() async throws {
            let env = try await LiveEnv.make()
            let (a, _) = try await env.flakyDevice("A") { $0.method == "DELETE" && $0.url.path.hasPrefix("/api/lz/") }
            let made = try await a.repository.create(kind, name: "HAWK", data: content(kind, "one"))
            await a.sync()
            try await a.repository.delete(kind, made.uuid)
            #expect(await a.sync().stopped == .offline)
            #expect(await a.sync().stopped == nil)
            #expect(try await env.live(kind).isEmpty)
            #expect(try await a.store.transaction { try $0.record(.lz, made.uuid) } == nil)
        }
    }
#endif
