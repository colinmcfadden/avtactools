import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// What a file sent to the app is: by its content first, by its name only when the content does not say. Android's FileKindTest.
struct FileKindTests {
    let threats: Data
    let points: Data
    let mission: Data
    let noTables: Data

    init() throws {
        threats = try Fixtures.bytes("sqlite/threats.ths")
        points = try Fixtures.bytes("sqlite/local-points.lps")
        mission = try Fixtures.bytes("msnx/sketch-export.msnx")
        noTables = try Fixtures.bytes("sqlite/values.db")
    }

    @Test func aThreatFileAPointsFileAndAMissionAreToldByWhatIsInThem() {
        #expect(FileKinds.detect("anything", threats) == .threats)
        #expect(FileKinds.detect("anything", points) == .localPoints)
        #expect(FileKinds.detect("anything", mission) == .mission)
    }

    @Test func theContentOutranksANameThatSaysOtherwise() {
        #expect(FileKinds.detect("points.lps", threats) == .threats)
        #expect(FileKinds.detect("threats.ths", points) == .localPoints)
        #expect(FileKinds.detect("threats.ths", mission) == .mission)
    }

    @Test func anEmptyThreatFileIsStillAThreatFile() throws {
        #expect(FileKinds.detect(nil, try Fixtures.bytes("sqlite/threats-empty.ths")) == .threats)
    }

    @Test func aDatabaseWithNeitherTableTakesTheKindItsNameClaimsSoTheReaderCanRefuseItInWords() {
        #expect(FileKinds.detect("mine.THS", noTables) == .threats)
        #expect(FileKinds.detect("mine.LPS", noTables) == .localPoints)
        #expect(FileKinds.detect("mine.db", noTables) == .unknown)
        #expect(FileKinds.detect(nil, noTables) == .unknown)
    }

    @Test func aDatabaseWithBothTablesGoesByItsNameAndIsAThreatFileWhenTheNameDoesNotSay() {
        let both = Data(
            MiniSqlite.build(
                MiniSqlite.Table("THREATS", "CREATE TABLE THREATS (ID INTEGER PRIMARY KEY)"),
                MiniSqlite.Table("Points", "CREATE TABLE Points (ID TEXT)")
            ))
        #expect(FileKinds.detect("x.lps", both) == .localPoints)
        #expect(FileKinds.detect("x.ths", both) == .threats)
        #expect(FileKinds.detect("x", both) == .threats)
        #expect(FileKinds.detect("x.msnx", both) == .threats)  // a name that names neither table does not pick one
    }

    @Test func tableNamesAreMatchedWithoutRegardToCase() {
        let lower = Data(MiniSqlite.build(MiniSqlite.Table("points", "CREATE TABLE points (ID TEXT)")))
        #expect(FileKinds.detect(nil, lower) == .localPoints)
    }

    @Test func aFileThatIsNotADatabaseOrAZipIsToldByItsNameAlone() {
        let text = Data("hello".utf8)
        #expect(FileKinds.detect("a.ths", text) == .threats)
        #expect(FileKinds.detect("a.lps", text) == .localPoints)
        #expect(FileKinds.detect("a.msnx", text) == .mission)
        #expect(FileKinds.detect("a.txt", text) == .unknown)
        #expect(FileKinds.detect(nil, Data()) == .unknown)
    }

    @Test func aFileCutShortOrDamagedInsideIsNeverAnError() {
        for cut in [0, 1, 15, 16, 99, 100, 512, threats.count / 2] {
            // The name is all that is left to go by.
            #expect(FileKinds.detect("x.ths", threats.prefix(cut)) == .threats, "cut at \(cut)")
        }
        var scrambled = [UInt8](threats)
        for i in stride(from: 100, to: scrambled.count, by: 7) { scrambled[i] = 0x7F }
        _ = FileKinds.detect(nil, Data(scrambled))  // whatever it says, it says it and does not throw or trap
    }

    @Test func aZipHeaderIsAMissionEvenWithNoName() {
        #expect(FileKinds.detect(nil, Data([0x50, 0x4B, 0x03, 0x04, 0, 0])) == .mission)
        #expect(FileKinds.detect(nil, Data([0x50, 0x4B, 0x05, 0x06])) == .unknown)  // an empty zip's end record is not a mission
    }

    @Test func onlyTheExtensionCountsForTheName() {
        #expect(FileKinds.byName("threats.ths.txt") == nil)
        #expect(FileKinds.byName("ths") == nil)
        #expect(FileKinds.byName("A B.Ths") == .threats)
        #expect(FileKinds.byName(nil) == nil)
    }
}
