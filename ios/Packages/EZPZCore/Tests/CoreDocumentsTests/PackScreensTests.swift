import CoreJS
import CoreMissionPacks
import CoreMissionPacksTesting
import CoreModel
import CoreNetwork
import Foundation
import Testing

@testable import CoreDocuments
@testable import CoreSync

/// The calls of the pack screens answered from `FakePackServer`'s packs and what a test sets, each written down.
@MainActor
final class StubScreens: PackScreensApi {
    let server: FakePackServer
    var calls: [String] = []
    var fail: [String: any Error] = [:]
    var team: [TeamSummary] = []
    var teamPages: [Int: TeamPage] = [:]
    var waiting: [Invite] = []
    var found: [UserBrief] = []
    var made: PackMade?
    var packPeople: PackPeople?
    var original: PackItemSource?
    var extraPacks: [PackSummary] = []

    init(_ server: FakePackServer) { self.server = server }

    private func call(_ name: String, _ detail: String = "") throws {
        calls.append(detail.isEmpty ? name : "\(name) \(detail)")
        if let error = fail.removeValue(forKey: name) { throw error }
    }

    static func body<T: ServerBody>(_ text: String) -> T { try! T.read(JSONTree.parse(text)) }
    static func summary(_ uuid: String, _ name: String, role: String = "editor", status: String = "open") -> PackSummary {
        body(
            """
            {"uuid": "\(uuid)", "name": "\(name)", "description": "", "status": "\(status)", "role": "\(role)", "owner": {"id": 1, "name": "Colin M."},
             "team": null, "head_seq": 1, "seen_seq": 0, "member_count": 2, "audience_count": 2, "item_count": 1, "item_counts": {"lz": 1},
             "finished_at": null, "finished_by": null, "created_at": "2026-12-01T10:00:00", "updated_at": "2026-12-01T10:00:00"}
            """)
    }
    static func member(_ id: Int, _ name: String, _ role: String) -> PackMember {
        body(
            """
            {"user_id": \(id), "name": "\(name)", "email": "u\(id)@army.mil", "role": "\(role)", "added_at": "2026-12-01T10:00:00", "seen_at": null}
            """)
    }
    static func teamSummary(_ id: Int, _ name: String, _ role: String) -> TeamSummary {
        body("{\"id\": \(id), \"name\": \"\(name)\", \"role\": \"\(role)\", \"member_count\": 2, \"created_at\": \"2026-09-01T10:00:00\"}")
    }
    static func invite(_ id: Int, pack: String) -> Invite {
        body(
            """
            {"id": \(id), "email": "sam@army.mil", "role": "editor", "status": "pending", "invited_by": {"id": 1, "name": "Colin M."},
             "expires_at": "2027-01-10T10:00:00", "created_at": "2026-12-28T10:00:00", "pack": {"uuid": "\(pack)", "name": "OP IBIS"}, "team": null}
            """)
    }
    static func accepted(_ invite: Invite, _ pack: PackSummary) -> InviteAccepted {
        var accepted: InviteAccepted = body(
            """
            {"invite": {"id": \(invite.id), "email": null, "role": "editor", "status": "accepted", "invited_by": null, "expires_at": "", "created_at": "",
             "pack": null, "team": null}, "pack": null, "team": null}
            """)
        accepted.pack = pack
        return accepted
    }

    func packs(_ user: Int) async throws -> [PackSummary] {
        try call("packs")
        return extraPacks
    }
    func invites(_ user: Int) async throws -> [Invite] { waiting }
    func teams(_ user: Int) async throws -> [TeamSummary] {
        try call("teams")
        return team
    }
    func accept(_ invite: Int, _ user: Int) async throws -> InviteAccepted {
        try call("accept", "\(invite)")
        let asked = waiting.first { $0.id == invite }!
        waiting = []
        return Self.accepted(asked, Self.summary(asked.pack!.uuid, asked.pack!.name))
    }
    func decline(_ invite: Int, _ user: Int) async throws { try call("decline", "\(invite)") }
    func finish(_ pack: String, _ user: Int) async throws {
        try call("finish", pack)
        server.finish(pack, by: user)
    }
    func reopen(_ pack: String, _ user: Int) async throws {
        try call("reopen", pack)
        server.reopen(pack, by: user)
    }
    func duplicate(_ pack: String, name: String, _ user: Int) async throws -> (uuid: String, name: String) {
        try call("duplicate", name)
        server.createPack("p-copy", name, owner: user)
        return ("p-copy", name)
    }
    func events(_ pack: String, since: Int, limit: Int, _ user: Int) async throws -> PackEventPage {
        try call("events", "\(since)")
        return try PackEventPage.read(
            .object(await server.events(pack, since: since, limit: limit, background: false, asUser: user)))
    }
    func markSeen(_ pack: String, _ seq: Int, _ user: Int) async throws -> Int {
        try call("seen", "\(seq)")
        return seq
    }
    func createPack(_ uuid: String, name: String, description: String, share: TeamPick?, _ user: Int) async throws -> PackMade {
        let first = made == nil
        if first {
            made = PackMade(uuid: uuid, name: name, description: description, share: share, created: true)
            server.createPack(uuid, name, owner: user)
        }
        try call("create", "\(uuid == made!.uuid) \(name)")
        var answer = made!
        answer.created = first
        return answer
    }
    func updatePack(_ pack: String, name: String?, description: String?, share: TeamShare, _ user: Int) async throws {
        try call("update", "\(name ?? "-") \(description ?? "-") \(share)")
    }
    func addMember(_ pack: String, _ member: Int, role: String, _ user: Int) async throws { try call("add", "\(member) \(role)") }
    func invite(_ pack: String, email: String, role: String, _ user: Int) async throws -> Bool {
        try call("invite", "\(email) \(role)")
        return email != "bounce@army.mil"
    }
    func searchPeople(_ query: String, _ user: Int) async throws -> [UserBrief] {
        try call("search", query)
        return found
    }
    func people(_ pack: String, _ user: Int) async throws -> PackPeople {
        try call("people")
        return packPeople!
    }
    func changeMember(_ pack: String, _ member: Int, role: String, _ user: Int) async throws { try call("role", "\(member) \(role)") }
    func removeMember(_ pack: String, _ member: Int, _ user: Int) async throws { try call("remove", "\(member)") }
    func resendInvite(_ pack: String, _ invite: Int, _ user: Int) async throws -> Bool { true }
    func revokeInvite(_ pack: String, _ invite: Int, _ user: Int) async throws { try call("revoke", "\(invite)") }
    func team(_ id: Int, _ user: Int) async throws -> TeamPage {
        try call("team", "\(id)")
        guard let page = teamPages[id] else { throw ApiError(status: 404, code: nil, message: "") }
        return page
    }
    func createTeam(_ name: String, _ user: Int) async throws -> Int {
        try call("createTeam", name)
        return 9
    }
    func renameTeam(_ id: Int, _ name: String, _ user: Int) async throws { try call("renameTeam", name) }
    func deleteTeam(_ id: Int, _ user: Int) async throws { try call("deleteTeam", "\(id)") }
    func changeTeamMember(_ id: Int, _ member: Int, role: String, _ user: Int) async throws { try call("teamRole", "\(member) \(role)") }
    func removeTeamMember(_ id: Int, _ member: Int, _ user: Int) async throws { try call("teamRemove", "\(member)") }
    func inviteToTeam(_ id: Int, email: String, role: String, _ user: Int) async throws -> Bool {
        try call("teamInvite", "\(email) \(role)")
        return true
    }
    func revokeTeamInvite(_ id: Int, _ invite: Int, _ user: Int) async throws {}
    func source(_ pack: String, _ item: String, _ user: Int) async throws -> PackItemSource? {
        try call("source")
        return original
    }
    func updateFromOriginal(_ pack: String, _ item: String, _ user: Int) async throws { try call("updateFromOriginal", item) }
}

@MainActor
final class RememberedPack: LastPack {
    var kept: (Int, String)?
    func id(_ user: Int) -> String? { kept?.0 == user ? kept?.1 : nil }
    func remember(_ user: Int, _ uuid: String?) { kept = uuid.map { (user, $0) } }
}

/// The mission-pack screens' logic (Android's `feature-packs` view models) over a real engine and the editors, as the app has them.
@MainActor
@Suite(.timeLimit(.minutes(2))) struct PackScreensTests {
    @MainActor
    final class Screens {
        let r: PackRig
        let api: StubScreens
        let last = RememberedPack()
        let home: PackHome
        let panel: PackPanelModel
        private(set) var said: [PackToast] = []
        private var listening: [Task<Void, Never>] = []

        init(_ rig: PackRig = PackRig(), last kept: String? = nil) {
            r = rig
            api = StubScreens(rig.server)
            if let kept { last.kept = (rig.me.id, kept) }
            home = PackHome(api: api, workspace: rig.workspace, last: last, clock: rig.time.clock)
            panel = PackPanelModel(api: api, workspace: rig.workspace, home: home, clock: rig.time.clock)
            hear(home.toasts)
            hear(panel.toasts)
        }

        func hear(_ toasts: Announcer<PackToast>) {
            let values = toasts.values()
            listening.append(Task { [weak self] in for await toast in values { self?.said.append(toast) } })
        }

        deinit { listening.forEach { $0.cancel() } }
        var words: [String] { said.map(\.words) }
    }

    private func opened(_ items: [JSONObject]? = nil) async throws -> Screens {
        let s = Screens(last: PackRig.pack)
        try s.r.pack(PackRig.pack, items ?? [PackRig.create(PackRig.item, "lz", "LZ HAWK", PackRig.hawk)])
        try await s.r.start()
        await s.r.time.settle()
        #expect(s.home.open?.name == "OP DK")
        return s
    }

    // MARK: The workspace

    @Test func theLastPackOpensAgainOnceForItsAccountAndIsForgottenInTheLibrary() async throws {
        let s = try await opened()
        #expect(s.home.arrivals == 1)
        s.home.switchTo(nil)
        await s.r.time.settle()
        #expect(s.home.open == nil && s.last.kept == nil && !s.home.busy)
        // Packs starting again for the same account never open over what the person did since.
        s.last.kept = (s.r.me.id, PackRig.pack)
        await s.r.workspace.stop(restoring: true)
        try await s.r.start()
        #expect(s.home.open == nil)
    }

    @Test func theLatestSwitchAskedForWins() async throws {
        let s = Screens()
        try s.r.pack(PackRig.pack, [])
        s.r.server.createPack("p-2", "OP TWO", owner: 2)
        s.r.server.createPack("p-3", "OP THREE", owner: 2)
        try await s.r.start()
        s.home.switchTo(PackRig.pack)
        s.home.switchTo("p-2")
        s.home.switchTo("p-3")
        await s.r.time.settle()
        #expect(s.home.open?.uuid == "p-3" && s.last.kept?.1 == "p-3")
    }

    @Test func aPackThatGoesTakesThePersonBackToTheLibraryToldWhy() async throws {
        let s = try await opened()
        s.r.server.deletePack(PackRig.pack)
        await s.r.hear()
        #expect(s.home.open == nil)
        #expect(s.words == ["OP DK is no longer available to you."])
    }

    @Test func anInvitationAcceptedOpensItsPackAndAFailureIsSaidInTheSwitcher() async throws {
        let s = Screens()
        s.r.server.createPack("p-9", "OP IBIS", owner: 1, members: [(2, "editor")])
        s.api.waiting = [StubScreens.invite(4, pack: "p-9")]
        try await s.r.start()
        #expect(s.home.invites.count == 1)
        s.api.fail["accept"] = ApiError(status: 410, code: "invite_expired", message: "")
        #expect(await s.home.answer(4, accept: true) == false)
        #expect(s.home.answerError == "That invitation has expired. Ask whoever sent it for a new one.")
        #expect(await s.home.answer(4, accept: true))
        await s.r.time.settle()
        #expect(s.home.open?.name == "OP IBIS" && s.words == ["You joined OP IBIS as an editor."])
        // The same invitation's link, answered too, opens nothing again.
        s.home.switchTo(nil)
        await s.r.time.settle()
        s.home.openJoined(StubScreens.accepted(StubScreens.invite(4, pack: "p-9"), StubScreens.summary("p-9", "OP IBIS")))
        await s.r.time.settle()
        #expect(s.home.open == nil)
    }

    @Test func aPackJoinedBeforePacksRunOpensOnceTheyDo() async throws {
        let s = Screens(last: PackRig.pack)
        try s.r.pack(PackRig.pack, [])
        s.r.server.createPack("p-9", "OP IBIS", owner: 1, members: [(2, "editor")])
        s.home.openJoined(StubScreens.accepted(StubScreens.invite(4, pack: "p-9"), StubScreens.summary("p-9", "OP IBIS")))
        try await s.r.start()
        #expect(s.home.open?.name == "OP IBIS")
    }

    private func ownPack() async throws -> Screens {
        let s = Screens(last: "p-own")
        s.r.server.createPack("p-own", "OP MINE", owner: 2)
        _ = try s.r.server.elsewhere("p-own", 2, [PackRig.create(PackRig.item, "lz", "LZ HAWK", PackRig.hawk)])
        try await s.r.start()
        #expect(s.home.open?.owner == true)
        return s
    }

    @Test func aPackIsFinishedOnceThisPersonsChangesAreIn() async throws {
        let s = try await ownPack()
        await s.r.openItem()
        s.r.editHelicopter(101, "{\"heading\": 180}")
        s.home.askFinish()
        #expect(s.home.question == .finish(uuid: "p-own", pack: "OP MINE"))
        s.home.finish()
        await s.r.advance(300)
        #expect(s.r.sent.count == 1 && s.home.open?.finished == true, "the change went first")
        #expect(s.words == ["OP MINE is finished and read-only for everyone."])
        s.home.askReopen()
        s.home.reopen()
        await s.r.time.settle()
        #expect(s.home.open?.finished == false && s.words.last == "OP MINE is open for editing again.")
    }

    @Test func aPackIsNotFinishedOverChangesThatCannotBeSent() async throws {
        let s = try await ownPack()
        await s.r.openItem()
        s.r.server.offline = true
        s.r.editHelicopter(101, "{\"heading\": 180}")
        s.home.askFinish()
        s.home.finish()
        await s.r.advance(11_000)
        #expect(!s.api.calls.contains("finish p-own"))
        #expect(s.words == ["Your last changes are still on their way to OP MINE. Finish it once they are sent."])
    }

    @Test func aCopysLostAnswerIsNeverMadeAgainByItself() async throws {
        let s = try await opened()
        s.home.askDuplicate()
        s.api.fail["duplicate"] = ApiError.network("lost", requestMayHaveBeenSent: true)
        s.home.duplicate()
        await s.r.time.settle()
        guard case .duplicate(_, _, "OP DK 2", false, let error?) = s.home.question else { Issue.record("the question stays"); return }
        #expect(error.hasPrefix("The answer did not come back"))
        s.home.copyName("")
        s.home.duplicate()
        guard case .duplicate(_, _, _, false, "Give it a name.") = s.home.question else { Issue.record("refused at the field"); return }
        s.home.copyName("op dk again")
        s.home.duplicate()
        await s.r.time.settle()
        #expect(s.home.question == nil && s.home.open?.name == "OP DK AGAIN")
    }

    // MARK: The panel

    @Test func whatSomeoneElseChangedIsNewUntilThePersonHasLooked() async throws {
        let s = try await opened()
        s.panel.looking = true
        await s.r.advance(1_600)
        #expect(s.api.calls.contains("seen 3"))
        s.panel.looking = false
        try await s.r.theirs(
            op("{\"type\": \"item.rename\", \"item\": \"lz-1\", \"name\": \"LZ KITE\", \"summary\": \"Colin M. renamed it.\"}"))
        #expect(s.panel.newCount == 1 && s.panel.groups().first?.items.first?.isNew == true)
        s.panel.looking = true
        await s.r.advance(1_600)
        #expect(s.api.calls.contains("seen 4") && s.panel.newCount == 1, "the dot stays while they look")
        s.panel.looking = false
        s.panel.looking = true
        #expect(s.panel.newCount == 0)
    }

    @Test func theHistoryIsAskedForWhileItIsShownAndReadsAChangeAsOneLine() async throws {
        let s = try await opened()
        await s.r.openItem()
        #expect(!s.api.calls.contains { $0.hasPrefix("events") })
        s.panel.tab = .history
        await s.r.time.settle()
        #expect(s.panel.history().flatMap(\.rows).count == 3, "the pack made, Sam added, the LZ/PZ put in")
        let two = "Colin M. turned doghouse RP1 to 105° on LZ HAWK."
        try await s.r.theirs(
            op(
                "{\"type\": \"set\", \"item\": \"lz-1\", \"path\": [\"flightData\", \"landing_hdg\"], \"value\": \"105°\", \"summary\": \"\(two)\"}"
            ),
            op(
                "{\"type\": \"set\", \"item\": \"lz-1\", \"path\": [\"flightData\", \"takeoff_hdg\"], \"value\": \"285°\", \"summary\": \"\(two)\"}"
            ))
        let rows = s.panel.history().flatMap(\.rows)
        #expect(rows.count == 4 && rows[0].lead == "Colin M." && rows[0].rest == " turned doghouse RP1 to 105° on LZ HAWK.")
        #expect(rows[0].meta.hasSuffix(" · LZ HAWK"))
        s.panel.person = 1
        s.panel.item = "gone"
        #expect(s.panel.history().flatMap(\.rows).count == 4, "a filter whose item has gone keeps nothing back")
        s.api.fail["events"] = ApiError(status: 500, message: "")
        try await s.r.theirs(op("{\"type\": \"item.rename\", \"item\": \"lz-1\", \"name\": \"LZ KITE\", \"summary\": \"x\"}"))
        #expect(s.panel.failed && s.panel.history().flatMap(\.rows).count == 4, "what was shown stays")
    }

    @Test func theRowsSayWhatEachItemHoldsAndTheEditsAPackWouldNotTakeAreOffered() async throws {
        let lines = op("{\"version\": 1, \"routes\": [], \"flots\": [{\"id\": \"f\"}], \"phaseLines\": [{\"id\": \"a\"}, {\"id\": \"b\"}]}")
        let s = try await opened([
            PackRig.create(PackRig.item, "lz", "LZ HAWK", PackRig.hawk), PackRig.create("rt-1", "route", "ROUTES 1", PackRig.routeSet),
            PackRig.create("rt-2", "route", "CONTROL MEASURES", lines),
        ])
        let groups = s.panel.groups()
        #expect(groups.map(\.title) == ["LZ/PZ", "Routes"])
        #expect(groups[1].items.map { $0.meta.components(separatedBy: " · Colin M.")[0] } == ["2 routes", "1 FLOT · 2 phase lines"])
        #expect(await s.panel.open("rt-1") == .routes)
        #expect(await s.panel.rename("rt-1", to: "  ") == "Enter a name.")
        // Finished while a change waited here: offered in the panel, and saved to the Library when asked.
        await s.r.openItem()
        s.r.server.offline = true
        s.r.editHelicopter(101, "{\"heading\": 180}")
        await s.r.advance(PackRig.still)
        s.r.server.finish(PackRig.pack, by: 1)
        s.r.server.offline = false
        s.r.engine.wake()
        await s.r.advance(3_000)
        #expect(s.home.open?.dropped.count == 1 && s.home.open?.canEdit == false)
        await s.panel.keepDropped()
        await s.r.time.settle()
        #expect(s.home.open?.dropped.isEmpty == true)
        #expect(s.said.last == PackToast("Saved “LZ HAWK (my edits)” to your Library", library: "lz"))
    }

    // MARK: A new pack, its members, teams

    @Test func aNewPackTriedAgainIsTheSamePackWithWhatChangedSince() async throws {
        let s = Screens()
        s.api.team = [StubScreens.teamSummary(7, "B CO", "owner")]
        try await s.r.start()
        let form = NewPack(api: s.api, workspace: s.r.workspace, home: s.home, clock: s.r.time.clock)
        s.hear(form.toasts)
        form.start()
        await s.r.time.settle()
        #expect(form.audience == .team && form.team == 7)
        form.create()
        #expect(form.nameError == "Give the pack a name.")
        form.type(name: "op kite")
        form.choose(.people)
        form.type(person: "Jess")
        form.create()
        #expect(form.peopleError == PersonSearch.pickSomeone)
        form.type(person: "jess@army.mil")
        s.api.fail["create"] = ApiError.network("lost", requestMayHaveBeenSent: true)
        form.create()
        await s.r.time.settle()
        #expect(form.isOpen && !form.busy && form.error?.hasPrefix("There is no connection") == true)
        form.type(about: "Recon")
        form.type(person: "bounce@army.mil")
        form.create()
        await s.r.time.settle()
        #expect(!form.isOpen && s.home.open?.name == "OP KITE")
        #expect(s.api.calls.contains("create true OP KITE") && s.api.calls.contains("update - Recon unchanged"))
        #expect(s.api.calls.contains("invite jess@army.mil editor") && s.api.calls.contains("invite bounce@army.mil editor"))
        #expect(s.words.last == "The email to bounce@army.mil did not go. Send it again from Members.")
    }

    @Test func membersAreTheOpenPacksAndWhatCannotBeTakenBackIsAskedFirst() async throws {
        let s = try await ownPack()
        let members = PackMembers(api: s.api, workspace: s.r.workspace, home: s.home, clock: s.r.time.clock)
        s.hear(members.toasts)
        let jess = StubScreens.member(3, "Jess R.", "editor")
        s.api.packPeople = PackPeople(
            pack: "OP MINE", role: "owner", members: [StubScreens.member(2, "Sam B.", "owner"), jess], pending: [], shared: nil)
        s.api.found = [
            StubScreens.body("{\"id\": 3, \"name\": \"Jess R.\", \"email\": \"u3@army.mil\"}"),
            StubScreens.body("{\"id\": 5, \"name\": \"Jessie K.\", \"email\": \"u5@army.mil\"}"),
        ]
        members.open(invite: true)
        await s.r.time.settle()
        members.type(person: "jess")
        await s.r.advance(300)
        #expect(members.search.found.map(\.id) == [5], "those in the pack are left out")
        members.invite()
        #expect(members.inviteError == PersonSearch.pickSomeone)
        members.pick(members.search.found[0])
        members.role = "viewer"
        members.invite()
        await s.r.time.settle()
        #expect(s.api.calls.contains("add 5 viewer") && members.search.text.isEmpty && s.words.last == "Jessie K. is in OP MINE now")
        members.role(jess, "owner")
        #expect(!s.api.calls.contains("role 3 owner") && members.question == .handOver(jess))
        s.api.packPeople?.role = "editor"
        members.confirm()
        await s.r.time.settle()
        #expect(s.api.calls.contains("role 3 owner") && !members.owner)
        s.home.switchTo(nil)
        await s.r.time.settle()
        #expect(!members.isOpen, "the page is the open pack's")
    }

    @Test func aTeamsPageBelongsToTheTeamItWasBegunOn() async throws {
        let s = Screens()
        func page(_ id: Int, _ name: String, _ role: String) -> TeamPage {
            TeamPage(
                team: StubScreens.body(
                    """
                    {"id": \(id), "name": "\(name)", "role": "\(role)", "member_count": 2, "created_at": "2026-09-01T10:00:00", "members": [
                      {"user_id": 2, "name": "Sam B.", "email": "u2@army.mil", "role": "\(role)", "joined_at": "2026-09-01T10:00:00"},
                      {"user_id": 3, "name": "Jess R.", "email": "u3@army.mil", "role": "member", "joined_at": "2026-09-01T10:00:00"}]}
                    """), invites: [])
        }
        s.api.team = [StubScreens.teamSummary(7, "B CO", "owner"), StubScreens.teamSummary(8, "C CO", "admin")]
        s.api.teamPages = [7: page(7, "B CO", "owner"), 8: page(8, "C CO", "admin"), 9: page(9, "D CO", "owner")]
        try await s.r.start()
        let teams = PackTeams(api: s.api, workspace: s.r.workspace)
        s.hear(teams.toasts)
        teams.open()
        teams.choose(7)
        await s.r.time.settle()
        teams.email = "x@army.mil"
        teams.ask(.delete)
        #expect(teams.question == .delete)
        teams.choose(8)
        #expect(teams.question == nil && teams.email.isEmpty, "what was begun for another team goes with it")
        await s.r.time.settle()
        teams.ask(.delete)
        #expect(teams.question == nil, "an admin deletes nothing")
        teams.ask(.leave)
        teams.confirm()
        await s.r.time.settle()
        #expect(s.api.calls.contains("teamRemove 2") && s.words.last == "You left C CO" && teams.chosen == nil)
        teams.newTeam()
        teams.name("D CO")
        s.api.team.append(StubScreens.teamSummary(9, "D CO", "owner"))
        teams.submitName()
        await s.r.time.settle()
        #expect(teams.chosen == 9 && teams.owner && teams.naming == nil && s.words.last == "Made D CO. You are its owner.")
    }

    // MARK: Copies

    private func copies(_ s: Screens, _ record: @escaping (String, String) throws -> (String, Bool)) -> PackCopies {
        let to = LibraryToPack(
            records: s.r.sync, api: s.r.server, workspace: s.r.workspace, upload: { _ in Uploaded(ran: false) },
            copy: { _, _, uuid, item, _ in
                let answer = try record(uuid, item)
                return (answer.0, answer.1)
            })
        let copies = PackCopies(
            api: s.api, workspace: s.r.workspace, copier: to, keeper: s.r.keeper, sync: {}, clock: s.r.time.clock)
        s.hear(copies.toasts)
        return copies
    }

    @Test func aCopyTriedAgainIsTheSameItem() async throws {
        let s = Screens()
        s.api.extraPacks = [
            StubScreens.summary("p-3", "OP LOOK", role: "viewer"), StubScreens.summary("p-2", "OP DONE", status: "finished"),
            StubScreens.summary("p-1", "OP DK"),
        ]
        try await s.r.start()
        // A record the server has: it copies its own version.
        try await s.r.sync.store.transaction { tx in
            try tx.put(
                LocalRecord(
                    kind: .lz, uuid: "own", serverId: 4, baseRevision: 1, name: "HAWK", data: JSONObject([]), dirty: false, localVersion: 1,
                    updatedAt: nil))
        }
        var items: [String] = []
        let copies = copies(s) { _, item in
            items.append(item)
            if items.count == 1 { throw ApiError.network("lost", requestMayHaveBeenSent: true) }
            return ("HAWK", true)
        }
        copies.ask(.lz, "own", "HAWK")
        await s.r.time.settle()
        #expect(copies.add?.packs?.map(\.name) == ["OP LOOK", "OP DK", "OP DONE"] && copies.add?.chosen == "p-1")
        copies.choose("p-3")
        #expect(copies.add?.chosen == "p-1", "a pack this person can only view takes no copy")
        copies.addCopy()
        await s.r.time.settle()
        #expect(copies.add?.error == "The answer did not come back. Try again: it is not added to the same pack twice.")
        copies.addCopy()
        await s.r.time.settle()
        #expect(items.count == 2 && items[0] == items[1] && copies.add == nil)
        #expect(s.said.last == PackToast("Added a copy of “HAWK” to OP DK", openPack: "p-1"))
    }

    @Test func anItemIsSavedToTheLibraryAsThisPersonSeesIt() async throws {
        let s = try await opened()
        await s.r.openItem()
        let copies = copies(s) { _, _ in ("", true) }
        s.r.server.offline = true
        s.r.editHelicopter(101, "{\"heading\": 180}")
        copies.askSave(PackRig.item)
        #expect(copies.save?.name == "LZ HAWK copy")
        copies.saveName("")
        copies.confirmSave()
        #expect(copies.save?.error == "Give it a name.")
        copies.saveName("MINE")
        copies.confirmSave()
        await s.r.time.settle()
        #expect(copies.save == nil && s.said.last == PackToast("Saved “MINE” to your Library", library: "lz"))
        let kept = try #require(s.r.keeper.records.last?.version)
        #expect(kept.data["graphics"]?["helicopters"]?.arrayValue?[0]["heading"]?.numberValue?.value == 180)
    }

    @Test func anUpdateSaysWhatItReplacesAndIsNeverSentTwiceAfterALostAnswer() async throws {
        let s = try await opened()
        let copies = copies(s) { _, _ in ("", true) }
        copies.askUpdate(PackRig.item)
        #expect(copies.update == nil, "it is not a copy of anything")
        let source: PackItemSource = StubScreens.body(
            """
            {"kind": "lz", "uuid": "own", "revision": 1, "original": "changed", "original_updated_at": "2026-12-03T09:12:00", "pack_changes": 2,
             "last_pack_change": {"actor": {"id": 1, "name": "Colin M."}, "summary": "Colin M. moved Chalk 2.", "created_at": "2026-12-03T10:00:00"}}
            """)
        let update = PackCopies.Update(
            id: 1, pack: "p", packName: "OP DK", item: "i", name: "LZ", kind: .lz, original: "own", source: source, loading: false, me: 2)
        #expect(update.replaced?.0 == "2 changes made in the pack will be replaced")
        #expect(update.replaced?.1 == ", including Colin M.’s last, “moved Chalk 2”. The history keeps what was there.")
    }
}
