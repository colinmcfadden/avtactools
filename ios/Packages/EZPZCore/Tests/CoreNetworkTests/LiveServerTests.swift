#if os(macOS)
    import CoreJS
    import CoreTesting
    import Foundation
    import Synchronization
    import Testing

    @testable import CoreNetwork

    /// A transport over the real one that drops the answer to some requests *after* the server has handled them.
    final class LosingTransport: Transport, Sendable {
        let inner = URLSessionTransport()
        let loses: @Sendable (HTTPRequest) -> Bool
        let times: Int
        let onLost: (@Sendable () async throws -> Void)?
        private let count = Mutex(0)
        var lost: Int { count.withLock { $0 } }

        init(times: Int = 1, onLost: (@Sendable () async throws -> Void)? = nil, _ loses: @escaping @Sendable (HTTPRequest) -> Bool) {
            self.loses = loses
            self.times = times
            self.onLost = onLost
        }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            let response = try await inner.send(request)
            if loses(request),
                count.withLock({ n in
                    n < times
                        ? {
                            n += 1; return true
                        }() : false
                })
            {
                try await onLost?()
                throw ApiError.network("Connection reset", requestMayHaveBeenSent: true)
            }
            return response
        }
    }

    /// The client against the real Flask routes (`backend/tests/live_server.py`), as Android's `LiveServerTest` and `LiveAccountTest`:
    /// where a refresh token, spent on use, can actually be lost. Access tokens live two seconds, so a lapse and its refresh are real.
    /// Skipped without `EZPZ_LIVE_PYTHON`.
    // One at a time: a test that ages spent refresh tokens ages every account's on the shared server.
    @Suite(.serialized, .enabled(if: LiveServer.available, "set EZPZ_LIVE_PYTHON to run the live-server tests"))
    struct LiveServerTests {
        func live() async throws -> LiveServer { try #require(try await LiveServers.shared.server(accessTokenSeconds: 2)) }

        func newAccount(approved: Bool = true) async throws -> String {
            let email = "pilot-\(UUID().uuidString.lowercased())@example.com"
            try await live().makeAccount(email, approved: approved)
            return email
        }

        func client(_ store: any SessionStore = InMemorySessionStore(), transport: (any Transport)? = nil) async throws -> ApiClient {
            let live = try await live()
            try await live.clearRateLimits()
            return ApiClient(
                base: live.base, transport: transport ?? URLSessionTransport(), clientInfo: ClientInfo.ios(version: "0.1.0", build: 1)!,
                sessions: store)
        }

        func lapse() async throws { try await Task.sleep(for: .milliseconds(2_600)) }  // past the two-second access token

        @Test func signInSaveEditConflictDeleteAndTheChangeFeed() async throws {
            let email = try await newAccount()
            let api = try await client()
            let user = try await api.login(email: email, password: LiveServer.password)
            #expect(user.email == email)
            let diagram = JSONObject([("schema", .number(2)), ("note", .string("live"))])
            let saved = try await api.createLz(name: "HAWK", lzData: diagram, clientUuid: UUID().uuidString.lowercased())
            #expect(saved.created)
            let edited = try await api.updateLz(id: saved.value.id, baseRevision: saved.value.revision, name: "HAWK 2")
            #expect(edited.revision == 2)
            let stale = await #expect(throws: ApiError.self) {
                try await api.updateLz(id: saved.value.id, baseRevision: 1, name: "late")
            }
            #expect(stale?.kind == .revisionConflict)
            #expect(stale?.server?["name"]?.stringValue == "HAWK 2")
            let feed = try await api.changes(since: 0)
            #expect(feed.changes.map(\.name) == ["HAWK 2"])
            try await api.deleteLz(id: saved.value.id, baseRevision: 2)
            let after = try await api.changes(since: feed.cursor)
            #expect(after.changes.first?.deleted == true)
        }

        @Test func thePublicConfigNeedsNoToken() async throws {
            let config = try await client().config()
            #expect(config.servedApiMajors != nil)
            #expect(ApiSupport.parse("1 2")!.standing(with: config.servedApiMajors) == .supported)
        }

        @Test func aLapsedTokenIsRefreshedAndTheCallCarriesOn() async throws {
            let email = try await newAccount()
            let store = InMemorySessionStore()
            let api = try await client(store)
            _ = try await api.login(email: email, password: LiveServer.password)
            let before = try #require(await store.read())
            try await lapse()
            #expect(try await api.listLzs().isEmpty)
            #expect(await store.read()?.refreshToken != before.refreshToken)
        }

        @Test func aRefreshWhoseAnswerWasLostIsRepeatedAndTheServerAcceptsTheRepeat() async throws {
            let email = try await newAccount()
            let store = InMemorySessionStore()
            let loser = LosingTransport { $0.url.path == "/api/auth/refresh" }
            let api = try await client(store, transport: loser)
            _ = try await api.login(email: email, password: LiveServer.password)
            let before = try #require(await store.read())

            try await lapse()
            #expect(try await api.listLzs().isEmpty)  // the answer was lost once; the repeat worked
            #expect(loser.lost == 1)
            let after = try #require(await store.read())
            #expect(after.refreshToken != before.refreshToken)
            #expect(try await api.deviceSessions().count == 1)

            try await lapse()  // and the new token is a real one: it rotates again
            #expect(try await api.listLzs().isEmpty)
            #expect(await store.read()?.refreshToken != after.refreshToken)
        }

        @Test func aRefreshRepeatedAfterTheGracePeriodIsReadAsTheftAndTheSessionEnds() async throws {
            let email = try await newAccount()
            let store = InMemorySessionStore()
            let live = try await live()
            let loser = LosingTransport(onLost: { try await live.ageSpentRefreshTokens(120) }) { $0.url.path == "/api/auth/refresh" }
            let api = try await client(store, transport: loser)
            _ = try await api.login(email: email, password: LiveServer.password)

            try await lapse()
            let error = await #expect(throws: ApiError.self) { try await api.listLzs() }
            #expect(error?.isSessionEnded == true)
            #expect(error?.code == "refresh_reuse_detected")
            #expect(await store.read() == nil)
            #expect(api.state == .signedOut(.sessionEnded, code: "refresh_reuse_detected"))

            _ = try await api.login(email: email, password: LiveServer.password)  // the account is fine
            #expect(try await api.listLzs().isEmpty)
        }

        @Test func signingADeviceOutFromAnotherEndsItAtOnce() async throws {
            let email = try await newAccount()
            let storeB = InMemorySessionStore()
            let a = try await client()
            let b = try await client(storeB)
            _ = try await a.login(email: email, password: LiveServer.password)
            _ = try await b.login(email: email, password: LiveServer.password)
            let devices = try await a.deviceSessions()
            #expect(devices.count == 2)
            #expect(devices.count(where: \.current) == 1)
            try await a.revokeSession(id: try #require(devices.first { !$0.current }).id)

            let error = await #expect(throws: ApiError.self) { try await b.listLzs() }
            #expect(error?.isSessionEnded == true)
            #expect(await storeB.read() == nil)
            #expect(try await a.listLzs().isEmpty)  // A is unaffected
        }

        @Test func aWriteRepeatedWithTheSameKeyIsAnsweredNotRefused() async throws {
            let email = try await newAccount()
            let api = try await client()
            _ = try await api.login(email: email, password: LiveServer.password)
            let diagram = JSONObject([("schema", .number(2))])
            let saved = try await api.createLz(name: "HAWK", lzData: diagram, clientUuid: UUID().uuidString.lowercased())
            let first = try await api.updateLz(id: saved.value.id, baseRevision: 1, name: "v2", idempotencyKey: "same-key")
            let again = try await api.updateLz(id: saved.value.id, baseRevision: 1, name: "v2", idempotencyKey: "same-key")
            #expect(first.revision == 2)
            #expect(again.revision == 2)
        }

        @Test func anAccountOutsideTheGateCanSignInButNothingElse() async throws {
            let email = try await newAccount(approved: false)
            let api = try await client()
            #expect(try await api.login(email: email, password: LiveServer.password).accessOk == false)
            let error = await #expect(throws: ApiError.self) { try await api.listLzs() }
            #expect(error?.kind == .affiliationRequired)
            #expect(try await api.refreshUser().email == email)  // asking who this is works at the gate
        }

        @Test func aWrongPasswordIsRefusedAndDoesNotTouchASignedInSession() async throws {
            let email = try await newAccount()
            let store = InMemorySessionStore()
            let api = try await client(store)
            _ = try await api.login(email: email, password: LiveServer.password)
            let before = await store.read()
            let error = await #expect(throws: ApiError.self) { try await api.login(email: email, password: "not the password at all") }
            #expect(error?.code == "invalid_credentials")
            #expect(await store.read() == before)
            #expect(try await api.listLzs().isEmpty)
        }

        @Test func signUpVerifySignInAndClearTheGateWithAMilAddress() async throws {
            let live = try await live()
            let email = "new-\(UUID().uuidString.lowercased())@example.com"
            let api = try await client()
            #expect(try await api.register(name: "New Pilot", email: email).requiresVerification)

            await #expect(throws: ApiError.self) { try await api.login(email: email, password: "a guessed flight password") }
            let badLink = await #expect(throws: ApiError.self) {
                try await api.verifyEmail(token: "not-the-link", password: LiveServer.password)
            }
            #expect(badLink?.code == "invalid_token")
            #expect(try await api.verifyEmail(token: live.emailed("verify", to: email), password: LiveServer.password).status == "success")

            let user = try await api.login(email: email, password: LiveServer.password)
            #expect(!user.accessOk, "a new account is outside the gate until it proves it is military or is approved")
            let held = await #expect(throws: ApiError.self) { try await api.listLzs() }
            #expect(held?.kind == .affiliationRequired)

            await #expect(throws: ApiError.self) { try await api.requestMilCode(email: "pilot@example.com") }
            #expect(try await api.requestMilCode(email: "new.pilot@example.mil").status == "success")
            let wrong = await #expect(throws: ApiError.self) { try await api.verifyMilCode("00000000") }
            #expect(wrong?.code == "invalid_code")
            let cleared = try await api.verifyMilCode(live.emailed("mil"))
            #expect(cleared.accessOk)
            #expect(api.state.user?.accessOk == true)
            #expect(try await api.listLzs().isEmpty)  // through the gate, with the same token
        }

        @Test func aForgottenPasswordIsResetByTheLinkWhichEndsTheOpenSessions() async throws {
            let live = try await live()
            let email = try await newAccount()
            let oldDevice = try await client()
            _ = try await oldDevice.login(email: email, password: LiveServer.password)
            let api = try await client()
            let nobody = try await api.forgotPassword(email: "nobody-\(UUID().uuidString.lowercased())@example.com")
            let somebody = try await api.forgotPassword(email: email)
            #expect(nobody.message == somebody.message)  // an address nobody has is answered as one that exists
            let link = try await live.emailed("reset", to: email)
            await #expect(throws: ApiError.self) { try await api.resetPassword(token: link, password: "short") }
            #expect(try await api.resetPassword(token: link, password: "a brand new flight password").status == "success")
            #expect(try await client().login(email: email, password: "a brand new flight password").email == email)
            let ended = await #expect(throws: ApiError.self) { try await oldDevice.me() }
            #expect(ended?.isSessionEnded == true)
        }
    }
#endif
