import CoreJS
import Foundation

// The routes the app calls, as functions (Android's `Endpoints.kt`). Each is one entry in `contracts/openapi.yaml`.
//
// A write carries an `Idempotency-Key`: the same key on a repeat tells the server it is the same write, so a retry after a lost
// answer is answered rather than refused as a conflict with itself. A caller that queues a write for later (the sync engine) passes
// the key it stored with it; otherwise one is made for this call.

private func revisionHeader(_ revision: Int?) -> [(String, String)] {
    revision.map { [("If-Match", "\"\($0)\"")] } ?? []
}

private func object(_ pairs: [(String, JSONTree?)]) -> JSONTree {
    .object(JSONObject(pairs.compactMap { pair in pair.1.map { (pair.0, $0) } }))
}

extension ApiClient {
    /// A fresh idempotency key.
    public nonisolated static func newKey() -> String { UUID().uuidString.lowercased() }

    // MARK: Before anyone signs in

    /// What the app needs before anyone signs in. `fresh` asks past every cache, or the answer's own 60-second max-age would hand back
    /// the charts of a build that has just changed (docs/VFR_CHARTS.md §4.5).
    public func config(fresh: Bool = false) async throws -> AppConfig {
        try decode(try await execute(Call("GET", "/api/config", auth: false, headers: fresh ? [("Cache-Control", "no-cache")] : [])))
    }

    // MARK: Account and sessions

    public func me() async throws -> ApiUser { try decode(try await execute(Call("GET", "/api/auth/me"))) }

    /// Asks the server who this is *now* and keeps the answer, in the store and on `state`. What the person may do changes on the
    /// server (an admin approves access, entitlements are switched off), and the app learns of it here.
    @discardableResult
    public func refreshUser() async throws -> ApiUser {
        let user = try await me()
        await updateUser(user)
        return user
    }

    // These are the routes a person meets before they are signed in, so none of them carries a token (except the `.mil` ones, which
    // are for an account that is signed in and has not yet cleared the affiliation gate). Registration is email-first: a name and an
    // address, a link in the email, and only then a password.

    /// Starts an account. The server's answer is the same whether or not the address is already in use.
    public func register(name: String, email: String) async throws -> Accepted {
        try decode(
            try await execute(
                Call("POST", "/api/auth/register", body: .object(["name": .string(name), "email": .string(email)]), auth: false)))
    }

    /// Confirms the address from the emailed link's `token`, and sets the first password. A wrong or spent token: `invalid_token`.
    public func verifyEmail(token: String, password: String) async throws -> Done {
        try decode(
            try await execute(
                Call(
                    "POST", "/api/auth/verify-email", body: .object(["token": .string(token), "password": .string(password)]),
                    auth: false)))
    }

    /// Sends the verification link again (at most one a minute, three an hour, per address).
    public func resendVerification(email: String) async throws -> Accepted {
        try decode(
            try await execute(Call("POST", "/api/auth/resend-verification", body: .object(["email": .string(email)]), auth: false)))
    }

    public func forgotPassword(email: String) async throws -> Accepted {
        try decode(try await execute(Call("POST", "/api/auth/forgot-password", body: .object(["email": .string(email)]), auth: false)))
    }

    /// Sets a new password from the emailed link's `token`. Every other session of the account ends.
    public func resetPassword(token: String, password: String) async throws -> Done {
        try decode(
            try await execute(
                Call(
                    "POST", "/api/auth/reset-password", body: .object(["token": .string(token), "password": .string(password)]),
                    auth: false)))
    }

    /// Emails a code to a `.mil` address, to clear the affiliation gate. Any `.mil` address will do; each clears one account.
    public func requestMilCode(email: String) async throws -> Done {
        try decode(try await execute(Call("POST", "/api/auth/mil/request", body: .object(["email": .string(email)]))))
    }

    /// Confirms the emailed code. The account is now cleared, and the returned user (also kept) says so.
    @discardableResult
    public func verifyMilCode(_ code: String) async throws -> ApiUser {
        let body: MilVerifyBody = try decode(
            try await execute(Call("POST", "/api/auth/mil/verify", body: .object(["code": .string(code)]))))
        await updateUser(body.user)
        return body.user
    }

    public func deviceSessions() async throws -> [DeviceSession] {
        let body: SessionsBody = try decode(try await execute(Call("GET", "/api/auth/sessions")))
        return body.sessions
    }

    /// Signs another of the person's devices out. The server answers 404 for a session that is not theirs.
    public func revokeSession(id: String) async throws {
        _ = try await execute(Call("DELETE", "/api/auth/sessions/" + id))
    }

    /// Deletes the account and everything saved under it, which the stores require. Irreversible, so the server wants proof it is the
    /// owner *now*: the password, or for an account with none a fresh Google ID token. The super-admin account cannot be deleted.
    public func deleteAccount(password: String? = nil, googleToken: String? = nil) async throws {
        _ = try await execute(
            Call(
                "DELETE", "/api/auth/me",
                body: object([
                    ("confirm", .string("DELETE")), ("password", password.map(JSONTree.string)),
                    ("google_token", googleToken.map(JSONTree.string)),
                ])))
        // The account is gone, and so is this session: say so rather than leave a token that will be refused.
        await logout()
    }

    // MARK: Saved records

    private func created<T: ServerBody>(_ response: ApiResponse) throws -> Saved<T> {
        Saved(value: try decode(response), created: response.status == 201)
    }

    private func write(_ method: String, _ path: String, body: JSONTree, revision: Int? = nil, key: String) async throws -> ApiResponse {
        try await execute(Call(method, path, body: body, headers: revisionHeader(revision) + [("Idempotency-Key", key)]))
    }

    private func delete(_ path: String, revision: Int?, key: String) async throws {
        _ = try await execute(Call("DELETE", path, headers: revisionHeader(revision) + [("Idempotency-Key", key)]))
    }

    public func listLzs() async throws -> [LzSummary] { try decodeList(try await execute(Call("GET", "/api/lz"))) }

    public func getLz(id: Int) async throws -> LzFull { try decode(try await execute(Call("GET", "/api/lz/\(id)"))) }

    /// Saves a new LZ. Pass the `clientUuid` the device chose and a retry after a lost answer returns the first record
    /// (`created` false) instead of making a second.
    public func createLz(
        name: String, lzData: JSONObject, clientUuid: String, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> Saved<
        LzSummary
    > {
        try created(
            try await write(
                "POST", "/api/lz",
                body: object([("name", .string(name)), ("lz_data", .object(lzData)), ("client_uuid", .string(clientUuid))]),
                key: idempotencyKey))
    }

    /// Edits an LZ on top of `baseRevision`, the revision the edit was made against. If the server has moved on, nothing is
    /// overwritten and `.revisionConflict` carries the server's copy. Without a revision the last writer wins, as on the web.
    public func updateLz(
        id: Int, baseRevision: Int?, name: String? = nil, lzData: JSONObject? = nil, idempotencyKey: String = ApiClient.newKey()
    )
        async throws -> LzSummary
    {
        try decode(
            try await write(
                "PUT", "/api/lz/\(id)", body: object([("name", name.map(JSONTree.string)), ("lz_data", lzData.map(JSONTree.object))]),
                revision: baseRevision, key: idempotencyKey))
    }

    /// Deletes an LZ. The server keeps a tombstone so other devices learn of it. Deleting twice is not an error.
    public func deleteLz(id: Int, baseRevision: Int? = nil, idempotencyKey: String = ApiClient.newKey()) async throws {
        try await delete("/api/lz/\(id)", revision: baseRevision, key: idempotencyKey)
    }

    // A saved route is a *set* of sketched routes under one name. The server takes it as `multipart/form-data` (the web's form), with
    // the routes as a JSON document in a text field. A mission also carries the AMPS file, as the `msnx` part.

    public func listRoutes() async throws -> [RouteSummary] { try decodeList(try await execute(Call("GET", "/api/routes"))) }

    public func getRoute(id: Int) async throws -> RouteFull { try decode(try await execute(Call("GET", "/api/routes/\(id)"))) }

    private func routeForm(
        _ method: String, _ path: String, fields: [(String, String?)], file: FormFile?, revision: Int?, key: String
    ) async throws -> ApiResponse {
        try await execute(
            Call(
                method, path, form: fields.compactMap { field in field.1.map { (field.0, $0) } }, file: file,
                headers: revisionHeader(revision) + [("Idempotency-Key", key)]))
    }

    public func createRoute(
        name: String, routeData: JSONObject, clientUuid: String, idempotencyKey: String = ApiClient.newKey()
    ) async throws
        -> Saved<RouteSummary>
    {
        try created(
            try await routeForm(
                "POST", "/api/routes",
                fields: [
                    ("name", name), ("kind", "sketch"), ("route_data", JSONTree.object(routeData).serialized), ("client_uuid", clientUuid),
                ],
                file: nil, revision: nil, key: idempotencyKey))
    }

    public func updateRoute(
        id: Int, baseRevision: Int?, name: String? = nil, routeData: JSONObject? = nil, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> RouteSummary {
        try decode(
            try await routeForm(
                "PUT", "/api/routes/\(id)", fields: [("name", name), ("route_data", routeData.map { JSONTree.object($0).serialized })],
                file: nil, revision: baseRevision, key: idempotencyKey))
    }

    public func deleteRoute(id: Int, baseRevision: Int? = nil, idempotencyKey: String = ApiClient.newKey()) async throws {
        try await delete("/api/routes/\(id)", revision: baseRevision, key: idempotencyKey)
    }

    /// Saves a new mission: an AMPS `.msnx` the person imported, the file the document. Like `createRoute`, a retry after a lost
    /// answer returns the first record.
    public func createMission(
        name: String, routeData: JSONObject, clientUuid: String, fileName: String, file: Data, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> Saved<RouteSummary> {
        try created(
            try await routeForm(
                "POST", "/api/routes",
                fields: [
                    ("name", name), ("kind", "mission"), ("route_data", JSONTree.object(routeData).serialized), ("client_uuid", clientUuid),
                ],
                file: FormFile(field: "msnx", name: fileName, bytes: file), revision: nil, key: idempotencyKey))
    }

    /// Edits a saved mission on top of `baseRevision`. A `file` given replaces the stored one.
    public func updateMission(
        id: Int, baseRevision: Int?, name: String? = nil, routeData: JSONObject? = nil, fileName: String? = nil, file: Data? = nil,
        idempotencyKey: String = ApiClient.newKey()
    ) async throws -> RouteSummary {
        try decode(
            try await routeForm(
                "PUT", "/api/routes/\(id)", fields: [("name", name), ("route_data", routeData.map { JSONTree.object($0).serialized })],
                file: file.map { FormFile(field: "msnx", name: fileName ?? "mission.msnx", bytes: $0) }, revision: baseRevision,
                key: idempotencyKey))
    }

    /// The `.msnx` bytes of a saved mission. A background call: it waits while the server is busy with an analysis.
    public func routeFile(id: Int) async throws -> Data {
        try await execute(Call("GET", "/api/routes/\(id)/file", priority: .background)).body
    }

    // A saved point set is the points of one `.LPS` import under a name. The server takes JSON, never looks inside the points, and
    // refuses a set with none: a set with no points is deleted, not saved.

    public func listPointSets() async throws -> [PointSetSummary] { try decodeList(try await execute(Call("GET", "/api/pointsets"))) }

    public func getPointSet(id: Int) async throws -> PointSetFull { try decode(try await execute(Call("GET", "/api/pointsets/\(id)"))) }

    public func createPointSet(
        name: String, points: JSONArray, clientUuid: String, idempotencyKey: String = ApiClient.newKey()
    ) async throws
        -> Saved<PointSetSummary>
    {
        try created(
            try await write(
                "POST", "/api/pointsets",
                body: object([("name", .string(name)), ("points", .array(points)), ("client_uuid", .string(clientUuid))]),
                key: idempotencyKey))
    }

    public func updatePointSet(
        id: Int, baseRevision: Int?, name: String? = nil, points: JSONArray? = nil, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> PointSetSummary {
        try decode(
            try await write(
                "PUT", "/api/pointsets/\(id)", body: object([("name", name.map(JSONTree.string)), ("points", points.map(JSONTree.array))]),
                revision: baseRevision, key: idempotencyKey))
    }

    public func deletePointSet(id: Int, baseRevision: Int? = nil, idempotencyKey: String = ApiClient.newKey()) async throws {
        try await delete("/api/pointsets/\(id)", revision: baseRevision, key: idempotencyKey)
    }

    // A brief kept in the Library, outside a mission pack (docs/MISSION_BRIEF.md §3). Every route needs `mission_brief`.

    public func listBriefs() async throws -> [BriefSummary] { try decodeList(try await execute(Call("GET", "/api/briefs"))) }

    public func getBrief(id: Int) async throws -> BriefFull { try decode(try await execute(Call("GET", "/api/briefs/\(id)"))) }

    public func createBrief(
        name: String, data: JSONObject, clientUuid: String, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> Saved<
        BriefSummary
    > {
        try created(
            try await write(
                "POST", "/api/briefs",
                body: object([("name", .string(name)), ("data", .object(data)), ("client_uuid", .string(clientUuid))]),
                key: idempotencyKey))
    }

    public func updateBrief(
        id: Int, baseRevision: Int?, name: String? = nil, data: JSONObject? = nil, idempotencyKey: String = ApiClient.newKey()
    )
        async throws -> BriefSummary
    {
        try decode(
            try await write(
                "PUT", "/api/briefs/\(id)", body: object([("name", name.map(JSONTree.string)), ("data", data.map(JSONTree.object))]),
                revision: baseRevision, key: idempotencyKey))
    }

    public func deleteBrief(id: Int, baseRevision: Int? = nil, idempotencyKey: String = ApiClient.newKey()) async throws {
        try await delete("/api/briefs/\(id)", revision: baseRevision, key: idempotencyKey)
    }

    // A named set of threats in the Library (AGENTS.md §2). Every route needs `threats`, and a create or an edit `cloud_save` too.

    public func listThreatSets() async throws -> [ThreatSetSummary] { try decodeList(try await execute(Call("GET", "/api/threatsets"))) }

    public func getThreatSet(id: Int) async throws -> ThreatSetFull { try decode(try await execute(Call("GET", "/api/threatsets/\(id)"))) }

    public func createThreatSet(
        name: String, data: JSONObject, clientUuid: String, idempotencyKey: String = ApiClient.newKey()
    ) async throws
        -> Saved<ThreatSetSummary>
    {
        try created(
            try await write(
                "POST", "/api/threatsets",
                body: object([("name", .string(name)), ("data", .object(data)), ("client_uuid", .string(clientUuid))]), key: idempotencyKey)
        )
    }

    public func updateThreatSet(
        id: Int, baseRevision: Int?, name: String? = nil, data: JSONObject? = nil, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> ThreatSetSummary {
        try decode(
            try await write(
                "PUT", "/api/threatsets/\(id)", body: object([("name", name.map(JSONTree.string)), ("data", data.map(JSONTree.object))]),
                revision: baseRevision, key: idempotencyKey))
    }

    public func deleteThreatSet(id: Int, baseRevision: Int? = nil, idempotencyKey: String = ApiClient.newKey()) async throws {
        try await delete("/api/threatsets/\(id)", revision: baseRevision, key: idempotencyKey)
    }

    // MARK: Aircraft profiles

    /// The master list, then the caller's own profiles.
    public func aircraftProfiles() async throws -> [AircraftProfileDto] {
        try decodeList(try await execute(Call("GET", "/api/aircraft-profiles")))
    }

    /// Makes one of the caller's own profiles from `fields`, the settable fields of its document (snake_case, as the server's).
    public func createAircraftProfile(
        fields: JSONObject, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> Saved<AircraftProfileDto> {
        try created(try await write("POST", "/api/aircraft-profiles", body: .object(fields), key: idempotencyKey))
    }

    public func updateAircraftProfile(
        id: Int, baseRevision: Int?, fields: JSONObject, idempotencyKey: String = ApiClient.newKey()
    ) async throws
        -> AircraftProfileDto
    {
        try decode(
            try await write("PUT", "/api/aircraft-profiles/\(id)", body: .object(fields), revision: baseRevision, key: idempotencyKey))
    }

    public func deleteAircraftProfile(id: Int, baseRevision: Int? = nil, idempotencyKey: String = ApiClient.newKey()) async throws {
        try await delete("/api/aircraft-profiles/\(id)", revision: baseRevision, key: idempotencyKey)
    }

    // MARK: Sync

    /// Everything of the caller's that changed after `since`, deletions included. Keep the returned cursor and send it next time;
    /// while `hasMore` is true, ask again at once. A pull is background work: it waits while heavy server work is running.
    public func changes(since: Int = 0, limit: Int? = nil) async throws -> ChangeFeed {
        var query = [("since", String(since))]
        if let limit { query.append(("limit", String(limit))) }
        return try decode(try await execute(Call("GET", "/api/sync/changes", query: query, priority: .background)))
    }

    func decodeList<T: ServerBody>(_ response: ApiResponse) throws -> [T] {
        do {
            return try T.list(try JSONTree.parse(utf8: response.body))
        } catch {
            throw ApiError(status: response.status, code: "unreadable_response", message: "The server's answer could not be read.")
        }
    }
}
