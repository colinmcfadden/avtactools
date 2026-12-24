import CoreJS
import Foundation

// What the server sends, one type per body in `contracts/openapi.yaml`, as Android's `Dto.kt`. Each is held to the real responses
// recorded in `contracts/fixtures/network/responses.json`, strictly: a test fails if the server sends a field a type here does not
// read. A document inside a body (an LZ's diagram, a route set, a brief) stays a JSON tree, whole: CoreModel reads it.

public struct ApiUser: ServerBody, Codable, Equatable {
    public var id: Int
    public var email: String
    public var name: String
    public var picture: String?
    public var emailVerified: Bool
    public var accountStatus: String?
    public var hasPassword: Bool
    public var role: String
    public var isAdmin: Bool
    public var isActive: Bool
    /// Entitlements. A missing key means enabled.
    public var features: [String: Bool]
    public var milEmail: String?
    public var affiliationVerified: Bool
    /// Whether the `.mil` / approval gate is cleared.
    public var accessOk: Bool

    public init(
        id: Int, email: String, name: String, picture: String? = nil, emailVerified: Bool = true, accountStatus: String? = "active",
        hasPassword: Bool = true, role: String = "user", isAdmin: Bool = false, isActive: Bool = true, features: [String: Bool] = [:],
        milEmail: String? = nil, affiliationVerified: Bool = false, accessOk: Bool = true
    ) {
        self.id = id
        self.email = email
        self.name = name
        self.picture = picture
        self.emailVerified = emailVerified
        self.accountStatus = accountStatus
        self.hasPassword = hasPassword
        self.role = role
        self.isAdmin = isAdmin
        self.isActive = isActive
        self.features = features
        self.milEmail = milEmail
        self.affiliationVerified = affiliationVerified
        self.accessOk = accessOk
    }

    public init(fields f: inout Fields) throws(BodyError) {
        id = try f.int("id")
        email = try f.string("email")
        name = try f.string("name")
        picture = try f.optionalString("picture")
        emailVerified = try f.bool("email_verified", default: false)
        accountStatus = try f.optionalString("account_status")
        hasPassword = try f.bool("has_password", default: false)
        role = try f.string("role")
        isAdmin = try f.bool("is_admin")
        isActive = try f.bool("is_active")
        features = try f.flags("features")
        milEmail = try f.optionalString("mil_email")
        affiliationVerified = try f.bool("affiliation_verified", default: false)
        accessOk = try f.bool("access_ok")
    }

    /// A feature is on unless the server says it is off.
    public func hasFeature(_ key: String) -> Bool { features[key] != false }
}

public struct TokenResponse: ServerBody {
    public var status: String
    public var accessToken: String
    /// Native clients only. Spent on use: the answer to a refresh carries the next one.
    public var refreshToken: String?
    /// Seconds a refresh token lives; each refresh extends it.
    public var refreshExpiresIn: Int?
    public var user: ApiUser

    public init(fields f: inout Fields) throws(BodyError) {
        status = try f.string("status")
        accessToken = try f.string("access_token")
        refreshToken = try f.optionalString("refresh_token")
        refreshExpiresIn = try f.optionalInt("refresh_expires_in")
        user = try f.body("user")
    }
}

/// A request the server accepted without saying what it did. For sign-up, resending a link and a password reset it never says
/// whether an address has an account, so a screen must not claim more than "if the address is eligible…".
public struct Accepted: ServerBody {
    public var status: String
    public var message: String
    /// Present on sign-up: the account cannot be used until the emailed link is followed.
    public var requiresVerification: Bool

    public init(fields f: inout Fields) throws(BodyError) {
        status = try f.string("status")
        message = try f.string("message")
        requiresVerification = try f.bool("requires_verification", default: false)
    }
}

/// A request that was carried out. `message` is for the person.
public struct Done: ServerBody {
    public var status: String
    public var message: String

    public init(fields f: inout Fields) throws(BodyError) {
        status = try f.string("status")
        message = try f.string("message")
    }
}

public struct MilVerifyBody: ServerBody {
    public var status: String
    public var user: ApiUser

    public init(fields f: inout Fields) throws(BodyError) {
        status = try f.string("status")
        user = try f.body("user")
    }
}

/// One signed-in device.
public struct DeviceSession: ServerBody, Equatable {
    public var id: String
    public var client: String?
    public var createdAt: String
    public var lastActiveAt: String
    /// This device.
    public var current: Bool

    public init(fields f: inout Fields) throws(BodyError) {
        id = try f.string("id")
        client = try f.optionalString("client")
        createdAt = try f.string("created_at")
        lastActiveAt = try f.string("last_active_at")
        current = try f.bool("current")
    }
}

public struct SessionsBody: ServerBody {
    public var sessions: [DeviceSession]
    public init(fields f: inout Fields) throws(BodyError) { sessions = try f.bodies("sessions") }
}

public struct AppConfig: ServerBody, Equatable {
    public var configVersion: Int
    public var serverVersion: String
    public var minAppVersion: MinAppVersion
    public var maintenance: Maintenance
    public var services: Services
    public var mapbox: Mapbox
    /// The API the server serves now (`contracts/openapi.yaml`'s `info.version`); absent from a server older than it, which serves API 1.
    public var apiVersion: String?
    /// Every API major the server still answers; absent from a server older than the field.
    public var apiMajors: [Int]?
    /// The server's own VFR chart tiles (docs/VFR_CHARTS.md §4.5), sent only while a build is live.
    public var charts: Charts?

    public init(
        configVersion: Int = 1, serverVersion: String = "test", minAppVersion: MinAppVersion = MinAppVersion(),
        maintenance: Maintenance = Maintenance(), services: Services = Services(), mapbox: Mapbox = Mapbox(), apiVersion: String? = nil,
        apiMajors: [Int]? = nil, charts: Charts? = nil
    ) {
        self.configVersion = configVersion
        self.serverVersion = serverVersion
        self.minAppVersion = minAppVersion
        self.maintenance = maintenance
        self.services = services
        self.mapbox = mapbox
        self.apiVersion = apiVersion
        self.apiMajors = apiMajors
        self.charts = charts
    }

    public init(fields f: inout Fields) throws(BodyError) {
        configVersion = try f.int("configVersion")
        serverVersion = try f.string("serverVersion")
        minAppVersion = try f.body("minAppVersion")
        maintenance = try f.body("maintenance")
        services = try f.body("services")
        mapbox = try f.body("mapbox")
        apiVersion = try f.optionalString("apiVersion")
        apiMajors = try f.optionalInts("apiMajors")
        charts = try f.optionalBody("charts")
    }

    public struct MinAppVersion: ServerBody, Equatable {
        public var android: String?
        public var ios: String?
        public init(android: String? = nil, ios: String? = nil) {
            self.android = android
            self.ios = ios
        }
        public init(fields f: inout Fields) throws(BodyError) {
            android = try f.optionalString("android")
            ios = try f.optionalString("ios")
        }
    }

    public struct Maintenance: ServerBody, Equatable {
        public var active: Bool
        public var message: String?
        public init(active: Bool = false, message: String? = nil) {
            self.active = active
            self.message = message
        }
        public init(fields f: inout Fields) throws(BodyError) {
            active = try f.bool("active")
            message = try f.optionalString("message")
        }
    }

    public struct Services: ServerBody, Equatable {
        public var lidarBuilds: Bool
        public var packs: Bool
        /// Whether the server turns a Word, Excel or PowerPoint file into a PDF; false from a server older than documents.
        public var documentConversion: Bool
        public init(lidarBuilds: Bool = false, packs: Bool = false, documentConversion: Bool = false) {
            self.lidarBuilds = lidarBuilds
            self.packs = packs
            self.documentConversion = documentConversion
        }
        public init(fields f: inout Fields) throws(BodyError) {
            lidarBuilds = try f.bool("lidarBuilds")
            packs = try f.bool("packs")
            documentConversion = try f.bool("documentConversion", default: false)
        }
    }

    public struct Mapbox: ServerBody, Equatable {
        public var publicToken: String?
        public init(publicToken: String? = nil) { self.publicToken = publicToken }
        public init(fields f: inout Fields) throws(BodyError) { publicToken = try f.optionalString("publicToken") }
    }

    public struct Charts: ServerBody, Equatable {
        public var vfr: Vfr
        public init(fields f: inout Fields) throws(BodyError) { vfr = try f.body("vfr") }

        /// The live build: `tiles` and `coverage` relative to the API's root (no `/api`), `tileSize` with `minZoom` and `maxZoom` in
        /// MapLibre's levels, `effective` and `expires` instants in UTC, `bounds` `[west, south, east, north]`, and `fallback` the
        /// rectangles where the ArcGIS service is drawn instead (docs/VFR_CHARTS.md §4.6).
        public struct Vfr: ServerBody, Equatable {
            public var build: String
            public var cycle: String
            public var tiles: String
            public var tileSize: Int
            public var minZoom: Int
            public var maxZoom: Int
            public var effective: String
            public var expires: String
            public var coverage: String
            public var bounds: [Double]
            public var fallback: [[Double]]

            public init(fields f: inout Fields) throws(BodyError) {
                build = try f.string("build")
                cycle = try f.string("cycle")
                tiles = try f.string("tiles")
                tileSize = try f.int("tileSize")
                minZoom = try f.int("minZoom")
                maxZoom = try f.int("maxZoom")
                effective = try f.string("effective")
                expires = try f.string("expires")
                coverage = try f.string("coverage")
                bounds = try f.doubles("bounds")
                fallback = try f.doubleLists("fallback")
            }
        }
    }
}

/// What every saved record's summary carries: its server id, name, times, identity and revision.
public struct RecordSummary: ServerBody, Equatable {
    public var id: Int
    public var name: String
    public var createdAt: String
    public var updatedAt: String
    /// The record's identity: the device's own if it sent one.
    public var clientUuid: String
    /// Bumped by every change.
    public var revision: Int

    public init(fields f: inout Fields) throws(BodyError) {
        id = try f.int("id")
        name = try f.string("name")
        createdAt = try f.string("created_at")
        updatedAt = try f.string("updated_at")
        clientUuid = try f.string("client_uuid")
        revision = try f.int("revision")
    }
}

/// A saved LZ without its diagram.
public typealias LzSummary = RecordSummary
/// A saved mission brief without its document.
public typealias BriefSummary = RecordSummary

public struct LzFull: ServerBody {
    public var summary: RecordSummary
    /// The diagram document, schema 2. Opaque here; CoreModel reads it.
    public var lzData: JSONObject

    public init(fields f: inout Fields) throws(BodyError) {
        summary = try RecordSummary(fields: &f)
        lzData = try f.object("lz_data")
    }
}

/// A saved set of sketched routes, or an imported mission, without its routes.
public struct RouteSummary: ServerBody, Equatable {
    public var summary: RecordSummary
    /// `sketch`, or `mission` (which also holds the AMPS file the person imported).
    public var kind: String
    public var fileName: String?
    public var hasFile: Bool

    public init(fields f: inout Fields) throws(BodyError) {
        summary = try RecordSummary(fields: &f)
        kind = try f.string("kind")
        fileName = try f.optionalString("file_name")
        hasFile = try f.bool("has_file")
    }
}

public struct RouteFull: ServerBody {
    public var route: RouteSummary
    /// A sketch's `{version: 1, routes: [...]}`; a mission's is a display summary. Opaque here; CoreModel reads it.
    public var routeData: JSONObject

    public init(fields f: inout Fields) throws(BodyError) {
        route = try RouteSummary(fields: &f)
        routeData = try f.object("route_data")
    }
}

/// A saved set of local points without its points. Its colour and whether it is shown are not saved: each device keeps its own.
public struct PointSetSummary: ServerBody, Equatable {
    public var summary: RecordSummary
    public var pointCount: Int

    public init(fields f: inout Fields) throws(BodyError) {
        summary = try RecordSummary(fields: &f)
        pointCount = try f.int("point_count")
    }
}

public struct PointSetFull: ServerBody {
    public var set: PointSetSummary
    /// The points as the web keeps them. Opaque here; CoreModel reads them.
    public var points: JSONArray

    public init(fields f: inout Fields) throws(BodyError) {
        set = try PointSetSummary(fields: &f)
        points = try f.array("points")
    }
}

public struct BriefFull: ServerBody {
    public var summary: RecordSummary
    /// The brief document (docs/MISSION_BRIEF.md §2.2). Opaque here.
    public var data: JSONObject

    public init(fields f: inout Fields) throws(BodyError) {
        summary = try RecordSummary(fields: &f)
        data = try f.object("data")
    }
}

/// A saved set of threats without its document (`/api/threatsets`).
public struct ThreatSetSummary: ServerBody, Equatable {
    public var summary: RecordSummary
    public var threatCount: Int

    public init(fields f: inout Fields) throws(BodyError) {
        summary = try RecordSummary(fields: &f)
        threatCount = try f.int("threat_count")
    }
}

public struct ThreatSetFull: ServerBody {
    public var set: ThreatSetSummary
    /// The set's document, `{version, threats}`, as the web saves it. Opaque here.
    public var data: JSONObject

    public init(fields f: inout Fields) throws(BodyError) {
        set = try ThreatSetSummary(fields: &f)
        data = try f.object("data")
    }
}

/// An airframe profile: the admin's master list, or one of the caller's own. The whole body is kept too (`json`), since a profile
/// syncs as its document.
public struct AircraftProfileDto: ServerBody {
    public var id: Int
    public var slug: String
    public var name: String
    public var designation: String
    public var iconKey: String
    public var isSystem: Bool
    public var rotorDiameterM: Double
    public var rotorTipClearanceM: Double
    public var defaultAirspeedKts: Double
    public var defaultAirspeedType: String
    public var maxIndicatedKts: Double
    public var defaultAltitudeFt: Double
    public var defaultAltitudeRef: String
    public var minAltitudeFtMsl: Double
    public var maxAltitudeFtMsl: Double
    public var defaultFuelFlowLbHr: Double
    public var defaultGrossWeightLb: Double
    public var perfSource: String
    public var ampsVehicleDescription: String?
    public var hasTemplate: Bool
    public var templateKind: String?
    public var templateName: String?
    public var sortOrder: Int
    /// The caller's own profiles only: the master list does not sync.
    public var clientUuid: String?
    public var revision: Int?
    public var json: JSONObject

    public init(fields f: inout Fields) throws(BodyError) {
        json = f.object
        id = try f.int("id")
        slug = try f.string("slug")
        name = try f.string("name")
        designation = try f.string("designation")
        iconKey = try f.string("icon_key")
        isSystem = try f.bool("is_system")
        rotorDiameterM = try f.double("rotor_diameter_m")
        rotorTipClearanceM = try f.double("rotor_tip_clearance_m")
        defaultAirspeedKts = try f.double("default_airspeed_kts")
        defaultAirspeedType = try f.string("default_airspeed_type")
        maxIndicatedKts = try f.double("max_indicated_kts")
        defaultAltitudeFt = try f.double("default_altitude_ft")
        defaultAltitudeRef = try f.string("default_altitude_ref")
        minAltitudeFtMsl = try f.double("min_altitude_ft_msl")
        maxAltitudeFtMsl = try f.double("max_altitude_ft_msl")
        defaultFuelFlowLbHr = try f.double("default_fuel_flow_lb_hr")
        defaultGrossWeightLb = try f.double("default_gross_weight_lb")
        perfSource = try f.string("perf_source")
        ampsVehicleDescription = try f.optionalString("amps_vehicle_description")
        hasTemplate = try f.bool("has_template")
        templateKind = try f.optionalString("template_kind")
        templateName = try f.optionalString("template_name")
        sortOrder = try f.int("sort_order")
        clientUuid = try f.optionalString("client_uuid")
        revision = try f.optionalInt("revision")
    }
}

/// One changed record in the sync feed. `type` is `lz`, `route`, `pointset`, `aircraft`, `brief` or `threatset`.
public struct SyncChange: ServerBody {
    public var type: String
    public var id: Int
    public var clientUuid: String
    public var revision: Int
    /// A tombstone: the record is gone. Its `name` is empty and its `data` is empty.
    public var deleted: Bool
    public var name: String
    public var createdAt: String?
    public var updatedAt: String?
    /// This change's place in the account's order.
    public var seq: Int
    /// Routes only: `sketch` or `mission`.
    public var kind: String?
    public var fileName: String?
    public var hasFile: Bool
    /// The LZ's diagram, the route's data, the point set's points or the profile, per `type`.
    public var data: JSONTree

    public init(
        type: String, id: Int, clientUuid: String, revision: Int, deleted: Bool, name: String, createdAt: String? = nil,
        updatedAt: String? = nil, seq: Int, kind: String? = nil, fileName: String? = nil, hasFile: Bool = false, data: JSONTree = .null
    ) {
        self.type = type
        self.id = id
        self.clientUuid = clientUuid
        self.revision = revision
        self.deleted = deleted
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.seq = seq
        self.kind = kind
        self.fileName = fileName
        self.hasFile = hasFile
        self.data = data
    }

    public init(fields f: inout Fields) throws(BodyError) {
        type = try f.string("type")
        id = try f.int("id")
        clientUuid = try f.string("client_uuid")
        revision = try f.int("revision")
        deleted = try f.bool("deleted")
        name = try f.string("name")
        createdAt = try f.optionalString("created_at")
        updatedAt = try f.optionalString("updated_at")
        seq = try f.int("seq")
        kind = try f.optionalString("kind")
        fileName = try f.optionalString("file_name")
        hasFile = try f.bool("has_file", default: false)
        data = f.tree("data") ?? .null
    }
}

public struct ChangeFeed: ServerBody {
    /// Send this as `since` next time. Equals `since` when nothing changed.
    public var cursor: Int
    /// Ask again at once.
    public var hasMore: Bool
    public var changes: [SyncChange]

    public init(cursor: Int, hasMore: Bool, changes: [SyncChange]) {
        self.cursor = cursor
        self.hasMore = hasMore
        self.changes = changes
    }

    public init(fields f: inout Fields) throws(BodyError) {
        cursor = try f.int("cursor")
        hasMore = try f.bool("has_more")
        changes = try f.bodies("changes")
    }
}

/// The result of saving something that may already exist: `created` is false when the server already had one with this identity.
public struct Saved<Value: Sendable>: Sendable {
    public var value: Value
    public var created: Bool
}
