import CoreTesting
import Foundation
import Testing

@testable import CoreNetwork

/// A mission overlay's calls: the pieces in one form, and the file by its own link.
@Suite struct OverlayTests {
    private func rig() async -> (ApiClient, ScriptedTransport) {
        let rig = Rig()
        return (rig.client, rig.transport)
    }

    @Test func piecesGoInOneFormEachAPngByItsKey() async throws {
        let (client, transport) = await rig()
        transport.serve { _ in Recorded.response("overlay-jobs: pieces") }
        let job = try await client.sendOverlayPieces(
            "fixed-job-id-001", [("piece-0-0", Data("one".utf8)), ("piece-3-1", Data("two".utf8))])
        #expect(job.pieces == 1 && job.state == "receiving")
        let request = try #require(transport.requests.first)
        #expect(request.url.path == "/api/overlay-jobs/fixed-job-id-001/pieces")
        let body = String(decoding: request.body!, as: UTF8.self)
        #expect(body.contains("name=\"piece-0-0\"; filename=\"piece-0-0.png\"\r\nContent-Type: image/png\r\n\r\none\r\n"))
        #expect(body.contains("name=\"piece-3-1\"") && body.contains("\r\n\r\ntwo\r\n"))
    }

    @Test func theFileComesByItsLinkWithNoToken() async throws {
        let (client, transport) = await rig()
        transport.serve { _ in HTTPResponse(status: 200, body: Data("tiles".utf8)) }
        let job = try OverlayJobDto.read(Recorded.body("overlay-jobs: made"))
        let file = FileManager.default.temporaryDirectory.appending(path: "overlay-\(UUID().uuidString).mbtiles")
        defer { try? FileManager.default.removeItem(at: file) }
        try await client.downloadOverlay(job, to: file) { _ in }
        #expect(try Data(contentsOf: file) == Data("tiles".utf8))
        let request = try #require(transport.requests.first)
        #expect(request.url.path == "/api" + job.download!)
        #expect(request.header("Authorization") == nil)
    }

    @Test func aRefusedFileIsAFaultAndWritesNothing() async throws {
        let (client, transport) = await rig()
        transport.serve { _ in Recorded.response("overlay-jobs: the file once let go of") }
        let job = try OverlayJobDto.read(Recorded.body("overlay-jobs: made"))
        let file = FileManager.default.temporaryDirectory.appending(path: "overlay-\(UUID().uuidString).mbtiles")
        await #expect(throws: ApiError.self) { try await client.downloadOverlay(job, to: file) { _ in } }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        // A link that is not this job's own is never followed.
        await #expect(throws: ApiError.self) {
            try await client.downloadOverlay(OverlayJobDto(id: "a", state: "done", download: "//elsewhere.test/x"), to: file) { _ in }
        }
        await #expect(throws: ApiError.self) { _ = try await client.overlayJob("../lz") }
        #expect(transport.requests.count == 1)
    }
}
