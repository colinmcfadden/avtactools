import CoreJS
import CoreModel
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// `.LPS` files read to what the web's `parseLpsFile` reads out of them (`contracts/fixtures/localpoints/parse.json`). Android's
/// LocalPointsFixtureTest.
struct LocalPointsFixtureTests {
    let recorded: JSONObject
    let tolerance: Double

    init() throws {
        recorded = try Fixtures.load("localpoints/parse.json")
        tolerance = recorded["tolerance"]!.numberValue!.value
    }

    func read(_ file: String) throws -> LocalPointSet { try LpsReader.read(try Fixtures.bytes("sqlite/\(file)"), fileName: file) }

    func message(_ key: String) -> String { recorded["errors"]![key]!.stringValue! }

    @Test func eachFileReadsAsTheWebReadsIt() throws {
        for (file, expected) in recorded["files"]!.objectValue! {
            let actual = ModelJSON().encode(try read(file))
            let differences = JSONCompare.differences(expected, actual, tolerance: tolerance)
            #expect(differences.isEmpty, "\(file): \(differences.prefix(10).joined(separator: "\n"))")
        }
    }

    @Test func theRefusalsSayWhatTheWebSays() throws {
        #expect(throws: FormatError(message("not SQLite"))) { try LpsReader.read(Data("not a database".utf8), fileName: "junk.lps") }
        #expect(throws: FormatError(message("no Points table"))) { try read("deep-tree.db") }
        #expect(throws: FormatError(message("no readable points"))) { try read("local-points-unreadable.lps") }
    }

    @Test func theSetIsNamedForTheFileWithoutItsExtensionInAnyCase() throws {
        let bytes = try Fixtures.bytes("sqlite/local-points.lps")
        #expect(try LpsReader.read(bytes, fileName: "NORTH GEORGIA POINTS.LPS").name == "NORTH GEORGIA POINTS")
        #expect(try LpsReader.read(bytes, fileName: "a.b.lps").name == "a.b")
        #expect(try LpsReader.read(bytes, fileName: "no extension").name == "no extension")
        #expect(try LpsReader.read(bytes, fileName: "lps.lps.lps").name == "lps.lps")  // only the last one goes
    }

    @Test func whatTheFixturesAreThereToShow() throws {
        let points = try read("local-points.lps").points
        #expect(points.map(\.name) == ["3MILE", "PAD 7", "BLANKGRP", "NOGROUP", "BIGENDIAN", "TEXTELEV", "", "ÀÉÎ ⛰", "EDGE"])
        #expect(points.first { $0.name == "BLANKGRP" }?.group == "")  // blank-but-present stays blank
        #expect(points.first { $0.name == "NOGROUP" }?.group == "Default")  // empty becomes Default
        #expect(points.first { $0.name == "TEXTELEV" }.map { $0.elevationFt == nil } == true)
        #expect(points.first { $0.name == "3MILE" }?.elevationFt == 921)
        let large = try read("local-points-large.lps").points
        #expect(large.count == 422)
        let spill = try #require(large.first { $0.name == "SPILL" })
        #expect(spill.description.utf16.count > 5000 && spill.description.hasSuffix("end of a long description"))
    }

    @Test func theExpectedAnswerIsAnObjectPerFileSoAMissingFileIsNoticed() {
        #expect(Set(recorded["files"]!.objectValue!.keys) == ["local-points.lps", "local-points-large.lps"])
    }
}
