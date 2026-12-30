import CoreJS
import Foundation
import Testing

@testable import CoreNetwork

/// Every successful response of the routes I2 types, recorded from the real server, read **strictly** by the type the client reads
/// it with: a field the server sends that the type does not read fails here (the client itself lets it pass, so an installed app
/// survives a newer server), so a type cannot quietly fall behind the server. As Android's `DtoFixtureTest`.
struct DtoFixtureTests {
    typealias Decoder = @Sendable (JSONTree) throws -> Void

    static func one<T: ServerBody>(_: T.Type) -> Decoder { { _ = try T.read($0, strict: true) } }
    static func many<T: ServerBody>(_: T.Type) -> Decoder { { _ = try T.list($0, strict: true) } }

    static let decoders: [String: Decoder] = [
        "config": one(AppConfig.self),
        "config: a chart build live": one(AppConfig.self),
        "login: android": one(TokenResponse.self),
        "login: web, which gets no refresh token": one(TokenResponse.self),
        "refresh": one(TokenResponse.self),
        "refresh: the same request again within the grace period": one(TokenResponse.self),
        "me": one(ApiUser.self),
        "sessions": one(SessionsBody.self),
        "lz: create": one(LzSummary.self),
        "lz: create again with the same identity": one(LzSummary.self),
        "lz: list": many(LzSummary.self),
        "lz: get": one(LzFull.self),
        "lz: update": one(LzSummary.self),
        "route: create": one(RouteSummary.self),
        "route: create again with the same identity": one(RouteSummary.self),
        "route: list": many(RouteSummary.self),
        "route: get": one(RouteFull.self),
        "route: update": one(RouteSummary.self),
        "pointset: create": one(PointSetSummary.self),
        "pointset: create again with the same identity": one(PointSetSummary.self),
        "pointset: list": many(PointSetSummary.self),
        "pointset: get": one(PointSetFull.self),
        "pointset: update": one(PointSetSummary.self),
        "brief: create": one(BriefSummary.self),
        "brief: create again with the same identity": one(BriefSummary.self),
        "brief: list": many(BriefSummary.self),
        "brief: get": one(BriefFull.self),
        "brief: update": one(BriefSummary.self),
        "threatset: create": one(ThreatSetSummary.self),
        "threatset: create again with the same identity": one(ThreatSetSummary.self),
        "threatset: list": many(ThreatSetSummary.self),
        "threatset: get": one(ThreatSetFull.self),
        "threatset: update": one(ThreatSetSummary.self),
        "document: upload": one(DocumentSummary.self),
        "document: upload again with the same identity": one(DocumentSummary.self),
        "document: an Excel file": one(DocumentSummary.self),
        "document: a scan": one(DocumentSummary.self),
        "document: list": many(DocumentSummary.self),
        "document: get": one(DocumentFull.self),
        "document: rename": one(DocumentSummary.self),
        "document: a new version": one(DocumentSummary.self),
        "aircraft: list with no profiles of my own": many(AircraftProfileDto.self),
        "aircraft: create": one(AircraftProfileDto.self),
        "aircraft: list": many(AircraftProfileDto.self),
        "aircraft: update": one(AircraftProfileDto.self),
        "packs": one(PacksBody.self),
        "pack: create": one(Pack.self),
        "pack: create again with the same uuid": one(Pack.self),
        "pack: get": one(Pack.self),
        "pack: get, where the live service runs": one(Pack.self),
        "pack: access": one(PackAccess.self),
        "pack: rename and describe": one(Pack.self),
        "pack: share with a team": one(Pack.self),
        "pack: finish": one(Pack.self),
        "pack: reopen": one(Pack.self),
        "pack: duplicate": one(Pack.self),
        "pack: delete": one(StatusReply.self),
        "ops: make an LZ, a route set and a point set": one(PackOpsResult.self),
        "ops: edits, one skipped, with the events after base_seq": one(PackOpsResult.self),
        "ops: the same batch again, answered from the log": one(PackOpsResult.self),
        "ops: a brief in a finished pack": one(PackOpsResult.self),
        "events: a page": one(PackEventPage.self),
        "events: the rest": one(PackEventPage.self),
        "seen": one(PackSeen.self),
        "item: copy in from the library": one(PackItemReply.self),
        "item: copy in again with the same item": one(PackItemReply.self),
        "item: get": one(ItemBody.self),
        "item: get, after the original and the copy both changed": one(ItemBody.self),
        "item: update from the original": one(PackItemReply.self),
        "item: save to the library": one(LibraryCopy.self),
        "member: add a teammate": one(MemberBody.self),
        "member: change a role": one(MemberBody.self),
        "member: hand the pack over": one(MemberBody.self),
        "member: remove": one(StatusReply.self),
        "pack invite: by email": one(InviteReply.self),
        "pack invite: the same address again": one(InviteReply.self),
        "pack invite: send again": one(InviteReply.self),
        "pack invite: withdraw": one(InviteBody.self),
        "pack invites": one(InvitesBody.self),
        "invites: mine, to a team": one(InvitesBody.self),
        "invites: mine, to a pack": one(InvitesBody.self),
        "invite: accept": one(InviteAccepted.self),
        "invite: accept from a link": one(InviteAccepted.self),
        "invite: decline": one(InviteBody.self),
        "teams": one(TeamsBody.self),
        "team: create": one(Team.self),
        "team: get": one(Team.self),
        "team: rename": one(Team.self),
        "team: delete": one(StatusReply.self),
        "team member: change a role": one(Team.self),
        "team member: remove": one(StatusReply.self),
        "team invite: a link": one(InviteReply.self),
        "team invite: by email": one(InviteReply.self),
        "team invite: withdraw": one(InviteBody.self),
        "team invites": one(InvitesBody.self),
        "users: search": one(UsersBody.self),
        "users: search finds only teammates": one(UsersBody.self),
        "pack document: upload": one(PackItemReply.self),
        "pack document: upload again with the same item": one(PackItemReply.self),
        "pack document: a new version": one(PackItemReply.self),
        "pack document: copied in from the Library": one(PackItemReply.self),
        "pack document: saved to the Library": one(LibraryCopy.self),
        "pack document: a pack with documents": one(Pack.self),
        "register": one(Accepted.self),
        "register: the same address again looks the same": one(Accepted.self),
        "verify-email": one(Done.self),
        "login: right after verifying": one(TokenResponse.self),
        "resend-verification": one(Accepted.self),
        "forgot-password": one(Accepted.self),
        "forgot-password: an address nobody has looks the same": one(Accepted.self),
        "reset-password": one(Done.self),
        "mil: me before the gate is cleared": one(ApiUser.self),
        "mil/request": one(Done.self),
        "mil/verify": one(MilVerifyBody.self),
        "sync: changes": one(ChangeFeed.self),
        "sync: nothing new": one(ChangeFeed.self),
        "sync: changes, with a brief": one(ChangeFeed.self),
        "sync: changes, with a set of threats": one(ChangeFeed.self),
        "sync: changes, with a document": one(ChangeFeed.self),
        "analyze-field": one(FieldAnalysis.self),
        "terrain-analysis": one(TerrainAnalysis.self),
        "terrain-analysis: no landing heading": one(TerrainAnalysis.self),
        "threat-mask": one(ThreatMaskDto.self),
        "threat-mask: nothing to show": one(ThreatMaskDto.self),
        "threat-mask: no radar sees anything at a band that is not viewable": one(ThreatMaskDto.self),
        "overlay-jobs: create": one(OverlayJobDto.self),
        "overlay-jobs: pieces": one(OverlayJobDto.self),
        "overlay-jobs: start": one(OverlayJobDto.self),
        "overlay-jobs: waiting to be made": one(OverlayJobDto.self),
        "overlay-jobs: made": one(OverlayJobDto.self),
        "overlay-jobs: failed": one(OverlayJobDto.self),
        "elevations": one(ElevationsResponse.self),
        "elevations: no points": one(ElevationsResponse.self),
        "elevations: sampling fails": one(ElevationsResponse.self),
        "route-winds": one(RouteWindsResponse.self),
        "route-winds: no points": one(RouteWindsResponse.self),
        "route-winds: no station answers": one(RouteWindsResponse.self),
        "weather": one(WeatherReportDto.self),
        "weather: the second station is nearer": one(WeatherReportDto.self),
        "weather: no station and no NOTAMs": one(WeatherReportDto.self),
        "weather: both services down": one(WeatherReportDto.self),
        "weather: the NOTAM search fails": one(WeatherReportDto.self),
    ]

    /// Successes of these routes that a later step reads (the weather at a planned time is the brief's, I9).
    static let later: Set<String> = [
        "weather: at a planned time, from the TAF", "weather: at a time no TAF covers, the observation",
    ]

    /// Successes whose body is a status the client does not read (it reads the status code alone).
    static let statusOnly: Set<String> = [
        "logout", "lz: delete", "route: delete", "pointset: delete", "brief: delete", "threatset: delete", "aircraft: delete",
        "account deletion",
        // Files, taken as they come.
        "threats-kmz", "threats-kmz: as kml", "generate-excel", "overlay-jobs: the file", "overlay-jobs: part of the file",
        "overlay-jobs: delete", "overlay-jobs: delete one that is gone", "pack document: its PDF", "document: its PDF",
        "document: its original",
        "document: delete",
        // Kept as the bytes their hash names, then read as page text (`thePageTextIsRead`).
        "document: its text", "pack document: its text",
    ]

    /// The routes this step's client calls. Every success recorded for them must have a decoder above.
    static let routes = [
        "/api/config", "/api/auth/", "/api/lz", "/api/routes", "/api/pointsets", "/api/briefs", "/api/threatsets",
        "/api/aircraft-profiles", "/api/sync/changes", "/api/analyze-field", "/api/terrain-analysis", "/api/elevations", "/api/weather",
        "/api/route-winds", "/api/threat-mask", "/api/threats-kmz", "/api/generate-excel",
        "/api/overlay-jobs", "/api/packs", "/api/teams", "/api/invites", "/api/users", "/api/documents",
    ]

    @Test(arguments: decoders.keys.sorted())
    func decodesStrictly(_ name: String) throws {
        let entry = Recorded.entry(name)
        #expect((200..<300).contains(entry.status))
        try Self.decoders[name]!(entry.body!)
    }

    @Test(arguments: ["document: its text", "pack document: its text"])
    func thePageTextIsRead(_ name: String) throws {
        let body = Recorded.entry(name).body!
        let text = try DocumentText(reading: Data(body.serializedUTF8))
        #expect(text.pages.count == body["pages"]?.arrayValue?.count && text.pages.contains { $0?.isEmpty == false })
        #expect(throws: ApiError.self) { try DocumentText(reading: Data("[]".utf8)) }
    }

    @Test func everySuccessOfTheseRoutesIsCovered() {
        let uncovered = Recorded.all.filter { entry in
            (200..<300).contains(entry.status) && Self.routes.contains { entry.path.hasPrefix($0) }
                && Self.decoders[entry.name] == nil && !Self.statusOnly.contains(entry.name) && !Self.later.contains(entry.name)
        }
        #expect(uncovered.map(\.name) == [])
    }

    @Test func aStrictReadNamesTheFieldItDoesNotKnow() throws {
        let me = Recorded.body("me").objectValue!.setting("added_later", .bool(true))
        #expect(throws: BodyError.self) { _ = try ApiUser.read(.object(me), strict: true) }
        // At run time a field a newer server adds is let pass.
        #expect(try ApiUser.read(.object(me)).id == Recorded.user().id)
    }

    @Test func aMissingFieldIsRefusedWithItsPath() {
        let me = Recorded.body("me").objectValue!.removing("email")
        do {
            _ = try ApiUser.read(.object(me))
            Issue.record("read a user with no email")
        } catch {
            #expect(error.description.contains("email"))
        }
    }

    @Test func theErrorBodiesSayWhatTheServerMeant() {
        #expect(ApiClient.map(Recorded.response("lz: update on a stale revision")).kind == .revisionConflict)
        #expect(ApiClient.map(Recorded.response("lz: update on a stale revision")).server?.isEmpty == false)
        #expect(ApiClient.map(Recorded.response("too many attempts")).status == 429)
        #expect(ApiClient.map(Recorded.response("login: wrong password")).code == "invalid_credentials")
        #expect(!ApiClient.isAuthRefusal(Recorded.response("login: wrong password")))
        #expect(!ApiClient.isAuthRefusal(Recorded.response("account deletion: refused without proof")))
        #expect(ApiClient.isAuthRefusal(Recorded.response("no token")))
        #expect(ApiClient.isAuthRefusal(Recorded.response("after logout, the token is refused")))
    }
}
