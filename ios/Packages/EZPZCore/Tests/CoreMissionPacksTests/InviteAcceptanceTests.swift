import CoreJS
import CoreMissionPacksTesting
import CoreNetwork
import Testing

@testable import CoreMissionPacks

/// Accepting the invitation link the app was opened with: the web's useInviteLink cases, and what keeping the link needs here.
@MainActor @Suite struct InviteAcceptanceTests {
    private static let token = "Xq3v_8yQm2LZk9-WbT4sPa7Rr1Nd5Cf6Hg0Jj2Kk3Ll"
    private static let off = "Mission Packs are not turned on for your account yet, so the invitation is waiting."
    private static let (mine, other) = (1, 2)

    /// What each request is answered, in turn (the last again and again), and every one asked.
    @MainActor private final class Server {
        var answers: [Result<InviteAccepted, any Error>]
        var asked: [String] = []
        var gate: Gate?
        init(_ answers: Result<InviteAccepted, any Error>...) { self.answers = answers }

        var acceptance: InviteAcceptance {
            InviteAcceptance { token, account in try await self.accept(token, account) }
        }

        private func accept(_ token: String, _ account: Int) async throws -> InviteAccepted {
            asked.append("\(token) \(account)")
            let answer = answers.count > 1 ? answers.removeFirst() : answers[0]
            await gate?.wait()
            return try answer.get()
        }
    }

    private static func joined(_ role: String, team: Bool = false) throws -> InviteAccepted {
        let person = #"{"id": 1, "name": "Sam B."}"#
        let pack = """
            {"uuid": "p-1", "name": "OP DK", "description": "", "status": "active", "role": "\(role)", "owner": \(person), "team": null,
             "head_seq": 0, "seen_seq": 0, "member_count": 2, "audience_count": 2, "item_count": 0,
             "item_counts": {"lz": 0, "route": 0, "pointset": 0}, "finished_at": null, "finished_by": null,
             "created_at": "2026-10-08T00:00:00Z", "updated_at": "2026-10-08T00:00:00Z"}
            """
        let bCo = #"{"id": 2, "name": "B Co", "role": "member", "member_count": 4, "created_at": "2026-10-08T00:00:00Z"}"#
        let invite = """
            {"id": 1, "role": "editor", "status": "accepted", "expires_at": "2026-10-15T00:00:00Z", "created_at": "2026-10-08T00:00:00Z"}
            """
        return try InviteAccepted.read(
            .object(op("{\"invite\": \(invite), \"pack\": \(team ? "null" : pack), \"team\": \(team ? bCo : "null")}")), strict: false)
    }

    private static func refusal(_ status: Int, _ code: String) -> ApiError {
        ApiError(status: status, code: code, message: "Refused.", body: op("{\"code\": \"\(code)\", \"error\": \"x\"}"))
    }

    private func words(_ state: InviteState) -> String? { if case .joined(_, let words) = state { words } else { nil } }

    @Test func acceptsOnceThePersonCanOpenPacks() async throws {
        let server = Server(.success(try Self.joined("editor")))
        let acceptance = server.acceptance
        #expect(await acceptance.run(Self.token, enabled: true, account: Self.mine))
        #expect(server.asked == ["\(Self.token) 1"])
        #expect(words(acceptance.state.value) == "You joined OP DK as an editor.")
        if case .joined(let answer, _) = acceptance.state.value { #expect(answer.pack?.uuid == "p-1") }
    }

    @Test func asksOnceHoweverManyTimesItIsRun() async throws {
        let server = Server(.success(try Self.joined("editor", team: true)))
        let gate = Gate()
        server.gate = gate
        let acceptance = server.acceptance
        let runs = (1...2).map { _ in Task { await acceptance.run(Self.token, enabled: true, account: Self.mine) } }
        await HandClock().settle()
        #expect(server.asked.count == 1 && acceptance.state.value == .accepting)
        gate.open()
        for run in runs { #expect(await run.value) }
        #expect(words(acceptance.state.value) == "You joined the team B Co." && server.asked.count == 1)
    }

    @Test func keepsTheLinkWhilePacksAreNotOn() async throws {
        let server = Server(.success(try Self.joined("editor")))
        let acceptance = server.acceptance
        #expect(await !acceptance.run(Self.token, enabled: false, account: Self.mine))
        #expect(acceptance.state.value == .waiting(Self.off) && server.asked.isEmpty)
        #expect(await !acceptance.run(nil, enabled: true, account: Self.mine))  // no link: nothing done, nothing taken away
        #expect(acceptance.state.value == .waiting(Self.off))
    }

    @Test(arguments: [(410, "invite_expired"), (409, "invite_gone"), (404, "invite_not_found"), (403, "not_in_team"), (400, "bad_request")])
    func aLinkTheServerRefusedIsDoneWith(status: Int, code: String) async {
        let acceptance = Server(.failure(Self.refusal(status, code))).acceptance
        #expect(await acceptance.run(Self.token, enabled: true, account: Self.mine))
        guard case .failed(let words, let retryable) = acceptance.state.value else { return #expect(Bool(false), "not failed") }
        #expect(!retryable)
        if code == "invite_expired" { #expect(words == "That invitation has expired. Ask whoever sent it for a new one.") }
        // A run once the link is let go leaves the answer, which only putting it away takes away.
        #expect(await !acceptance.run(nil, enabled: true, account: Self.mine))
        #expect(acceptance.state.value == .failed(words, retryable: false))
        acceptance.dismiss()
        #expect(acceptance.state.value == .none)
    }

    @Test func aLinkThatMetABusyServerIsKeptAndTriedAgain() async throws {
        let server = Server(
            .failure(ApiError.network("Network Error", requestMayHaveBeenSent: false)), .failure(tenSeconds),
            .failure(Self.refusal(503, "unavailable")), .success(try Self.joined("viewer")))
        let acceptance = server.acceptance
        for words in [
            "There is no connection to the server. Try again when you are back online.", "Too many invitations for now. Try again later.",
            "Something went wrong on the server. Try again.",
        ] {
            #expect(await !acceptance.run(Self.token, enabled: true, account: Self.mine))
            #expect(acceptance.state.value == .failed(words, retryable: true))
        }
        #expect(await acceptance.run(Self.token, enabled: true, account: Self.mine))
        #expect(words(acceptance.state.value) == "You joined OP DK as a viewer." && server.asked.count == 4)
        #expect(acceptance.attempts == 4)
    }

    // Not like the web, which drops the link: a refusal about the account, not the link, keeps it.
    @Test func aRefusalAboutTheAccountKeepsTheLink() async {
        let forAccount = "The invitation is waiting until your account can open Mission Packs."
        let refusals: [(ApiError, String)] = [
            (Self.refusal(403, "feature_disabled"), Self.off),
            (ApiError(.affiliationRequired, status: 403, code: "affiliation_required", message: "Verify."), forAccount),
            (ApiError.sessionEnded(.sessionEnded, code: "session_revoked", message: "Signed out."), forAccount),
            (ApiError(.otherAccount, status: 0, code: "other_account", message: "Someone else."), forAccount),
        ]
        for (refused, words) in refusals {
            let acceptance = Server(.failure(refused)).acceptance
            #expect(await !acceptance.run(Self.token, enabled: true, account: Self.mine))
            #expect(acceptance.state.value == .waiting(words))
        }
    }

    @Test func aCallerThatGoesAwayDoesNotEndTheRequest() async throws {
        let server = Server(.success(try Self.joined("editor")))
        let gate = Gate()
        server.gate = gate
        let acceptance = server.acceptance
        let gone = Task { await acceptance.run(Self.token, enabled: true, account: Self.mine) }
        await HandClock().settle()
        gone.cancel()
        gate.open()
        await HandClock().settle()
        #expect(await acceptance.run(Self.token, enabled: true, account: Self.mine))
        #expect(words(acceptance.state.value) == "You joined OP DK as an editor." && server.asked.count == 1)
    }

    // An answer names a pack and a role: it is for the account it was asked as, and nobody else sees it.
    @Test func anAnswerIsForItsAccount() async throws {
        let server = Server(.success(try Self.joined("editor")))
        let acceptance = server.acceptance
        #expect(await acceptance.run(Self.token, enabled: true, account: Self.mine))
        #expect(await !acceptance.run(nil, enabled: true, account: Self.other))
        #expect(acceptance.state.value == .none)
        #expect(await acceptance.run(Self.token, enabled: true, account: Self.mine))
        acceptance.forget()  // a sign-out
        #expect(acceptance.state.value == .none)
        #expect(await acceptance.run(Self.token, enabled: true, account: Self.other))
        #expect(server.asked == ["\(Self.token) 1", "\(Self.token) 1", "\(Self.token) 2"])
    }

    @Test func anAnswerThatComesOnceItsAccountHasGoneIsNotSaid() async throws {
        for answer in [Result<InviteAccepted, any Error>.success(try Self.joined("editor")), .failure(Self.refusal(410, "invite_gone"))] {
            let server = Server(answer)
            let gate = Gate()
            server.gate = gate
            let acceptance = server.acceptance
            let out = Task { await acceptance.run(Self.token, enabled: true, account: Self.mine) }
            await HandClock().settle()
            acceptance.forget()  // signed out while it was out
            gate.open()
            #expect(await out.value)  // the caller still learns the link is done with
            #expect(acceptance.state.value == .none)
        }
    }
}
