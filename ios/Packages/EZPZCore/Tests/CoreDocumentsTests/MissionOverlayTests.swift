import CoreDocuments
import CoreFormats
import CoreMap
import CoreNetwork
import Foundation
import Synchronization
import Testing

/// The server's side of an overlay, scripted: what it was asked, in order.
private final class FakeOverlayJobs: OverlayJobsApi, Sendable {
    struct State {
        var log: [String] = []
        var statuses: [OverlayJobDto] = []
        var fields: [String: String] = [:]
        var sent: [[String]] = []
        var refuse: [String: ApiError] = [:]
    }
    let state = Mutex(State())
    /// Holds a create until let go of, to stop it part way.
    let gate: @Sendable () async -> Void

    init(_ statuses: [OverlayJobDto] = [], gate: @escaping @Sendable () async -> Void = {}) {
        self.gate = gate
        state.withLock { $0.statuses = statuses }
    }

    var log: [String] { state.withLock { $0.log } }

    private func note(_ what: String) throws {
        let fault = state.withLock { s in
            s.log.append(what)
            return s.refuse.removeValue(forKey: what)
        }
        if let fault { throw fault }
    }

    func createOverlayJob(_ fields: [(String, String)]) async throws -> OverlayJobDto {
        await gate()
        state.withLock { $0.fields = Dictionary(fields) { a, _ in a } }
        try note("create")
        return OverlayJobDto(id: "j1", state: "receiving")
    }
    func sendOverlayPieces(_ id: String, _ pieces: [(key: String, png: Data)]) async throws -> OverlayJobDto {
        state.withLock { $0.sent.append(pieces.map(\.key)) }
        try note("pieces")
        return OverlayJobDto(id: id, state: "receiving")
    }
    func startOverlayJob(_ id: String) async throws -> OverlayJobDto {
        try note("start")
        return OverlayJobDto(id: id, state: "queued")
    }
    func overlayJob(_ id: String) async throws -> OverlayJobDto {
        try note("status")
        return state.withLock { $0.statuses.count > 1 ? $0.statuses.removeFirst() : $0.statuses[0] }
    }
    func cancelOverlayJob(_ id: String) async throws { try note("cancel \(id)") }
    func downloadOverlay(_ job: OverlayJobDto, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try note("download")
        progress(0.5)
        try Data("file".utf8).write(to: file)
    }
}

@MainActor
@Suite struct MissionOverlayTests {
    private let plan = OverlayPlan.plans(OverlayBox(south: 34.7, west: -84.2, north: 34.71, east: -84.19), format: .mbtiles, base: .none)
        .finest
    private let place = FileManager.default.temporaryDirectory.appending(path: "ov-\(UUID().uuidString).mbtiles")
    private let made = OverlayJobDto(id: "j1", state: "done", download: "/overlay-jobs/j1/file/t")

    private func maker(_ api: FakeOverlayJobs) -> MissionOverlayMaker { MissionOverlayMaker(api: api) { _ in await Task.yield() } }

    @Test func itsPiecesAreDrawnAndSentInBatchesThenItIsMadeAndFetched() async throws {
        let api = FakeOverlayJobs([
            OverlayJobDto(id: "j1", state: "queued", ahead: 1),
            OverlayJobDto(id: "j1", state: "running", stage: "writing", done: 3, total: 9), made,
        ])
        let maker = maker(api)
        let pieces = [OverlayContent.Piece(column: 0, row: 0), .init(column: 1, row: 0), .init(column: 2, row: 0)]
        // Two of these fit a request, not three.
        maker.make(plan, name: "OP/DK", pieces: pieces, to: place) { _ in Data(count: 10 * 1024 * 1024) }
        await settle { !maker.busy }
        #expect(maker.error == nil && maker.file == place)
        #expect(api.log == ["create", "pieces", "pieces", "start", "status", "status", "status", "download"])
        let state = api.state.withLock { ($0.sent, $0.fields) }
        #expect(state.0 == [["piece-0-0", "piece-1-0"], ["piece-2-0"]])
        #expect(state.1["name"] == "OP DK" && state.1["format"] == "mbtiles" && state.1["base"] == "none" && state.1["zoom"] == "19")
        try? FileManager.default.removeItem(at: place)
    }

    @Test func aStopStopsTheServersJobAndSaysNothing() async throws {
        let api = FakeOverlayJobs([OverlayJobDto(id: "j1", state: "running")])
        let maker = maker(api)
        maker.make(plan, name: "A", pieces: [], to: place) { _ in Data() }
        await settle { api.log.contains("status") }
        maker.stop()
        #expect(!maker.busy)
        await settle { api.log.contains("cancel j1") }
        #expect(maker.error == nil && maker.file == nil)
        #expect(api.log.filter { $0 == "cancel j1" }.count == 1)
    }

    @Test func aStopBeforeTheServerAnsweredStillLetsGoOfTheJob() async throws {
        let open = Mutex(false)
        let api = FakeOverlayJobs([made]) { while !open.withLock({ $0 }) { await Task.yield() } }
        let maker = maker(api)
        maker.make(plan, name: "A", pieces: [], to: place) { _ in Data() }
        await Task.yield()
        maker.stop()
        open.withLock { $0 = true }
        await settle { api.log.contains("cancel j1") }
        #expect(!api.log.contains("start") && maker.error == nil)
    }

    @Test func whatTheServerSaysOfAFailureIsSaid() async throws {
        let api = FakeOverlayJobs([
            OverlayJobDto(id: "j1", state: "failed", code: "base_unavailable", error: "The USGS map did not answer.")
        ])
        let maker = maker(api)
        maker.make(plan, name: "A", pieces: [], to: place) { _ in Data() }
        await settle { !maker.busy }
        #expect(maker.error == "The USGS map did not answer.")
        #expect(!api.log.contains("cancel j1"))

        api.state.withLock { $0.refuse["create"] = ApiError(status: 500, code: "oops", message: "KeyError: 'x'") }
        maker.make(plan, name: "A", pieces: [], to: place) { _ in Data() }
        await settle { !maker.busy }
        #expect(maker.error == "The overlay could not be made. Try again.")
    }

    @Test func aLostConnectionIsAskedAgainAndAFileNotFetchedIsKeptForAnotherTry() async throws {
        let api = FakeOverlayJobs([made])
        api.state.withLock {
            $0.refuse["status"] = .network("gone", requestMayHaveBeenSent: true)
            $0.refuse["download"] = .network("gone", requestMayHaveBeenSent: true)
        }
        let maker = maker(api)
        maker.make(plan, name: "A", pieces: [], to: place) { _ in Data() }
        await settle { !maker.busy }
        #expect(maker.error == "The server could not be reached. Check the connection and try again.")
        #expect(maker.waiting == made && !api.log.contains("cancel j1"))
        maker.downloadAgain()
        await settle { !maker.busy }
        #expect(maker.file == place && maker.waiting == nil && maker.error == nil)
        maker.signedOut()
        #expect(maker.file == nil)
        try? FileManager.default.removeItem(at: place)
    }
}
