import CoreJS
import Foundation
import Synchronization
import Testing

@testable import CoreNetwork

/// The session rules (AGENTS.md §17, *The API client*), as Android's `ApiClientAuthTest` holds them. The server spends a refresh
/// token each time it is used, so each of these is a way not to lose one.
struct ApiClientAuthTests {
    @Test func aSignedCallCarriesTheTokenAndTheClientHeader() async throws {
        let rig = Rig()
        rig.transport.serve { _ in Recorded.response("lz: list") }
        _ = try await rig.client.listLzs()
        let request = try #require(rig.transport.requests.first)
        #expect(request.bearer == "access-1")
        #expect(request.header("X-EZPZ-Client") == "ios/0.1.0 (7)")
        #expect(request.url.absoluteString == "https://api.example.test/api/lz")
    }

    @Test func theAccountFlowsBeforeSignInCarryNoToken() async throws {
        let rig = Rig()
        rig.transport.serve { _ in Recorded.response("forgot-password") }
        _ = try await rig.client.forgotPassword(email: "pilot@example.test")
        #expect(rig.transport.requests.first?.header("Authorization") == nil)
        #expect(rig.transport.requests.first?.json?["email"]?.stringValue == "pilot@example.test")
    }

    @Test func signingInStoresTheSessionBeforeSayingSo() async throws {
        let rig = Rig(signedIn: false)
        rig.transport.serve { _ in Recorded.response("login: android") }
        let user = try await rig.client.login(email: "a@b.test", password: "pw")
        let stored = try #require(await rig.store.current)
        #expect(stored.user == user)
        #expect(stored.refreshToken != nil)
        #expect(rig.client.state == .signedIn(user))
    }

    @Test func aWrongPasswordIsTheServersAnswerNotARefreshedToken() async throws {
        let rig = Rig(signedIn: false)
        rig.transport.serve { _ in Recorded.response("login: wrong password") }
        await #expect(throws: ApiError.self) { try await rig.client.login(email: "a@b.test", password: "bad") }
        #expect(rig.transport.requests(to: "/api/auth/refresh").isEmpty)
    }

    @Test func aCallWithNoSessionSendsNothing() async throws {
        let rig = Rig(signedIn: false)
        let error = await #expect(throws: ApiError.self) { try await rig.client.listLzs() }
        #expect(error?.isSessionEnded == true)
        #expect(rig.transport.requests.isEmpty)
    }

    @Test func aLapsedTokenIsRefreshedOnceAndTheCallRepeated() async throws {
        let rig = Rig()
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" { return Rig.refreshed("access-2", "refresh-2") }
            return request.bearer == "access-2" ? Recorded.response("lz: list") : Rig.expired
        }
        _ = try await rig.client.listLzs()
        #expect(rig.transport.requests.map(\.path) == ["/api/lz", "/api/auth/refresh", "/api/lz"])
        #expect(rig.transport.requests(to: "/api/auth/refresh").first?.json?["refresh_token"]?.stringValue == "refresh-1")
        #expect(await rig.store.current?.accessToken == "access-2")
        #expect(await rig.store.current?.refreshToken == "refresh-2")
    }

    @Test func theNewTokenIsStoredBeforeTheCallIsRepeated() async throws {
        let rig = Rig()
        let storedWhenRepeated = Mutex<String?>(nil)
        let store = rig.store
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" { return Rig.refreshed("access-2", "refresh-2") }
            if request.bearer == "access-2" {
                let refresh = await store.current?.refreshToken
                storedWhenRepeated.withLock { $0 = refresh }
                return Recorded.response("lz: list")
            }
            return Rig.expired
        }
        _ = try await rig.client.listLzs()
        #expect(storedWhenRepeated.withLock { $0 } == "refresh-2")
    }

    @Test func manyCallsRefusedAtOnceMakeOneRefresh() async throws {
        let rig = Rig()
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" {
                try? await Task.sleep(for: .milliseconds(30))
                return Rig.refreshed("access-2", "refresh-2")
            }
            return request.bearer == "access-2" ? Recorded.response("lz: list") : Rig.expired
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<10 { group.addTask { _ = try await rig.client.listLzs() } }
            try await group.waitForAll()
        }
        #expect(rig.transport.requests(to: "/api/auth/refresh").count == 1)
        #expect(rig.transport.requests(to: "/api/lz").count == 20)
    }

    @Test func aTokenTheLibraryCouldNotReadIsRefreshedButTheServersOwn422IsNot() async throws {
        let rig = Rig()
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" { return Rig.refreshed("access-2", "refresh-2") }
            if request.bearer == "access-1" { return Rig.json(422, #"{"msg": "Not enough segments"}"#) }
            return Recorded.response("lz: list")
        }
        _ = try await rig.client.listLzs()
        #expect(rig.transport.requests(to: "/api/auth/refresh").count == 1)

        let own = Rig()
        own.transport.serve { _ in Rig.json(422, #"{"msg": "x", "error": "the server's own"}"#) }
        await #expect(throws: ApiError.self) { try await own.client.listLzs() }
        #expect(own.transport.requests(to: "/api/auth/refresh").isEmpty)
    }

    @Test func aRefusedRefreshEndsTheSessionAndLeavesANote() async throws {
        let rig = Rig()
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" { return Recorded.response("refresh: a spent token after the grace period") }
            return Rig.expired
        }
        let error = await #expect(throws: ApiError.self) { try await rig.client.listLzs() }
        #expect(error?.isSessionEnded == true)
        #expect(await rig.store.current == nil)
        #expect(await rig.store.note != nil)
        guard case .signedOut(.sessionEnded, _) = rig.client.state else {
            Issue.record("state \(rig.client.state)")
            return
        }
    }

    @Test func aSessionWithNoRefreshTokenEndsWhenItsTokenLapses() async throws {
        let rig = Rig(session: Rig.session("access-1", nil))
        rig.transport.serve { _ in Rig.expired }
        let error = await #expect(throws: ApiError.self) { try await rig.client.listLzs() }
        #expect(error?.code == "no_refresh_token")
        #expect(rig.transport.requests(to: "/api/auth/refresh").isEmpty)
    }

    @Test func aLostRefreshAnswerIsAskedAgainWithTheSameToken() async throws {
        let rig = Rig()
        let tries = Mutex(0)
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" {
                let n = tries.withLock {
                    $0 += 1; return $0
                }
                if n == 1 { throw Rig.lost() }
                return Rig.refreshed("access-2", "refresh-2")
            }
            return request.bearer == "access-2" ? Recorded.response("lz: list") : Rig.expired
        }
        _ = try await rig.client.listLzs()
        let refreshes = rig.transport.requests(to: "/api/auth/refresh")
        #expect(refreshes.count == 2)
        #expect(refreshes.allSatisfy { $0.json?["refresh_token"]?.stringValue == "refresh-1" })
        #expect(refreshes.allSatisfy { $0.timeout == ApiClient.refreshTimeoutSeconds })
    }

    @Test func aServerErrorDuringARefreshIsAskedAgainToo() async throws {
        let rig = Rig()
        let tries = Mutex(0)
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" {
                return tries.withLock {
                    $0 += 1; return $0
                } == 1
                    ? Rig.json(502, "<html>bad gateway</html>") : Rig.refreshed("access-2", "refresh-2")
            }
            return request.bearer == "access-2" ? Recorded.response("lz: list") : Rig.expired
        }
        _ = try await rig.client.listLzs()
        #expect(rig.transport.requests(to: "/api/auth/refresh").count == 2)
    }

    @Test func repeatsStopWellInsideTheServersThirtySecondGracePeriod() async throws {
        let rig = Rig()
        let at = Mutex<[Double]>([])
        let time = rig.time
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" {
                at.withLock { $0.append(time.elapsed) }
                throw Rig.lost()
            }
            return Rig.expired
        }
        let error = await #expect(throws: ApiError.self) { try await rig.client.listLzs() }
        #expect(error?.isNetwork == true)
        #expect(at.withLock { $0 } == [0, 0.5, 1.5, 3.5, 7.5, 15.5])
        #expect(rig.time.elapsed < 20)
        // Nothing the server said ended the session: it is still here for the next try.
        #expect(await rig.store.current?.refreshToken == "refresh-1")
    }

    @Test func aRefreshThatNeverLeftTheDeviceIsNotRepeated() async throws {
        let rig = Rig()
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" { throw Rig.refused() }
            return Rig.expired
        }
        let error = await #expect(throws: ApiError.self) { try await rig.client.listLzs() }
        #expect(error?.requestMayHaveBeenSent == false)
        #expect(rig.transport.requests(to: "/api/auth/refresh").count == 1)
        #expect(await rig.store.current != nil)
    }

    @Test func tooManyRequestsKeepsTheSession() async throws {
        let rig = Rig()
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" { return Rig.json(429, #"{"error": "slow down"}"#, headers: ["Retry-After": "30"]) }
            return Rig.expired
        }
        let error = await #expect(throws: ApiError.self) { try await rig.client.listLzs() }
        #expect(error?.retryAfterSeconds == 30)
        #expect(rig.transport.requests(to: "/api/auth/refresh").count == 1)
        #expect(await rig.store.current != nil)
    }

    @Test func aCallerThatGoesAwayDoesNotAbandonTheRefresh() async throws {
        let rig = Rig()
        let started = AsyncStream<Void>.makeStream()
        let answer = AsyncStream<Void>.makeStream()
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" {
                started.continuation.yield()
                for await _ in answer.stream { break }
                return Rig.refreshed("access-2", "refresh-2")
            }
            return request.bearer == "access-2" ? Recorded.response("lz: list") : Rig.expired
        }
        let call = Task { try await rig.client.listLzs() }
        for await _ in started.stream { break }
        call.cancel()
        answer.continuation.yield()
        _ = try? await call.value
        // However the call ends, what the server gave for the spent token is kept.
        for _ in 0..<100 where await rig.store.current?.refreshToken != "refresh-2" { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await rig.store.current?.refreshToken == "refresh-2")
        // Nobody waits for the call any more, so it is not sent again.
        #expect(rig.transport.requests(to: "/api/lz").count == 1)
    }

    @Test func aRefusalOfATokenJustIssuedEndsTheSession() async throws {
        let rig = Rig()
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" { return Rig.refreshed("access-2", "refresh-2") }
            return Rig.expired
        }
        let error = await #expect(throws: ApiError.self) { try await rig.client.listLzs() }
        #expect(error?.code == "unauthorized_after_refresh")
        #expect(rig.transport.requests(to: "/api/lz").count == 2)
    }

    @Test func aWriteRepeatedAfterARefreshKeepsItsIdempotencyKey() async throws {
        let rig = Rig()
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" { return Rig.refreshed("access-2", "refresh-2") }
            return request.bearer == "access-2" ? Recorded.response("lz: create") : Rig.expired
        }
        _ = try await rig.client.createLz(name: "LZ", lzData: JSONObject(), clientUuid: "u-1", idempotencyKey: "k-1")
        let writes = rig.transport.requests(to: "/api/lz")
        #expect(writes.count == 2)
        #expect(writes.allSatisfy { $0.header("Idempotency-Key") == "k-1" })
    }

    @Test func aCallForAnotherAccountIsNeverSent() async throws {
        let rig = Rig()
        var call = ApiClient.Call("GET", "/api/lz")
        call.asUser = Recorded.user().id + 1
        let error = await #expect(throws: ApiError.self) { try await rig.client.execute(call) }
        #expect(error?.kind == .otherAccount)
        #expect(rig.transport.requests.isEmpty)
    }

    @Test func signingOutClearsTheDeviceWhateverTheServerSays() async throws {
        let rig = Rig()
        rig.transport.serve { _ in throw Rig.refused() }
        let acknowledged = await rig.client.logout()
        #expect(!acknowledged)
        #expect(await rig.store.current == nil)
        #expect(rig.client.state == .signedOut(.notSignedIn, code: nil))
    }

    @Test func verifyingTheMilCodeUpdatesTheStoredUser() async throws {
        let rig = Rig()
        rig.transport.serve { _ in Recorded.response("mil/verify") }
        let user = try await rig.client.verifyMilCode("123456")
        #expect(await rig.store.current?.user == user)
        #expect(rig.client.state == .signedIn(user))
        #expect(await rig.store.current?.accessToken == "access-1")
    }

    @Test func deletingTheAccountSignsOut() async throws {
        let rig = Rig()
        rig.transport.serve { _ in Recorded.response("account deletion") }
        try await rig.client.deleteAccount(password: "pw")
        #expect(await rig.store.current == nil)
        #expect(rig.transport.requests.first?.method == "DELETE")
    }
}

struct RestoreTests {
    @Test func restoreReadsTheStoreOnce() async {
        let rig = Rig()
        #expect(rig.client.state == .unknown)
        #expect(await rig.client.restore() == .signedIn(Recorded.user()))
        await rig.store.clear()
        #expect(await rig.client.restore() == .signedIn(Recorded.user()))
    }

    @Test func anEndedSessionIsSaidAtTheNextLaunch() async {
        let rig = Rig(signedIn: false)
        await rig.store.end(EndedSession(code: "session_revoked"))
        #expect(await rig.client.restore() == .signedOut(.sessionEnded, code: "session_revoked"))
    }

    @Test func nothingStoredIsSignedOut() async {
        let rig = Rig(signedIn: false)
        #expect(await rig.client.restore() == .signedOut(.notSignedIn, code: nil))
    }

    @Test func restoreDoesNotPutBackWhatASignInSetMeanwhile() async throws {
        let rig = Rig(signedIn: false)
        rig.transport.serve { _ in Recorded.response("login: android") }
        let user = try await rig.client.login(email: "a@b.test", password: "pw")
        #expect(await rig.client.restore() == .signedIn(user))
    }
}
