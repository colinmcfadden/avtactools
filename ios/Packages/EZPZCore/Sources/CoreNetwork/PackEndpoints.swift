import CoreJS
import Foundation

// Mission packs, teams, invitations and finding people (docs/MISSION_PACKS.md §4, `contracts/openapi.yaml`; Android's
// `PackEndpoints.kt`): every route an app calls, as functions. Each needs the `mission_packs` entitlement; without it the server
// answers 403 `feature_disabled`.
//
// A write that may be repeated names what it makes: a pack's `uuid`, a copied item's `item`, an operation's `client_op_id`. Given
// again, the server answers with the first rather than making a second. Every call takes the account it is made for (`asUser`): under
// anyone else's session it is refused before anything is sent.
//
// The screens' calls are typed. The pack engine's three (the pack whole, the log, a batch of operations) are not: what an item holds
// and what an operation does are the web's JSON, a null in them means something, and a field a newer server adds must reach the engine.

/// Who a pack is shared with: left as it is, with no team, or with a team whose members then have `role` (`editor` or `viewer`).
public enum TeamShare: Sendable, Equatable {
    case unchanged
    case none
    case with(team: Int, role: String)
}

/// The paths with an id in them, checked before anything is sent: an id that is not one could reach a different route.
enum PackPaths {
    static func pack(_ uuid: String) throws -> String {
        guard (1...36).contains(uuid.utf8.count), uuid.utf8.allSatisfy({ Ascii.isAlphanumeric($0) || $0 == UInt8(ascii: "-") }) else {
            throw ApiError(status: 0, code: "bad_pack_id", message: "Not a pack id.")
        }
        return "/api/packs/\(uuid)"
    }

    static func item(_ uuid: String, _ item: String) throws -> String {
        // The server's own rule for an item (pack_ops.py, _ITEM_ID).
        let bytes = Array(item.utf8)
        guard (1...64).contains(bytes.count), Ascii.isAlphanumeric(bytes[0]),
            bytes.allSatisfy({ Ascii.isAlphanumeric($0) || "_.:-".utf8.contains($0) })
        else { throw ApiError(status: 0, code: "bad_item_id", message: "Not a pack item id.") }
        return try "\(pack(uuid))/items/\(item)"
    }
}

private func fields(_ pairs: [(String, JSONTree?)]) -> JSONTree {
    .object(JSONObject(pairs.compactMap { pair in pair.1.map { (pair.0, $0) } }))
}

private func whole(_ value: Int) -> JSONTree { .number(Double(value)) }

extension ApiClient {
    private func ask<T: ServerBody>(
        _ method: String, _ path: String, body: JSONTree? = nil, query: [(String, String)] = [], asUser: Int?
    ) async throws -> T {
        try decode(try await execute(Call(method, path, query: query, body: body, asUser: asUser)))
    }

    private func save<T: ServerBody>(_ path: String, _ body: JSONTree, asUser: Int?) async throws -> Saved<T> {
        let response = try await execute(Call("POST", path, body: body, asUser: asUser))
        return Saved(value: try decode(response), created: response.status == 201)
    }

    // MARK: Packs

    /// The packs the caller is in, directly or through a team, most recently changed first.
    public func listPacks(asUser: Int? = nil) async throws -> [PackSummary] {
        try await (ask("GET", "/api/packs", asUser: asUser) as PacksBody).packs
    }

    /// Makes a pack the caller owns. With the `uuid` the device chose, a retry after a lost answer returns the first pack.
    public func createPack(
        name: String, description: String? = nil, share: TeamShare = .unchanged, uuid: String? = nil, asUser: Int? = nil
    ) async throws -> Saved<Pack> {
        var body: [(String, JSONTree?)] = [("name", .string(name)), ("description", description.map(JSONTree.string))]
        if case .with(let team, let role) = share { body += [("team_id", whole(team)), ("team_role", .string(role))] }
        return try await save("/api/packs", fields(body + [("uuid", uuid.map(JSONTree.string))]), asUser: asUser)
    }

    /// The pack with its members and every item. A pack the caller is not in is a 404 (`pack_not_found`).
    public func pack(_ uuid: String, asUser: Int? = nil) async throws -> Pack {
        try await ask("GET", PackPaths.pack(uuid), asUser: asUser)
    }

    /// Renames or describes the pack (an editor may), or shares it with a team or stops sharing it (only the owner).
    public func updatePack(
        _ uuid: String, name: String? = nil, description: String? = nil, share: TeamShare = .unchanged, asUser: Int? = nil
    ) async throws -> Pack {
        var body: [(String, JSONTree?)] = [("name", name.map(JSONTree.string)), ("description", description.map(JSONTree.string))]
        switch share {
        case .unchanged: break
        case .none: body.append(("team_id", .null))  // null is "no team", which leaving it out is not
        case .with(let team, let role): body += [("team_id", whole(team)), ("team_role", .string(role))]
        }
        return try await ask("PUT", PackPaths.pack(uuid), body: fields(body), asUser: asUser)
    }

    /// Deletes the pack and everything in it (the owner only).
    @discardableResult
    public func deletePack(_ uuid: String, asUser: Int? = nil) async throws -> StatusReply {
        try await ask("DELETE", PackPaths.pack(uuid), asUser: asUser)
    }

    /// Finishes the pack (the owner only): every edit is then refused with 423. Finishing it again changes nothing.
    @discardableResult
    public func finishPack(_ uuid: String, asUser: Int? = nil) async throws -> Pack {
        try await ask("POST", "\(PackPaths.pack(uuid))/finish", asUser: asUser)
    }

    /// Reopens a finished pack (the owner only).
    @discardableResult
    public func reopenPack(_ uuid: String, asUser: Int? = nil) async throws -> Pack {
        try await ask("POST", "\(PackPaths.pack(uuid))/reopen", asUser: asUser)
    }

    /// A new pack the caller owns, with a copy of every item. Not repeatable: an answer lost on the way may have made the copy.
    public func duplicatePack(_ uuid: String, name: String? = nil, asUser: Int? = nil) async throws -> Pack {
        try await ask("POST", "\(PackPaths.pack(uuid))/duplicate", body: fields([("name", name.map(JSONTree.string))]), asUser: asUser)
    }

    /// A page of the pack's log after `since`, oldest first, for the History panel.
    public func packEvents(_ uuid: String, since: Int, limit: Int = 500, asUser: Int? = nil) async throws -> PackEventPage {
        try await ask(
            "GET", "\(PackPaths.pack(uuid))/events", query: [("since", String(since)), ("limit", String(limit))], asUser: asUser)
    }

    /// How far the caller has looked in the pack, on every device they use. It never goes back.
    @discardableResult
    public func markPackSeen(_ uuid: String, seq: Int, asUser: Int? = nil) async throws -> PackSeen {
        try await ask("PUT", "\(PackPaths.pack(uuid))/seen", body: fields([("seq", whole(seq))]), asUser: asUser)
    }

    // MARK: Items

    /// Copies a record from the caller's library, by the uuid its device gave it, into the pack as `item`, which remembers where it
    /// came from. Naming the item is what makes a retry safe. An imported AMPS mission is refused (`mission_not_supported`).
    public func copyIntoPack(
        _ uuid: String, kind: String, record: String, item: String, name: String? = nil, summary: String? = nil, asUser: Int? = nil
    ) async throws -> Saved<PackItemReply> {
        try await save(
            "\(PackPaths.pack(uuid))/items",
            fields([
                ("source", .object(["kind": .string(kind), "client_uuid": .string(record)])), ("item", .string(item)),
                ("name", name.map(JSONTree.string)), ("summary", summary.map(JSONTree.string)),
            ]), asUser: asUser)
    }

    /// One item, whole.
    public func packItem(_ uuid: String, _ item: String, asUser: Int? = nil) async throws -> PackItemDto {
        try await (ask("GET", PackPaths.item(uuid, item), asUser: asUser) as ItemBody).item
    }

    /// Replaces a copied item's content with its library original as it is now. Only whoever copied it in may (`not_your_original`).
    public func updateFromOriginal(
        _ uuid: String, _ item: String, summary: String? = nil, asUser: Int? = nil
    ) async throws -> PackItemReply {
        try await ask(
            "POST", "\(PackPaths.item(uuid, item))/update-from-original", body: fields([("summary", summary.map(JSONTree.string))]),
            asUser: asUser)
    }

    /// Saves a copy of the item to the caller's own library, where it syncs like any record. Needs the `cloud_save` entitlement too.
    public func savePackItemToLibrary(
        _ uuid: String, _ item: String, name: String? = nil, asUser: Int? = nil
    ) async throws -> LibraryCopy {
        try await ask("POST", "\(PackPaths.item(uuid, item))/library", body: fields([("name", name.map(JSONTree.string))]), asUser: asUser)
    }

    // MARK: Members

    /// Adds someone who shares a team with the owner (the owner only). Anyone else is invited by email.
    @discardableResult
    public func addPackMember(_ uuid: String, user: Int, role: String = "editor", asUser: Int? = nil) async throws -> PackMember {
        let body = fields([("user_id", whole(user)), ("role", .string(role))])
        return try await (ask("POST", "\(PackPaths.pack(uuid))/members", body: body, asUser: asUser) as MemberBody).member
    }

    /// Changes a member's role (the owner only). `owner` hands the pack over, and the old owner stays as an editor.
    @discardableResult
    public func changePackMember(_ uuid: String, user: Int, role: String, asUser: Int? = nil) async throws -> PackMember {
        let body = fields([("role", .string(role))])
        return try await (ask("PUT", "\(PackPaths.pack(uuid))/members/\(user)", body: body, asUser: asUser) as MemberBody).member
    }

    /// Removes a member (the owner only), or leaves the pack (the caller's own id). The owner hands the pack over first.
    @discardableResult
    public func removePackMember(_ uuid: String, user: Int, asUser: Int? = nil) async throws -> StatusReply {
        try await ask("DELETE", "\(PackPaths.pack(uuid))/members/\(user)", asUser: asUser)
    }

    // MARK: Invitations

    /// The pack's invitations not yet answered (the owner only).
    public func packInvites(_ uuid: String, asUser: Int? = nil) async throws -> [Invite] {
        try await (ask("GET", "\(PackPaths.pack(uuid))/invites", asUser: asUser) as InvitesBody).invites
    }

    /// Invites anyone by email (the owner only). Inviting the same address again sends a new link in place of the old one.
    @discardableResult
    public func inviteToPack(_ uuid: String, email: String, role: String = "editor", asUser: Int? = nil) async throws -> Saved<InviteReply>
    {
        try await save(
            "\(PackPaths.pack(uuid))/invites", fields([("email", .string(email)), ("role", .string(role))]), asUser: asUser)
    }

    /// Sends a new link, good for another 14 days; the old one stops working.
    @discardableResult
    public func resendPackInvite(_ uuid: String, invite: Int, asUser: Int? = nil) async throws -> InviteReply {
        try await ask("POST", "\(PackPaths.pack(uuid))/invites/\(invite)/resend", asUser: asUser)
    }

    /// Withdraws an invitation (the owner only).
    @discardableResult
    public func revokePackInvite(_ uuid: String, invite: Int, asUser: Int? = nil) async throws -> Invite {
        try await (ask("DELETE", "\(PackPaths.pack(uuid))/invites/\(invite)", asUser: asUser) as InviteBody).invite
    }

    /// Invitations waiting for the caller, to a pack or a team.
    public func myInvites(asUser: Int? = nil) async throws -> [Invite] {
        try await (ask("GET", "/api/invites", asUser: asUser) as InvitesBody).invites
    }

    /// Accepts an invitation addressed to the caller. One already answered or withdrawn is 410 (`invite_gone`, `invite_expired`).
    public func acceptInvite(_ id: Int, asUser: Int? = nil) async throws -> InviteAccepted {
        try await ask("POST", "/api/invites/\(id)/accept", asUser: asUser)
    }

    @discardableResult
    public func declineInvite(_ id: Int, asUser: Int? = nil) async throws -> Invite {
        try await (ask("POST", "/api/invites/\(id)/decline", asUser: asUser) as InviteBody).invite
    }

    /// Accepts from an emailed or shared link's token, whichever address the caller signed in with.
    public func acceptInviteLink(_ token: String, asUser: Int? = nil) async throws -> InviteAccepted {
        try await ask("POST", "/api/invites/accept", body: fields([("token", .string(token))]), asUser: asUser)
    }

    // MARK: Teams

    /// The caller's teams, by name.
    public func listTeams(asUser: Int? = nil) async throws -> [TeamSummary] {
        try await (ask("GET", "/api/teams", asUser: asUser) as TeamsBody).teams
    }

    /// Makes a team the caller owns.
    public func createTeam(name: String, asUser: Int? = nil) async throws -> Team {
        try await ask("POST", "/api/teams", body: fields([("name", .string(name))]), asUser: asUser)
    }

    /// A team and its members. A team the caller is not in is a 404 (`team_not_found`).
    public func team(_ id: Int, asUser: Int? = nil) async throws -> Team { try await ask("GET", "/api/teams/\(id)", asUser: asUser) }

    /// Renames a team (its owner or an admin).
    @discardableResult
    public func renameTeam(_ id: Int, name: String, asUser: Int? = nil) async throws -> Team {
        try await ask("PUT", "/api/teams/\(id)", body: fields([("name", .string(name))]), asUser: asUser)
    }

    /// Deletes a team (its owner only). Packs shared with it stop being shared, each saying so in its log.
    @discardableResult
    public func deleteTeam(_ id: Int, asUser: Int? = nil) async throws -> StatusReply {
        try await ask("DELETE", "/api/teams/\(id)", asUser: asUser)
    }

    /// Changes a member's role (the owner only): `owner` hands the team over and the old owner becomes an admin.
    @discardableResult
    public func changeTeamMember(_ id: Int, user: Int, role: String, asUser: Int? = nil) async throws -> Team {
        try await ask("PUT", "/api/teams/\(id)/members/\(user)", body: fields([("role", .string(role))]), asUser: asUser)
    }

    /// Leaves the team (the caller's own id), or removes someone (the owner; an admin removes members only).
    @discardableResult
    public func removeTeamMember(_ id: Int, user: Int, asUser: Int? = nil) async throws -> StatusReply {
        try await ask("DELETE", "/api/teams/\(id)/members/\(user)", asUser: asUser)
    }

    /// The team's invitations not yet answered (its owner or an admin).
    public func teamInvites(_ id: Int, asUser: Int? = nil) async throws -> [Invite] {
        try await (ask("GET", "/api/teams/\(id)/invites", asUser: asUser) as InvitesBody).invites
    }

    /// Invites someone to the team by `email`, or with none makes a single-use link whose token is in this answer and never again.
    public func inviteToTeam(_ id: Int, email: String? = nil, role: String = "member", asUser: Int? = nil) async throws -> InviteReply {
        try await ask(
            "POST", "/api/teams/\(id)/invites", body: fields([("role", .string(role)), ("email", email.map(JSONTree.string))]),
            asUser: asUser)
    }

    @discardableResult
    public func revokeTeamInvite(_ id: Int, invite: Int, asUser: Int? = nil) async throws -> Invite {
        try await (ask("DELETE", "/api/teams/\(id)/invites/\(invite)", asUser: asUser) as InviteBody).invite
    }

    /// People who share a team with the caller, by name or sign-in address (2 to 100 characters). Nobody else is ever found.
    public func searchPeople(_ q: String, asUser: Int? = nil) async throws -> [UserBrief] {
        try await (ask("GET", "/api/users/search", query: [("q", q)], asUser: asUser) as UsersBody).users
    }

    // MARK: The pack engine's calls, answered as the server wrote them

    private func document(_ response: ApiResponse) throws -> JSONObject {
        guard let object = try? JSONTree.parse(utf8: response.body).objectValue else {
            throw ApiError(status: response.status, code: "unreadable_response", message: "The server's answer could not be read.")
        }
        return object
    }

    /// The pack whole, as `pack` returns it, but untyped.
    public func packDocument(_ uuid: String, asUser: Int) async throws -> JSONObject {
        try document(try await execute(Call("GET", PackPaths.pack(uuid), asUser: asUser)))
    }

    /// A page of the log after `since`, untyped. A catch-up nobody is waiting on passes `background`, so it waits while the server is
    /// busy with an analysis or a viewshed.
    public func packEventsDocument(
        _ uuid: String, since: Int, limit: Int = 500, background: Bool, asUser: Int
    ) async throws -> JSONObject {
        try document(
            try await execute(
                Call(
                    "GET", PackPaths.pack(uuid) + "/events", query: [("since", String(since)), ("limit", String(limit))],
                    priority: background ? .background : .normal, asUser: asUser)))
    }

    /// Sends a batch of operations, `{ops, base_seq}`, as it is. A refusal comes back as an `ApiError` whose `body` carries the rest of
    /// the server's answer.
    public func sendPackOps(_ uuid: String, batch: JSONObject, asUser: Int) async throws -> JSONObject {
        try document(try await execute(Call("POST", PackPaths.pack(uuid) + "/ops", body: .object(batch), asUser: asUser)))
    }
}
