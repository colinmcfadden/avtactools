import CoreJS
import Foundation

// The LZ/PZ's server calls' bodies (Android's Dto.kt, *Terrain analysis* and *Weather*), held to `network/responses.json` strictly.

extension Fields {
    /// A list of numbers with nulls among them (a profile's heights, `/api/elevations`' answer).
    public mutating func optionalDoubles(_ key: String) throws(BodyError) -> [Double?] {
        var out: [Double?] = []
        for element in try array(key) {
            switch element {
            case .null: out.append(nil)
            case .number(let n): out.append(n.value)
            default: throw fail(key, "not a list of numbers")
            }
        }
        return out
    }

    public mutating func optionalDoubleList(_ key: String) throws(BodyError) -> [Double]? {
        guard let array = try optionalArray(key) else { return nil }
        var out: [Double] = []
        for element in array {
            guard case .number(let n) = element else { throw fail(key, "not a list of numbers") }
            out.append(n.value)
        }
        return out
    }

    /// The value as sent, a null read as none.
    public mutating func raw(_ key: String) -> JSONTree? {
        guard let value = tree(key), !value.isNull else { return nil }
        return value
    }
}

/// What `/api/analyze-field` found: the polygon of the landing area and the ground elevation there.
public struct FieldAnalysis: ServerBody, Equatable {
    public var status: String
    /// The area as `[lat, lon]` pairs, in the order the model traced it.
    public var suggestedLz: [[Double]]
    /// Feet, as the server writes it: whole feet as text, or `TBD` when the elevation service could not be reached.
    public var elevation: String
    public var message: String

    public init(status: String = "success", suggestedLz: [[Double]], elevation: String, message: String = "") {
        self.status = status
        self.suggestedLz = suggestedLz
        self.elevation = elevation
        self.message = message
    }

    public init(fields f: inout Fields) throws(BodyError) {
        status = try f.string("status")
        suggestedLz = try f.doubleLists("suggested_lz")
        elevation = try f.string("elevation")
        message = try f.string("message")
    }
}

public struct SlopeStats: ServerBody, Equatable {
    public var maxDeg: Double
    public var p95Deg: Double
    public var areaOver6Pct: Double
    public var areaOver10Pct: Double
    public var areaOver15Pct: Double
    public var sampleCount: Int
    public var sampleAreaM2: Double

    public init(fields f: inout Fields) throws(BodyError) {
        maxDeg = try f.double("maxDeg")
        p95Deg = try f.double("p95Deg")
        areaOver6Pct = try f.double("areaOver6Pct")
        areaOver10Pct = try f.double("areaOver10Pct")
        areaOver15Pct = try f.double("areaOver15Pct")
        sampleCount = try f.int("sampleCount")
        sampleAreaM2 = try f.double("sampleAreaM2")
    }
}

/// Slope along and across a landing heading, against the UH-60 limits.
public struct DirectionalSlope: ServerBody, Equatable {
    public var headingDeg: Double
    public var noseHighMaxDeg: Double
    public var noseLowMaxDeg: Double
    public var crossSlopeMaxDeg: Double
    public var noseHighOverLimitPct: Double
    public var noseLowOverLimitPct: Double
    public var crossSlopeOverLimitPct: Double

    public init(fields f: inout Fields) throws(BodyError) {
        headingDeg = try f.double("headingDeg")
        noseHighMaxDeg = try f.double("noseHighMaxDeg")
        noseLowMaxDeg = try f.double("noseLowMaxDeg")
        crossSlopeMaxDeg = try f.double("crossSlopeMaxDeg")
        noseHighOverLimitPct = try f.double("noseHighOverLimitPct")
        noseLowOverLimitPct = try f.double("noseLowOverLimitPct")
        crossSlopeOverLimitPct = try f.double("crossSlopeOverLimitPct")
    }
}

/// The steepest slope over the landing zone for one whole `heading` (0..359), degrees to 0.1: nose high is the ground rising ahead.
public struct HeadingSlopeDto: ServerBody, Equatable {
    public var heading: Int
    public var noseHighMaxDeg: Double
    public var noseLowMaxDeg: Double
    public var crossSlopeMaxDeg: Double

    public init(fields f: inout Fields) throws(BodyError) {
        heading = try f.int("heading")
        noseHighMaxDeg = try f.double("noseHighMaxDeg")
        noseLowMaxDeg = try f.double("noseLowMaxDeg")
        crossSlopeMaxDeg = try f.double("crossSlopeMaxDeg")
    }
}

/// One piece of a contour line: its height in feet, whether it is major (every fifth) and inside the boundary, its points as
/// `[lat, lon]`, and where the height's number goes, on at most one piece of a height.
public struct ContourLine: ServerBody, Equatable {
    public var elevationFt: Int
    public var major: Bool
    public var inside: Bool
    public var points: [[Double]]
    public var label: [Double]?

    public init(fields f: inout Fields) throws(BodyError) {
        elevationFt = try f.int("elevationFt")
        major = try f.bool("major")
        inside = try f.bool("inside")
        points = try f.doubleLists("points")
        label = try f.optionalDoubleList("label")
    }
}

public struct SlopeContours: ServerBody, Equatable {
    public var intervalFt: Int
    public var lines: [ContourLine]

    public init(fields f: inout Fields) throws(BodyError) {
        intervalFt = try f.int("intervalFt")
        lines = try f.bodies("lines")
    }
}

/// The ground along one line through the LZ's middle at `heading` (0..179, true).
public struct ProfileLineDto: ServerBody, Equatable {
    public var heading: Int
    public var elevationsFt: [Double?]
    public var lz: [Double]?

    public init(fields f: inout Fields) throws(BodyError) {
        heading = try f.int("heading")
        elevationsFt = try f.optionalDoubles("elevationsFt")
        lz = try f.optionalDoubleList("lz")
    }
}

public struct SlopeProfilesDto: ServerBody, Equatable {
    public var center: [Double]
    public var stepM: Double
    public var halfLengthM: Double
    public var headingStepDeg: Int
    public var lines: [ProfileLineDto]

    public init(fields f: inout Fields) throws(BodyError) {
        center = try f.doubles("center")
        stepM = try f.double("stepM")
        halfLengthM = try f.double("halfLengthM")
        headingStepDeg = try f.int("headingStepDeg")
        lines = try f.bodies("lines")
    }
}

public struct Uh60Limits: ServerBody, Equatable {
    public var noseHigh: Double
    public var noseLow: Double
    public var crossSlope: Double

    public init(fields f: inout Fields) throws(BodyError) {
        noseHigh = try f.double("noseHigh")
        noseLow = try f.double("noseLow")
        crossSlope = try f.double("crossSlope")
    }
}

public struct SlopeThresholds: ServerBody, Equatable {
    /// The band edges the raster is coloured by, degrees.
    public var bands: [Double]
    public var uh60: Uh60Limits

    public init(fields f: inout Fields) throws(BodyError) {
        bands = try f.doubles("bands")
        uh60 = try f.body("uh60")
    }
}

/// What `/api/terrain-analysis` returns: a banded slope raster over `bounds` and the numbers behind it.
public struct TerrainAnalysis: ServerBody, Equatable {
    public var status: String
    /// A `data:image/png;base64,` raster, transparent outside the polygon.
    public var overlay: String
    /// `[[south, west], [north, east]]` of the raster.
    public var bounds: [[Double]]
    /// Which terrain source answered, shown with the numbers so two sources are never mixed silently.
    public var source: String
    public var resolutionM: Double
    public var verticalDatum: String
    public var stats: SlopeStats
    /// Nil when no landing heading was sent.
    public var directional: DirectionalSlope?
    /// The steepest slope for every whole heading; nil from a server older than the field.
    public var byHeading: [HeadingSlopeDto]?
    public var contours: SlopeContours?
    public var profiles: SlopeProfilesDto?
    public var thresholds: SlopeThresholds

    public init(fields f: inout Fields) throws(BodyError) {
        status = try f.string("status")
        overlay = try f.string("overlay")
        bounds = try f.doubleLists("bounds")
        source = try f.string("source")
        resolutionM = try f.double("resolutionM")
        verticalDatum = try f.string("verticalDatum")
        stats = try f.body("stats")
        directional = try f.optionalBody("directional")
        byHeading = f.raw("byHeading") == nil ? nil : try f.bodies("byHeading")
        contours = try f.optionalBody("contours")
        profiles = try f.optionalBody("profiles")
        thresholds = try f.body("thresholds")
    }
}

/// What `/api/elevations` answered: one elevation in whole feet for each point, `null` where its tile could not be read.
public struct ElevationsResponse: ServerBody, Equatable {
    public var elevationsFt: [Double?]
    /// Set when sampling failed outright (still a 200, every elevation null): words for a log, not a person.
    public var error: String?

    public init(fields f: inout Fields) throws(BodyError) {
        elevationsFt = try f.optionalDoubles("elevationsFt")
        error = try f.optionalString("error")
    }
}

/// What `/api/route-winds` found for one point: the nearest station's wind (where it blows FROM, whole degrees true, 0 when variable),
/// from its latest observation (`METAR`) or its forecast (`TAF`), and that observation's temperature.
public struct PointWindDto: ServerBody, Equatable {
    public var dirTrue: Int
    public var speedKts: Double
    public var variable: Bool
    public var tempC: Double?
    public var station: String?
    public var source: String
    public var distanceMiles: Double

    public init(fields f: inout Fields) throws(BodyError) {
        dirTrue = try f.int("dirTrue")
        speedKts = try f.double("speedKts")
        variable = try f.bool("variable")
        tempC = try f.optionalDouble("tempC")
        station = try f.optionalString("station")
        source = try f.string("source")
        distanceMiles = try f.double("distanceMiles")
    }
}

/// What `/api/route-winds` answered: a wind for each point a station was found for, by the id it was asked under.
public struct RouteWindsResponse: ServerBody, Equatable {
    public var winds: [(id: String, wind: PointWindDto)]

    public init(fields f: inout Fields) throws(BodyError) {
        winds = []
        for entry in try f.object("winds") {
            winds.append((entry.key, try PointWindDto.read(entry.value, strict: f.strict, path: "$.winds." + entry.key)))
        }
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.winds.count == b.winds.count && zip(a.winds, b.winds).allSatisfy { $0.id == $1.id && $0.wind == $1.wind }
    }
}

/// One point a wind is asked for: its id, where, and the instant it is wanted (ISO, UTC), nil for now.
public struct WindQuestion: Equatable, Sendable {
    public var id: String
    public var lat: Double
    public var lon: Double
    public var time: String?

    public init(id: String, lat: Double, lon: Double, time: String?) {
        self.id = id
        self.lat = lat
        self.lon = lon
        self.time = time
    }
}

/// What `/api/weather` says about a position. The services behind it are other people's, so it always answers with what could be had:
/// no station is `station_id` `TIMEOUT` with null numbers, and the NOTAMs are an object of lists by feature or a sentence. A few fields
/// are a number or text (`VRB`, `10+`, `--`), so they are kept as sent; `WeatherMapping` reads them.
public struct WeatherReportDto: ServerBody, Equatable {
    public var stationId: String
    public var name: String
    public var tempC: JSONTree?
    public var dewpC: JSONTree?
    public var windSpeedKts: JSONTree?
    public var windDir: JSONTree?
    public var windGustKts: JSONTree?
    public var visSm: JSONTree?
    public var pressure: JSONTree?
    public var flightCategory: String?
    public var rawMetar: String?
    public var distanceMiles: JSONTree?
    public var notams: JSONTree?

    public init(fields f: inout Fields) throws(BodyError) {
        stationId = try f.string("station_id")
        name = try f.string("name")
        tempC = f.raw("temp_c")
        dewpC = f.raw("dewp_c")
        windSpeedKts = f.raw("wind_spd_kts")
        windDir = f.raw("wind_dir")
        windGustKts = f.raw("wind_gust_kts")
        visSm = f.raw("vis_sm")
        pressure = f.raw("pressure")
        flightCategory = try f.optionalString("flight_category")
        rawMetar = try f.optionalString("raw_metar")
        distanceMiles = f.raw("distance_miles")
        notams = f.raw("notams")
    }
}

extension ApiClient {
    /// Finds the landing area round a target (the segmentation model) and the ground's elevation there. Heavy work: background calls
    /// wait for it. A 400 means no area was found at the point; anything else is a failure to try again.
    public func analyzeField(at: LatLonPoint) async throws -> FieldAnalysis {
        try decode(
            try await execute(
                Call(
                    "POST", "/api/analyze-field",
                    body: .object(JSONObject([("lat", .number(JSONNumber(at.lat))), ("lon", .number(JSONNumber(at.lon)))])))))
    }

    /// Slope over a landing-zone boundary (at least three points). Heavy work, as `analyzeField`.
    public func terrainAnalysis(polygon: [LatLonPoint], landingHeadingDeg: Double? = nil) async throws -> TerrainAnalysis {
        var body = JSONObject([
            (
                "polygon",
                .array(
                    JSONArray(
                        polygon.map { .array(JSONArray([.number(JSONNumber($0.lat)), .number(JSONNumber($0.lon))])) }))
            )
        ])
        if let landingHeadingDeg { body = body.setting("landingHeading", .number(JSONNumber(landingHeadingDeg))) }
        return try decode(try await execute(Call("POST", "/api/terrain-analysis", body: .object(body))))
    }

    /// Ground elevation in feet at each point, in order, nil where the server could not read it. An empty list asks nothing.
    public func elevations(_ points: [LatLonPoint]) async throws -> [Double?] {
        if points.isEmpty { return [] }
        let list = JSONArray(
            points.map { .object(JSONObject([("lat", .number(JSONNumber($0.lat))), ("lon", .number(JSONNumber($0.lon)))])) })
        let answer: ElevationsResponse = try decode(
            try await execute(Call("POST", "/api/elevations", body: .object(JSONObject([("points", .array(list))])))))
        return answer.elevationsFt
    }

    /// The wind at each of `points` from the nearest station: the latest observation, or the forecast for a point wanted more than about
    /// half an hour ahead. A point no station was found for is not in the answer. An empty list asks nothing.
    public func routeWinds(_ points: [WindQuestion]) async throws -> [(id: String, wind: PointWindDto)] {
        if points.isEmpty { return [] }
        let list = JSONArray(
            points.map { q in
                var o = JSONObject([("id", .string(q.id)), ("lat", .number(JSONNumber(q.lat))), ("lon", .number(JSONNumber(q.lon)))])
                if let time = q.time { o = o.setting("time", .string(time)) }
                return .object(o)
            })
        let answer: RouteWindsResponse = try decode(
            try await execute(Call("POST", "/api/route-winds", body: .object(JSONObject([("points", .array(list))])))))
        return answer.winds
    }

    /// The nearest station's report and the NOTAMs round a position. Always an answer when the server is reached.
    public func weather(at: LatLonPoint) async throws -> WeatherReportDto {
        try decode(
            try await execute(Call("GET", "/api/weather", query: [("lat", JsNumber.toText(at.lat)), ("lng", JsNumber.toText(at.lon))])))
    }
}

/// A position for the server's calls: CoreNetwork knows nothing of CoreModel's `LatLon`.
public struct LatLonPoint: Sendable, Equatable {
    public var lat: Double
    public var lon: Double
    public init(_ lat: Double, _ lon: Double) {
        self.lat = lat
        self.lon = lon
    }
}
