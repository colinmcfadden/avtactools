import CoreJS
import Foundation

// Threats' masks and files, and the LZ card (Android's Dto.kt, *Threats*), held to `network/responses.json` strictly.

/// What a threat's radars can see over the terrain: a picture for each radar over one box.
public struct ThreatMaskDto: ServerBody, Equatable {
    public struct Picture: ServerBody, Equatable {
        public var type: Int
        /// A `data:image/png;base64,` raster over the box.
        public var png: String

        public init(type: Int, png: String) {
            self.type = type
            self.png = png
        }

        public init(fields f: inout Fields) throws(BodyError) {
            type = try f.int("type")
            png = try f.string("png")
        }
    }

    /// `[[south, west], [north, east]]`.
    public var bounds: [[Double]]
    public var radars: [Picture]

    public init(bounds: [[Double]], radars: [Picture]) {
        self.bounds = bounds
        self.radars = radars
    }

    public init(fields f: inout Fields) throws(BodyError) {
        bounds = try f.doubleLists("bounds")
        radars = try f.bodies("radars")
    }
}

extension ApiClient {
    /// The most a mask may come to (a PNG or two as text), a threats file, and an LZ card's workbook.
    static let maskMaxBytes = 16 * 1024 * 1024
    static let fileMaxBytes = 32 * 1024 * 1024

    /// What `radars` (as a saved threat holds them) at a place can see over the terrain. Nothing else of the threat goes up, and the server
    /// keeps nothing.
    public func threatMask(at: LatLonPoint, radars: JSONTree) async throws -> ThreatMaskDto {
        try decode(
            try await execute(
                Call(
                    "POST", "/api/threat-mask", body: .object(["lat": .number(at.lat), "lon": .number(at.lon), "radars": radars]),
                    maxBytes: Self.maskMaxBytes)))
    }

    /// The threats in `body` (the web's `exportBody`) as a KMZ or KML. The masks are worked out while this waits, so it may be minutes.
    public func threatsKmz(_ body: JSONTree) async throws -> Data {
        let answer = try await execute(
            Call("POST", "/api/threats-kmz", body: body, maxBytes: Self.fileMaxBytes, timeout: Self.heavyTimeoutSeconds))
        return answer.body
    }

    /// The LZ card as an Excel workbook: its `fields` and its picture, a JPEG.
    public func generateExcel(_ fields: [(String, String)], picture: Data) async throws -> Data {
        var file = FormFile(field: "map_image", name: "map_capture.jpg", bytes: picture)
        file.mediaType = "image/jpeg"
        return try await execute(Call("POST", "/api/generate-excel", form: fields, file: file, maxBytes: Self.fileMaxBytes)).body
    }
}
