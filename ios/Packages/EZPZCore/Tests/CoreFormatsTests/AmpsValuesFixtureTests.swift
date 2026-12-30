import CoreJS
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// Held to contracts/fixtures/msnx/amps_values.json: what the web's AMPS value readers answer, halves, the 12 o'clock boundaries and
/// malformed text included.
@Suite struct AmpsValuesFixtureTests {
    let fixture: JSONObject
    let tolerance: Double

    init() throws {
        fixture = try Fixtures.load("msnx/amps_values.json")
        tolerance = fixture["tolerance"]!.numberValue!.value
    }

    func cases(_ key: String) -> [JSONTree] { fixture[key]!.arrayValue!.elements }
    func input(_ c: JSONTree) -> String? { c["input"]?.stringValue }
    func num(_ e: JSONTree?) -> Double? { e?.numberValue?.value }
    func text(_ e: JSONTree?) -> String? { e?.stringValue }
    func close(_ expected: Double, _ actual: Double) -> Bool { abs(expected - actual) <= tolerance * max(1, abs(expected)) }

    @Test func airspeedMatchesTheWebHalvesRoundingUp() throws {
        for c in cases("airspeed") {
            let actual = AmpsParse.airspeed(input(c))
            let expected = c["expected"]!
            if expected.isNull {
                #expect(actual == nil, "airspeed(\(input(c) ?? "null"))")
            } else {
                let a = try #require(actual, "airspeed(\(input(c) ?? "null"))")
                #expect(num(expected["value"]) == a.value, "airspeed(\(input(c) ?? "null"))")
                #expect(text(expected["type"]) == a.type, "airspeed(\(input(c) ?? "null"))")
            }
        }
    }

    @Test func windMatchesTheWeb() throws {
        for c in cases("wind") {
            let actual = AmpsParse.wind(input(c))
            let expected = c["expected"]!
            if expected.isNull {
                #expect(actual == nil, "wind(\(input(c) ?? "null"))")
            } else {
                let a = try #require(actual, "wind(\(input(c) ?? "null"))")
                #expect(num(expected["dirTrue"]) == a.dirTrue, "wind(\(input(c) ?? "null")).dir")
                #expect(num(expected["speedKts"]) == a.speedKts, "wind(\(input(c) ?? "null")).speed")
            }
        }
    }

    @Test func metresTakeTheLeadingNumberWhereverItIs() {
        for c in cases("meters") {
            let actual = AmpsParse.meters(input(c))
            if let expected = num(c["expected"]) {
                #expect(
                    actual.map { close(expected, $0) } == true,
                    "meters(\(input(c) ?? "null")): \(String(describing: actual)) vs \(expected)")
            } else {
                #expect(actual == nil, "meters(\(input(c) ?? "null"))")
            }
        }
    }

    @Test func clocksConvertTwelveHourTimeWithoutValidatingIt() throws {
        for c in cases("clock") {
            let actual = AmpsParse.clock(input(c))
            let expected = c["expected"]!
            if expected.isNull {
                #expect(actual == nil, "clock(\(input(c) ?? "null"))")
            } else {
                let a = try #require(actual, "clock(\(input(c) ?? "null"))")
                #expect(text(expected["date"]) == a.date, "clock(\(input(c) ?? "null")).date")
                #expect(text(expected["time"]) == a.time, "clock(\(input(c) ?? "null")).time")
            }
        }
    }

    @Test func parseFloatIsEmulatedPrefixAndAll() {
        for c in cases("parseFloat") {
            let actual = AmpsParse.jsParseFloat(input(c))
            // The fixture writes NaN and Infinity as null.
            if let expected = num(c["expected"]) {
                #expect(close(expected, actual), "parseFloat(\(input(c) ?? "null")) = \(actual), expected \(expected)")
            } else {
                #expect(!actual.isFinite, "parseFloat(\(input(c) ?? "null")) = \(actual)")
            }
        }
    }

    @Test func theAirframeIsReadFromTheVehiclesText() throws {
        for c in cases("aircraft") {
            let actual = MsnxReader.readAircraft(input(c))
            let expected = c["expected"]!
            if expected.isNull {
                #expect(actual == nil, "aircraft(\(input(c) ?? "null"))")
            } else {
                let a = try #require(actual, "aircraft(\(input(c) ?? "null"))")
                #expect(text(expected["description"]) == a.description)
                #expect(text(expected["designation"]) == a.designation)
            }
        }
    }

    @Test func legPlanValuesComeFromTheLegsTextFirstKeyWinning() throws {
        for c in cases("legPlan") {
            let actual = MsnxReader.legPlanData(input(c) ?? "")
            let expected = c["expected"]!.objectValue!
            #expect(Set(expected.keys.map(UTF16Key.init)) == Set(actual.keys), "legs in \(input(c) ?? "null")")
            for (id, e) in expected.entries {
                let leg = try #require(actual[UTF16Key(id)], "\(id) in \(input(c) ?? "null")")
                #expect(text(e["endpt"]) == leg.endpt, "\(id).endpt")
                #expect(text(e["airspeed"]) == leg.airspeed, "\(id).airspeed")
                #expect(text(e["wind"]) == leg.wind, "\(id).wind")
            }
        }
    }

    @Test func theFeetFactorSitsWhereAHalfFootDecidesTheAnswer() {
        // The plan stores whole feet, and the fixtures' values never land near a half, so they cannot tell the web's 3.28084 from the
        // 3.280839895 aircraft geometry uses. This value can: just under 1000.5 ft by one factor and just over by the other.
        let meters = 1000.5 / 3.28084 + 1e-9
        #expect(AmpsParse.feetFromMeters(meters) == 1001)
        // What the wrong factor would have said.
        #expect((meters * 3.280839895 + 0.5).rounded(.down) == 1000)
    }

    @Test func aFixtureThatShrankIsCaught() {
        for key in ["airspeed", "wind", "meters", "clock", "parseFloat", "aircraft", "legPlan"] {
            #expect(cases(key).count >= 6, "\(key) has \(cases(key).count) cases")
        }
    }
}
