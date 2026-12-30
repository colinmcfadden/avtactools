import CoreMap
import CoreNetwork
import Foundation
import Observation

/// The server's half of a mission overlay (`/api/overlay-jobs`): `ApiClient` in the app, a script in tests.
public protocol OverlayJobsApi: Sendable {
    func createOverlayJob(_ fields: [(String, String)]) async throws -> OverlayJobDto
    func sendOverlayPieces(_ id: String, _ pieces: [(key: String, png: Data)]) async throws -> OverlayJobDto
    func startOverlayJob(_ id: String) async throws -> OverlayJobDto
    func overlayJob(_ id: String) async throws -> OverlayJobDto
    func cancelOverlayJob(_ id: String) async throws
    func downloadOverlay(_ job: OverlayJobDto, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws
}

extension ApiClient: OverlayJobsApi {}

/// Making a mission overlay (the web's `MissionOverlayDialog`): a job is made on the server, the pieces with something in them are drawn
/// here and sent a batch at a time, the job is started and asked about every two seconds until its file is made, and the file is brought to
/// this device. A stop, a sign-out or a failure stops the job on the server too. One at a time.
@MainActor
@Observable
public final class MissionOverlayMaker {
    public enum Stage: Equatable, Sendable {
        case starting
        case drawing(done: Int, total: Int)
        case making(OverlayJobDto?)
        case downloading(Double)
    }

    /// What is under way, or nil.
    public private(set) var stage: Stage?
    public private(set) var error: String?
    /// The file made, for the share sheet; cleared by whoever takes it.
    public var file: URL?
    /// A file the server has made and this device could not fetch: kept there half an hour, so it can be asked for again.
    public private(set) var waiting: OverlayJobDto?

    @ObservationIgnored private let api: any OverlayJobsApi
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var job: String?
    /// Counts the runs, so what is left of a stopped one says nothing over the next.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var place: URL?

    public init(api: any OverlayJobsApi, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.api = api
        self.sleep = sleep
    }

    public var busy: Bool { stage != nil }

    /// Makes `plan` under `name`, each of `pieces` drawn by `draw`, into `file`.
    public func make(
        _ plan: OverlayPlan, name: String, pieces: [OverlayContent.Piece], to file: URL,
        draw: @escaping @MainActor (OverlayContent.Piece) async throws -> Data
    ) {
        guard !busy else { return }
        begin(.starting, to: file) { [self] mine in
            let made = try await api.createOverlayJob([
                ("format", plan.format.rawValue), ("base", plan.base.rawValue), ("name", OverlayPlan.layerName(name)),
                ("zoom", Self.number(plan.zoom)), ("left", Self.number(plan.left)), ("top", Self.number(plan.top)),
                ("width", Self.number(plan.width)), ("height", Self.number(plan.height)),
            ])
            guard mine() else {
                try? await api.cancelOverlayJob(made.id)  // stopped before the server had answered: nobody else knows of it
                throw CancellationError()
            }
            job = made.id
            stage = .drawing(done: 0, total: pieces.count)
            var batch: [(key: String, png: Data)] = []
            var bytes = 0
            for (i, piece) in pieces.enumerated() {
                let png = try await draw(piece)
                try Task.checkCancellation()
                if !batch.isEmpty, bytes + png.count > OverlayPlan.batchBytes {
                    _ = try await api.sendOverlayPieces(made.id, batch)
                    (batch, bytes) = ([], 0)
                }
                batch.append(("piece-\(piece.column)-\(piece.row)", png))
                bytes += png.count
                if mine() { stage = .drawing(done: i + 1, total: pieces.count) }
            }
            if !batch.isEmpty { _ = try await api.sendOverlayPieces(made.id, batch) }
            _ = try await api.startOverlayJob(made.id)
            try Task.checkCancellation()
            stage = .making(nil)
            while true {
                try await sleep(.seconds(2))
                let status = try await ask(made.id)
                try Task.checkCancellation()
                stage = .making(status)
                if status.state == "done" { return try await fetch(status, to: file, mine) }
                if status.state == "failed" || status.state == "cancelled" {
                    job = nil
                    throw Said(words: status.error ?? "The overlay could not be made. Try again.")
                }
            }
        }
    }

    /// Asks for a file already made again.
    public func downloadAgain() {
        guard !busy, let made = waiting, let place else { return }
        begin(.downloading(0), to: place) { [self] mine in try await fetch(made, to: place, mine) }
    }

    /// Stops what is under way, here and on the server.
    public func stop() {
        run += 1
        task?.cancel()
        task = nil
        stage = nil
        letGo()
    }

    /// Nothing of one account's overlay stays for the next.
    public func signedOut() {
        stop()
        (error, file, waiting, place) = (nil, nil, nil, nil)
    }

    private struct Said: Error { let words: String }

    private func begin(
        _ first: Stage, to file: URL, _ work: @escaping @MainActor (@escaping @MainActor @Sendable () -> Bool) async throws -> Void
    ) {
        run += 1
        let mine = run
        (stage, error, self.file, place) = (first, nil, nil, file)
        task = Task {
            do {
                try await work { self.run == mine }
                if self.run == mine { self.stage = nil }
            } catch {
                guard self.run == mine else { return }  // stopped: nothing to say
                self.stage = nil
                self.error = Self.words(error)
                self.letGo()
            }
        }
    }

    /// How the job stands, a lost connection forgiven a while: the server keeps a job nobody asks about for two minutes.
    private func ask(_ id: String) async throws -> OverlayJobDto {
        var tries = 0
        while true {
            do {
                return try await api.overlayJob(id)
            } catch let error as ApiError where error.isNetwork && tries < 20 {
                tries += 1
                try await sleep(.seconds(3))
            }
        }
    }

    private func fetch(_ made: OverlayJobDto, to file: URL, _ mine: @escaping @MainActor @Sendable () -> Bool) async throws {
        // The server keeps the file for its link; a stop now must not throw it away half fetched, nor leave the job to be cancelled later.
        job = nil
        waiting = made
        stage = .downloading(0)
        try await api.downloadOverlay(made, to: file) { part in
            Task { @MainActor in if mine(), case .downloading = self.stage { self.stage = .downloading(part) } }
        }
        guard mine() else { return }
        waiting = nil
        self.file = file
    }

    private func letGo() {
        guard let id = job else { return }
        job = nil
        let api = api
        Task { try? await api.cancelOverlayJob(id) }
    }

    private static func number(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    static func words(_ error: any Error) -> String {
        switch error {
        case let said as Said: said.words
        case let api as ApiError where api.isNetwork: "The server could not be reached. Check the connection and try again."
        case let api as ApiError where api.status == 404: "The server lost the overlay (it may have restarted). Try again."
        // The server's own words for a refusal (too large, busy, the USGS map not answering), never an unexpected fault's.
        case let api as ApiError where api.code != nil && api.status != 500 && api.status != 0: api.message
        case let words as any LocalizedError: words.errorDescription ?? "The overlay could not be made. Try again."
        default: "The overlay could not be made. Try again."
        }
    }

    /// How the job stands, in words.
    public static func words(_ job: OverlayJobDto?, format: OverlayPlan.Format) -> String {
        guard let job else { return "Starting…" }
        let (done, total) = (OverlayPlan.commas(job.done), OverlayPlan.commas(job.total))
        if job.state == "queued" {
            return job.ahead > 0 ? "Waiting for \(job.ahead) other overlay\(job.ahead == 1 ? "" : "s") to be made…" : "Waiting to be made…"
        }
        switch job.stage {
        case "fetching": return "Fetching the USGS map: tile \(done) of \(total)"
        case "writing": return format == .mbtiles ? "Writing tile \(done) of \(total)" : "Writing the file: row \(done) of \(total)"
        default: return "Making the file…"
        }
    }
}
