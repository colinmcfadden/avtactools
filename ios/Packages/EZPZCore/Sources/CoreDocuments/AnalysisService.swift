import CoreGeo
import CoreJS
import CoreModel
import CoreNetwork
import Foundation
import Observation

/// The two server calls an analysis makes: the real client in the app, a stand-in in tests. Both are heavy work for the server.
public protocol TerrainApi: Sendable {
    func analyzeField(at: LatLon) async throws -> FieldAnalysis
    func terrainAnalysis(polygon: [LatLon], landingHeadingDeg: Double?) async throws -> TerrainAnalysis
}

extension ApiClient: TerrainApi {
    public func analyzeField(at: LatLon) async throws -> FieldAnalysis {
        try await analyzeField(at: LatLonPoint(at.lat, at.lon))
    }

    public func terrainAnalysis(polygon: [LatLon], landingHeadingDeg: Double?) async throws -> TerrainAnalysis {
        try await terrainAnalysis(polygon: polygon.map { LatLonPoint($0.lat, $0.lon) }, landingHeadingDeg: landingHeadingDeg)
    }
}

/// Where an analysis has got to. One runs at a time (the server runs one at a time, and a person asks for one at a time).
public enum AnalysisStatus: Equatable, Sendable {
    case idle
    case running(diagramId: String, stage: Stage)
    /// Stopped, with the reason in words for the person. The diagram is as it was.
    case failed(diagramId: String, message: String)

    public enum Stage: Sendable { case findingArea, measuringSlope }

    public var runningId: String? { if case .running(let id, _) = self { id } else { nil } }
}

/// The slope over a diagram's boundary. Runtime only, never saved: it is made again from the boundary (the web does the same).
public enum SlopeState: Sendable {
    case loading
    case ready(boundaryKey: String, analysis: TerrainAnalysis)
    /// The server could not measure it (no terrain data there, or no signal). The analysis itself stands.
    case unavailable(String)
}

/// Analysing an LZ/PZ online: the area round the target (`/api/analyze-field`), then the slope over it (`/api/terrain-analysis`).
/// Android's `AnalysisService`, a port of the web's `useTerrain` and `handleAnalysisComplete`.
///
/// **A result belongs to the diagram it was asked for.** The answer takes seconds; meanwhile the person may open another or delete
/// this one. It is applied to the diagram named when the request began, through the session (the open one if it still is, else its
/// stored record), or dropped if it is gone. It is not an edit to take back: it goes in quietly.
@MainActor
@Observable
public final class AnalysisService {
    public private(set) var status: AnalysisStatus = .idle
    /// By diagram id.
    public private(set) var slopes: [String: SlopeState] = [:]

    @ObservationIgnored private let api: any TerrainApi
    @ObservationIgnored private let session: DiagramSession
    @ObservationIgnored private var job: Task<Void, Never>?

    public init(api: any TerrainApi, session: DiagramSession) {
        self.api = api
        self.session = session
    }

    /// Analyses diagram `diagramId`. Ignored while one is running.
    public func analyze(_ diagramId: String) {
        if status.runningId != nil { return }
        status = .running(diagramId: diagramId, stage: .findingArea)
        job = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.run(diagramId)
            } catch is CancellationError {
                self.status = .idle
            } catch let e as ApiError {
                if Task.isCancelled { return }
                self.status = .failed(diagramId: diagramId, message: Self.words(e))
            } catch {
                if Task.isCancelled { return }
                self.status = .failed(diagramId: diagramId, message: "The analysis could not be completed.")
            }
        }
    }

    /// Stops waiting for the server. The diagram is as it was (or, past the area, analysed with no slope yet).
    public func cancel() {
        job?.cancel()
        job = nil
        status = .idle
    }

    /// The person has read why it failed.
    public func dismiss() {
        if case .failed = status { status = .idle }
    }

    private func run(_ diagramId: String) async throws {
        guard let diagram = try await session.document(diagramId) else {
            return fail(diagramId, "That diagram is no longer here.")
        }
        guard let target = diagram.target else { return fail(diagramId, "Set a target on the map before analysing.") }
        let field = try await api.analyzeField(at: LatLon(lat: target.lat, lon: target.lon))
        try Task.checkCancellation()
        let patch = Self.patch(diagram, target, field)
        let applied = try await session.update(diagramId) { DiagramOps.afterAnalysis($0, .object(patch)) }
        guard applied else {
            status = .idle  // deleted while it ran: nothing to put it on
            return
        }
        status = .running(diagramId: diagramId, stage: .measuringSlope)
        await measure(diagramId, polygon: DiagramGeometry.polygon(patch["detectedLZ"]))
        if !Task.isCancelled { status = .idle }
    }

    /// Measures the slope over `diagram`'s boundary if it has one and it has not been measured already (opening an analysed diagram,
    /// or a changed boundary). A failure is remembered, not thrown: the overlay is a nicety, the analysis stands without it.
    public func ensureSlope(_ diagram: Diagram) {
        let polygon = DiagramGeometry.boundary(diagram)
        guard !polygon.isEmpty else { return }
        let key = Self.keyOf(polygon)
        switch slopes[diagram.id] {
        case .loading?: return
        case .ready(let known, _)? where known == key: return
        default: break
        }
        let id = diagram.id
        slopes[id] = .loading
        Task { await measure(id, polygon: polygon) }
    }

    /// Which boundary a measured slope belongs to: a raster is drawn only while the boundary is still the one it was measured for.
    public func boundaryKey(_ diagram: Diagram) -> String? {
        let polygon = DiagramGeometry.boundary(diagram)
        return polygon.isEmpty ? nil : Self.keyOf(polygon)
    }

    /// The slope measured for `diagram`'s boundary as it is now, if there is one.
    public func slope(for diagram: Diagram) -> TerrainAnalysis? {
        if case .ready(let key, let analysis)? = slopes[diagram.id], key == boundaryKey(diagram) { return analysis }
        return nil
    }

    /// Forgets every slope, as at sign-out.
    public func clear() {
        cancel()
        slopes = [:]
    }

    private func measure(_ diagramId: String, polygon: [LatLon]) async {
        guard !polygon.isEmpty else { return }
        slopes[diagramId] = .loading
        do {
            let analysis = try await api.terrainAnalysis(polygon: polygon, landingHeadingDeg: nil)
            slopes[diagramId] = .ready(boundaryKey: Self.keyOf(polygon), analysis: analysis)
        } catch is CancellationError {
            slopes[diagramId] = nil
        } catch let e as ApiError {
            slopes[diagramId] = .unavailable(Self.slopeWords(e))
        } catch {
            slopes[diagramId] = .unavailable("The slope could not be measured.")
        }
    }

    private func fail(_ diagramId: String, _ message: String) { status = .failed(diagramId: diagramId, message: message) }

    /// What an analysis writes into a diagram, as the web's `performTerrainAnalysis` makes it. A boundary the person drew (three points
    /// or more) becomes the analysis boundary and the drawn one is cleared; otherwise the area the model found is the boundary.
    static func patch(_ diagram: Diagram, _ target: DiagramTarget, _ field: FieldAnalysis) -> JSONObject {
        let boundary: JSONTree
        if case .array(let drawn) = diagram.analysis.customLZ, drawn.count > 2 {
            boundary = .array(drawn)
        } else {
            boundary = .array(field.suggestedLz.map { point in .array(point.map { .number($0) }) })
        }
        let results = JSONObject([
            ("status", .string(field.status)),
            ("suggested_lz", .array(field.suggestedLz.map { point in .array(point.map { .number($0) }) })),
            ("elevation", .string(field.elevation)),
            ("message", .string(field.message)),
        ])
        return JSONObject([
            ("latLong", .string(CoordinateParser.formatLatLongDms(target.lat, target.lon))),
            ("gridElevation", .string(field.elevation)),
            ("customLZ", .null),
            ("detectedLZ", boundary),
            ("results", .object(results)),
        ])
    }

    static func keyOf(_ polygon: [LatLon]) -> String {
        polygon.map { "\(JsNumber.toText($0.lat)),\(JsNumber.toText($0.lon))" }.joined(separator: ";")
    }

    static func words(_ e: ApiError) -> String {
        switch e.kind {
        case .network: "There is no connection to the server. Analysis needs one; the diagram is safe on this device."
        case .sessionEnded: "Sign in again to analyse."
        case .rateLimited: "Too many requests. Wait a moment and try again."
        default:
            e.status == 400
                ? "No distinct landing area was found at this point. Try a different target."
                : "The analysis service did not answer. Try again in a moment."
        }
    }

    static func slopeWords(_ e: ApiError) -> String {
        if e.isNetwork { return "The slope could not be measured: no connection." }
        return e.status == 502 ? "No terrain data covers this landing zone." : "The slope could not be measured."
    }
}
