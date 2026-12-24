import CoreModel
import Testing

@testable import CoreDocuments

/// What a device keeps of the last weather, and that a damaged file costs only what is damaged (Android's `WeatherCodecTest`).
@Suite struct WeatherCodecTests {
    static let full = WeatherObservation(
        stationId: "KRYY", stationName: "Cobb County Airport", distanceMiles: 0.7, windFromDegrees: 270, windVariable: false,
        windSpeedKt: 12,
        windGustKt: 20, tempC: 18, dewpointC: 9, altimeterInHg: 30, visibility: "10", flightCategory: "VFR",
        rawReport: "KRYY 031655Z 27012G20KT 10SM CLR 18/09 A3000")
    static let bare = WeatherObservation(
        stationId: "KCNI", stationName: "Cherokee County", distanceMiles: 1.5, windFromDegrees: nil, windVariable: true, windSpeedKt: 3,
        windGustKt: nil, tempC: 16.5, dewpointC: nil, altimeterInHg: nil, visibility: "10+", flightCategory: nil, rawReport: nil)
    static let listed = Notams.listed([
        NotamGroup(title: "Obstruction", texts: ["!FDC 6/1234 CRANE", "A \"quoted\" \\ ÀÉÎ ⛰ text"]),
        NotamGroup(title: "Airspace", texts: ["!ZTL 10/044 TFR"]),
    ])

    static func snapshot(
        _ observation: WeatherObservation?, _ notams: Notams, at: LatLon = LatLon(lat: 34, lon: -84.6), fetched: Int64 = 1_791_000_000_123
    ) -> WeatherSnapshot {
        WeatherSnapshot(at: at, fetchedAtMillis: fetched, observation: observation, notams: notams)
    }

    @Test func everyShapeOfSnapshotReadsBackAsItWasWritten() {
        let all = [
            "a": Self.snapshot(Self.full, Self.listed),
            "b": Self.snapshot(Self.bare, .clear, at: LatLon(lat: -33.9, lon: 151.2)),
            "c": Self.snapshot(nil, .unavailable, at: LatLon(lat: 0, lon: 0), fetched: 0),
        ]
        #expect(WeatherCodec.decode(WeatherCodec.encode(all)) == all)
        #expect(WeatherCodec.decode(WeatherCodec.encode([:])).isEmpty)
    }

    @Test func textThatIsNotThisFormatIsNothingNeverACrash() {
        for junk in [
            "", "not json", "[]", "\"x\"", "{}", #"{"version":2,"entries":{}}"#, #"{"version":1}"#, #"{"version":1,"entries":[]}"#,
            #"{"version":1,"entries":{"a":3}}"#,
        ] {
            #expect(WeatherCodec.decode(junk).isEmpty, "\(junk)")
        }
    }

    @Test func anEntryThatCannotBeReadIsLeftOutAndTheOthersAreKept() {
        let good = WeatherCodec.encode(["good": Self.snapshot(Self.full, .clear)])
        let bad =
            #""entries":{"noLat":{"lon":1,"fetchedAt":1,"observation":null,"notams":{"kind":"clear"}},"#
            + #""badNotams":{"lat":1,"lon":2,"fetchedAt":1,"observation":null,"notams":{"kind":"???"}},"#
            + #""badObs":{"lat":1,"lon":2,"fetchedAt":1,"observation":{"stationId":5},"notams":{"kind":"clear"}},"#
            + #""emptyListed":{"lat":1,"lon":2,"fetchedAt":1,"observation":null,"notams":{"kind":"listed","groups":[]}},"#
        #expect(Set(WeatherCodec.decode(good.replacingOccurrences(of: #""entries":{"#, with: bad)).keys) == ["good"])
        // A missing time is not a time, so the entry is not kept as if it were fresh.
        #expect(WeatherCodec.decode(good.replacingOccurrences(of: #""fetchedAt":1791000000123,"#, with: "")).isEmpty)
    }

    @Test func aNullNumberStaysNullAndIsNotTurnedIntoAZero() throws {
        let read = try #require(WeatherCodec.decode(WeatherCodec.encode(["a": Self.snapshot(Self.bare, .clear)]))["a"]?.observation)
        #expect(read.windFromDegrees == nil)
        #expect(read.windGustKt == nil)
        #expect(read.dewpointC == nil)
        #expect(read.altimeterInHg == nil)
        #expect(read.flightCategory == nil)
        #expect(read.rawReport == nil)
    }
}
