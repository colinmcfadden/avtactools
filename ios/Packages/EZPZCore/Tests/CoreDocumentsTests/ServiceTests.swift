import CoreDocuments
import CoreJS
import CoreModel
import CoreNetwork
import CoreSync
import CoreTesting
import Foundation
import Synchronization
import Testing

/// A terrain service that answers what it is told to.
final class StubTerrain: TerrainApi {
    let field: Mutex<Result<FieldAnalysis, ApiError>>
    let slope: Mutex<Result<TerrainAnalysis, ApiError>?>
    init(field: Result<FieldAnalysis, ApiError>, slope: Result<TerrainAnalysis, ApiError>? = nil) {
        self.field = Mutex(field)
        self.slope = Mutex(slope)
    }
    func analyzeField(at: LatLon) async throws -> FieldAnalysis { try field.withLock { $0 }.get() }
    func terrainAnalysis(polygon: [LatLon], landingHeadingDeg: Double?) async throws -> TerrainAnalysis {
        guard let s = slope.withLock({ $0 }) else { throw ApiError(status: 502, message: "no terrain") }
        return try s.get()
    }
}

let square = [[34.6001, -84.2001], [34.6001, -84.1999], [34.5999, -84.1999], [34.5999, -84.2001]]

@MainActor
@Suite struct AnalysisServiceTests {
    @Test func theAnswerGoesToTheDiagramItWasAskedForWhicheverIsOpen() async throws {
        let r = rig()
        let first = try await r.repository.create(target: target, name: "A")
        let second = try await r.repository.create(target: target, name: "B")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(first.id)
        let terrain = try recorded("terrain-analysis", as: TerrainAnalysis.self)
        let service = AnalysisService(
            api: StubTerrain(field: .success(FieldAnalysis(suggestedLz: square, elevation: "1730")), slope: .success(terrain)),
            session: session)
        service.analyze(first.id)
        try await session.open(second.id)  // the person moves on while the server works
        await settle { service.status == .idle }
        let analysed = try #require(try await r.repository.open(first.id))
        #expect(analysed.status == .analyzed)
        #expect(analysed.analysis.gridElevation == .string("1730"))
        #expect(DiagramGeometry.boundary(analysed).count == 4)
        #expect(session.active?.status != .analyzed)  // never put on whichever was open
        #expect(service.slope(for: analysed) != nil)
    }

    @Test func aBoundaryDrawnByHandIsTheOneAnalysed() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "A")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        let drawn: [[Double]] = [[34.61, -84.21], [34.61, -84.19], [34.59, -84.19]]
        session.edit("Draw") { d in
            var d = d
            d.analysis.customLZ = .array(drawn.map { p in .array(p.map { .number($0) }) })
            return d
        }
        let service = AnalysisService(
            api: StubTerrain(field: .success(FieldAnalysis(suggestedLz: square, elevation: "TBD"))), session: session)
        service.analyze(created.id)
        await settle { service.status == .idle }
        let d = try #require(session.active)
        #expect(DiagramGeometry.boundary(d).map { [$0.lat, $0.lon] } == drawn)
        #expect(d.analysis.customLZ.isNull)
        if case .unavailable(let words)? = service.slopes[created.id] {
            #expect(words == "No terrain data covers this landing zone.")
        } else {
            Issue.record("the slope's failure is kept, the analysis stands")
        }
    }

    @Test func noAreaFoundIsSaidAndChangesNothing() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "A")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        let service = AnalysisService(api: StubTerrain(field: .failure(ApiError(status: 400, message: "x"))), session: session)
        service.analyze(created.id)
        await settle { if case .failed = service.status { true } else { false } }
        #expect(
            service.status
                == .failed(diagramId: created.id, message: "No distinct landing area was found at this point. Try a different target."))
        #expect(session.active?.status != .analyzed)
        let offline = AnalysisService(
            api: StubTerrain(field: .failure(.network("x", requestMayHaveBeenSent: false))), session: session)
        offline.analyze(created.id)
        await settle { if case .failed = offline.status { true } else { false } }
        #expect(
            offline.status
                == .failed(
                    diagramId: created.id,
                    message: "There is no connection to the server. Analysis needs one; the diagram is safe on this device."))
    }
}

final class StubWeather: WeatherApi {
    let answer: Mutex<Result<WeatherReportDto, ApiError>>
    let calls = Mutex(0)
    init(_ answer: Result<WeatherReportDto, ApiError>) { self.answer = Mutex(answer) }
    func weather(at: LatLon) async throws -> WeatherReportDto {
        calls.withLock { $0 += 1 }
        return try answer.withLock { $0 }.get()
    }
}

final class Clock: Sendable {
    let now = Mutex<Int64>(1_000_000)
    var read: @Sendable () -> Int64 { { [self] in now.withLock { $0 } } }
    func advance(_ ms: Int64) { now.withLock { $0 += ms } }
}

@MainActor
@Suite struct WeatherTests {
    let here = LatLon(lat: 34.0, lon: -84.5)

    @Test func aStationsReportIsReadAsItWouldBeSaid() throws {
        let s = WeatherMapping.snapshot(try recorded("weather", as: WeatherReportDto.self), at: here, now: 0)
        let o = try #require(s.observation)
        #expect(o.stationId == "KRYY")
        #expect(o.windFromDegrees == 270)
        #expect(o.windGustKt == 20)
        #expect(o.altimeterInHg == 30.0)
        #expect(o.visibility == "10")
        #expect(s.notams.count == 3)
    }

    @Test func textWhereANumberIsMeansNone() throws {
        let o = try #require(
            WeatherMapping.snapshot(try recorded("weather: the second station is nearer", as: WeatherReportDto.self), at: here, now: 0)
                .observation)
        #expect(o.windVariable)
        #expect(o.windFromDegrees == nil)
        #expect(o.altimeterInHg == nil)
        #expect(o.visibility == "10+")
        #expect(o.windGustKt == nil)
    }

    @Test func noStationIsNoReportAndAFailedSearchIsNotClear() throws {
        let none = WeatherMapping.snapshot(try recorded("weather: no station and no NOTAMs", as: WeatherReportDto.self), at: here, now: 0)
        #expect(none.observation == nil)
        #expect(none.notams == .clear)
        let down = WeatherMapping.snapshot(try recorded("weather: both services down", as: WeatherReportDto.self), at: here, now: 0)
        #expect(down.notams == .unavailable)
    }

    @Test func itFetchesWhenOldOrMovedAndNotJustAfterAFailure() async throws {
        let clock = Clock()
        let api = StubWeather(.success(try recorded("weather", as: WeatherReportDto.self)))
        let cache = InMemoryWeatherCache()
        let service = WeatherService(api: api, cache: cache, clock: clock.read)
        service.ensureFresh("a", at: here)
        await settle { !service.state(of: "a").fetching }
        #expect(api.calls.withLock { $0 } == 1)
        #expect(cache.kept["a"] != nil)
        service.ensureFresh("a", at: here)  // fresh, same place
        #expect(api.calls.withLock { $0 } == 1)
        service.ensureFresh("a", at: LatLon(lat: 34.02, lon: -84.5))  // more than a kilometre away
        await settle { !service.state(of: "a").fetching }
        #expect(api.calls.withLock { $0 } == 2)

        api.answer.withLock { $0 = .failure(.network("x", requestMayHaveBeenSent: false)) }
        clock.advance(WeatherService.refetchAfterMs + 1)
        service.ensureFresh("a", at: LatLon(lat: 34.02, lon: -84.5))
        await settle { !service.state(of: "a").fetching }
        #expect(service.state(of: "a").failure == "No connection, so the weather could not be updated.")
        #expect(service.state(of: "a").snapshot != nil)  // what was known stays
        service.ensureFresh("a", at: LatLon(lat: 34.02, lon: -84.5))
        #expect(api.calls.withLock { $0 } == 3)  // not again straight after a failure
        service.clear()
        #expect(cache.kept.isEmpty)
    }
}

final class StubMaster: MasterProfileSource {
    let list: [AircraftProfile]
    init(_ list: [AircraftProfile]) { self.list = list }
    func fetchMasterProfiles() async throws -> [AircraftProfile] { list }
}

@MainActor
@Suite struct AircraftProfilesTests {
    @Test func theUh60lStandsInAndAnOwnProfileWaitsForItsSlug() async throws {
        let r = rig()
        var chinook = AircraftProfile.fallback
        chinook.slug = "ch47f"
        chinook.name = "CH-47F"
        let aircraft = AircraftProfiles(
            sync: r.sync, store: InMemoryMasterProfileStore(), source: StubMaster([.fallback, chinook]),
            choice: InMemoryAircraftChoice("ch47f"))
        #expect(aircraft.active == .fallback)  // nothing loaded yet
        try await aircraft.refresh()
        #expect(aircraft.active.slug == "ch47f")
        #expect(!aircraft.select("nothing"))
        var draft = AircraftDraft.copyOf(chinook)
        draft.name = "MY CHINOOK"
        #expect(try await aircraft.create(draft) == nil)
        let own = try #require(aircraft.entries.first { $0.own })
        #expect(own.waiting)
        #expect(!own.usable)
        #expect(!aircraft.profiles.contains { $0.name == "MY CHINOOK" })
    }
}

@Suite struct LzNamesTests {
    @Test func madeUpNamesAndFreeOnes() {
        #expect(LzNames.isMadeUp(" LZ/PZ 12 "))
        #expect(!LzNames.isMadeUp("LZ/PZ HAWK"))
        #expect(LzNames.next(["LZ/PZ 1", "lz/pz 2"]) == "LZ/PZ 3")
        #expect(LzNames.free("HAWK", ["hawk", "HAWK 2"]) == "HAWK 3")
        let long = String(repeating: "A", count: 120)
        #expect(LzNames.free(long, [String(repeating: "A", count: 100)]).count == 100)
        #expect(LzNames.free(long, [String(repeating: "A", count: 100)]).hasSuffix(" 2"))
    }

    @Test func theServersTimeWithoutAnOffsetIsUtc() {
        let utc = TimeZone(identifier: "UTC")!
        #expect(LzNames.updated("2026-10-12T09:05:00.123456", zone: utc) == "Oct 12 · 09:05")
        #expect(LzNames.updated("2026-10-12T09:05:00Z", zone: TimeZone(identifier: "America/New_York")!) == "Oct 12 · 05:05")
        #expect(LzNames.updated("nonsense") == nil)
    }
}

@MainActor
@Suite struct OpenDiagramsTests {
    @Test func aWorkingSetOfIdsKeptInOrder() {
        let store = InMemoryIdListStore(["a", "a", "pack:p:i", "b"])
        let open = OpenDiagrams(store: store)
        #expect(open.ids == ["a", "b"])
        open.add("a")
        open.add("c")
        open.remove("b")
        #expect(store.kept == ["a", "c"])
        for i in 0..<30 { open.add("x\(i)") }
        #expect(open.ids.count == OpenDiagrams.max)
        #expect(open.ids.last == "x29")
    }
}
