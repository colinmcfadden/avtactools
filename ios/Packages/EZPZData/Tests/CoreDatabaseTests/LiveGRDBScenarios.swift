#if os(macOS)
    import CoreJS
    import CoreNetwork
    import CoreSync
    import CoreSyncTesting
    import CoreTesting
    import Foundation
    import Testing

    @testable import CoreDatabase

    /// The scenarios with every device's records in GRDB, against the real Flask routes. Skipped without `EZPZ_LIVE_PYTHON`.
    @Suite(.enabled(if: LiveServer.available, "set EZPZ_LIVE_PYTHON to run the live-server tests"))
    struct LiveGRDBScenarios {
        struct Env: CoreSyncTesting.Env {
            let server: LiveServer
            let email: String

            func client() async throws -> ApiClient {
                let client = ApiClient(
                    base: server.base, transport: URLSessionTransport(), clientInfo: ClientInfo.ios(version: "0.1.0", build: 1)!,
                    sessions: InMemorySessionStore())
                try await server.clearRateLimits()
                _ = try await client.login(email: email, password: LiveServer.password)
                return client
            }

            func device(_ label: String) async throws -> Device {
                Device(label, api: ApiSyncApi(client: try await client()), ids: RandomIds(), store: try AppDatabase().syncStore)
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

        @Test(arguments: ScenarioBook.cases)
        func scenario(_ c: ScenarioCase) async throws {
            let server = try #require(try await LiveServers.shared.server(accessTokenSeconds: 3600))
            let email = "grdb-\(UUID().uuidString.lowercased())@example.com"
            try await server.makeAccount(email, features: ["mission_brief": true])
            try await c.run(Env(server: server, email: email))
        }
    }
#endif
