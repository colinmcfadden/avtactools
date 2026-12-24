import CoreJS
import Foundation

/// How a mission overlay stands on the server (backend/overlay_jobs.py), held to `network/responses.json` strictly.
public struct OverlayJobDto: ServerBody, Equatable {
    public var id: String
    /// `receiving`, `queued`, `running`, `done`, `failed` or `cancelled`.
    public var state: String
    /// `fetching` (the USGS map's tiles) or `writing`, while it runs.
    public var stage: String?
    public var done: Int
    public var total: Int
    /// How many overlays are to be made before it.
    public var ahead: Int
    /// The pieces it has been sent.
    public var pieces: Int
    /// The file's own link once made, as the web has it: a path under `/api`.
    public var download: String?
    public var code: String?
    public var error: String?

    public init(
        id: String, state: String, stage: String? = nil, done: Int = 0, total: Int = 0, ahead: Int = 0, pieces: Int = 0,
        download: String? = nil, code: String? = nil, error: String? = nil
    ) {
        self.id = id
        self.state = state
        self.stage = stage
        self.done = done
        self.total = total
        self.ahead = ahead
        self.pieces = pieces
        self.download = download
        self.code = code
        self.error = error
    }

    public init(fields f: inout Fields) throws(BodyError) {
        id = try f.string("id")
        state = try f.string("state")
        stage = try f.optionalString("stage")
        done = try f.int("done")
        total = try f.int("total")
        ahead = try f.int("ahead")
        pieces = try f.int("pieces")
        download = try f.optionalString("download")
        code = try f.optionalString("code")
        error = try f.optionalString("error")
    }
}

extension ApiClient {
    private static func overlay(_ id: String, _ rest: String = "") throws -> String {
        // The id goes into the path: only what the server's own ids are made of.
        guard !id.isEmpty, id.utf8.allSatisfy({ Ascii.isAlphanumeric(Character(Unicode.Scalar($0))) || $0 == 0x2D || $0 == 0x5F }) else {
            throw ApiError(status: 0, code: "bad_id", message: "That is no overlay's id.")
        }
        return "/api/overlay-jobs/\(id)\(rest)"
    }

    /// Starts a job for `fields` (format, base, name and the area). One job a person: a new one stops the last.
    public func createOverlayJob(_ fields: [(String, String)]) async throws -> OverlayJobDto {
        try decode(try await execute(Call("POST", "/api/overlay-jobs", form: fields)))
    }

    /// Sends some of a job's pieces, each a PNG by its `piece-<column>-<row>`.
    public func sendOverlayPieces(_ id: String, _ pieces: [(key: String, png: Data)]) async throws -> OverlayJobDto {
        var call = Call("POST", try Self.overlay(id, "/pieces"), form: [], timeout: Self.heavyTimeoutSeconds)
        call.files = pieces.map {
            var file = FormFile(field: $0.key, name: "\($0.key).png", bytes: $0.png)
            file.mediaType = "image/png"
            return file
        }
        return try decode(try await execute(call))
    }

    public func startOverlayJob(_ id: String) async throws -> OverlayJobDto {
        try decode(try await execute(Call("POST", try Self.overlay(id, "/start"))))
    }

    /// Asked every few seconds, which keeps the job wanted: one nobody asks about for two minutes is stopped.
    public func overlayJob(_ id: String) async throws -> OverlayJobDto {
        try decode(try await execute(Call("GET", try Self.overlay(id))))
    }

    public func cancelOverlayJob(_ id: String) async throws {
        _ = try await execute(Call("DELETE", try Self.overlay(id)))
    }

    /// Brings a finished job's file to `file` by its `download`.
    public func downloadOverlay(_ job: OverlayJobDto, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        // Only this job's own file, whatever the answer said.
        guard let link = job.download, link.hasPrefix("/overlay-jobs/\(job.id)/file/") else {
            throw ApiError(status: 0, code: "no_file", message: "The overlay has no file.")
        }
        try await download("/api" + link, to: file, progress: progress)
    }
}
