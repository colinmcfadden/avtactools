import CoreModel
import Foundation
import Testing

@testable import CoreFormats

/// Files no real exporter would write but a person's file can be: a threat with no position, a column in another case, text where a
/// number should be. The web has no good answer for several of these (it reads a NULL position as 0°, 0° and a bad number as NaN);
/// where this reader differs it says so here. Android's LpsThsOddFilesTest.
struct LpsThsOddFilesTests {
    func point(_ lon: Double, _ lat: Double, littleEndian: Bool = true, geometryClass: UInt32 = 1) -> SqlValue {
        var b = [UInt8](repeating: 0, count: 60)
        func put(_ at: Int, _ value: UInt64, _ width: Int) {
            for i in 0..<width {
                let shift = UInt64(8 * (littleEndian ? i : width - 1 - i))
                b[at + i] = UInt8(truncatingIfNeeded: value >> shift)
            }
        }
        b[1] = littleEndian ? 1 : 0
        put(39, UInt64(geometryClass), 4)
        put(43, lon.bitPattern, 8)
        put(51, lat.bitPattern, 8)
        b[38] = 0x7C
        b[59] = 0xFE
        return .blob(b)
    }

    let lpsSql =
        "CREATE TABLE Points (Pedigree INTEGER PRIMARY KEY, ID TEXT, Description TEXT, GroupName TEXT, IconName TEXT, Elevation REAL, Coordinate BLOB)"

    func lps(_ rows: [SqlValue]..., sql: String? = nil, name: String = "Points") -> Data {
        Data(MiniSqlite.build(MiniSqlite.Table(name, sql ?? lpsSql, rows: rows)))
    }

    // MARK: .LPS

    @Test func textIsTrimmedAsJavaScriptTrimsItTheByteOrderMarkAndTheNoBreakSpaceIncluded() throws {
        let read = try LpsReader.read(
            lps([.null, "\u{FEFF}  A1 \u{A0}", "\tdesc\n", " G ", "\u{3000}i\u{3000}", 1, point(-84, 34)]), fileName: "x.lps")
        let p = read.points[0]
        #expect([p.name, p.description, p.group, p.icon] == ["A1", "desc", "G", "i"])
    }

    @Test func aTableAndItsColumnsAreFoundWithoutRegardToCase() throws {
        let sql = "CREATE TABLE points (pedigree INTEGER PRIMARY KEY, id TEXT, coordinate BLOB, elevation REAL)"
        let read = try LpsReader.read(lps([.null, "low", point(-84, 34), 12], sql: sql, name: "points"), fileName: "x.lps")
        #expect(read.points[0].name == "low")
        #expect(read.points[0].elevationFt == 12)
    }

    @Test func anIntegerARealOrNoElevationAndAnythingElseIsNoElevation() throws {
        let read = try LpsReader.read(
            lps(
                [.null, "int", "", "", "", 921, point(-84, 34)],
                [.null, "real", "", "", "", 921.5, point(-84, 34)],
                [.null, "negative", "", "", "", -282, point(-84, 34)],
                [.null, "null", "", "", "", .null, point(-84, 34)],
                [.null, "text", "", "", "", "921", point(-84, 34)],
                [.null, "blob", "", "", "", .blob([1]), point(-84, 34)]
            ), fileName: "x.lps")
        #expect(read.points.map(\.elevationFt) == [921, 921.5, -282, nil, nil, nil])
    }

    @Test func aPointWhoseCoordinatesAreNotNumbersIsSkippedWhereTheWebWouldHandNaNToItsMap() throws {
        let read = try LpsReader.read(
            lps(
                [.null, "nan", "", "", "", 0, point(.nan, 34)],
                [.null, "inf", "", "", "", 0, point(-84, .infinity)],
                [.null, "ok", "", "", "", 0, point(-84, 34)]
            ), fileName: "x.lps")
        #expect(read.points.map(\.name) == ["ok"])
    }

    @Test func aGeometryThatIsNotAPointInEitherByteOrderIsSkipped() throws {
        let read = try LpsReader.read(
            lps(
                [.null, "line", "", "", "", 0, point(-84, 34, geometryClass: 2)],
                [.null, "big", "", "", "", 0, point(-84, 34, littleEndian: false)],
                [.null, "bigline", "", "", "", 0, point(-84, 34, littleEndian: false, geometryClass: 2)],
                [.null, "text", "", "", "", 0, "not a blob"]
            ), fileName: "x.lps")
        #expect(read.points.map(\.name) == ["big"])
        #expect(read.points[0].lat == 34 && read.points[0].lon == -84)
    }

    @Test func aNameThatIsANumberShowsAsTheNumberWhereTheWebWouldStopWithAnError() throws {
        let read = try LpsReader.read(
            lps(
                [.null, 42, "", "", "", 0, point(-84, 34)],
                [.null, 3.5, "", "", "", 0, point(-84, 34)],
                [.null, 0, "", "", "", 0, point(-84, 34)]  // zero is falsy there: no name
            ), fileName: "x.lps")
        #expect(read.points.map(\.name) == ["42", "3.5", ""])
    }

    @Test func aFirstColumnThatIsNullIsNullUnlessItIsTheRowId() throws {
        // The web fills a NULL first column with the row id whatever it is; SQLite does that only for INTEGER PRIMARY KEY.
        let plain = MiniSqlite.build(MiniSqlite.Table("T", "CREATE TABLE T (A TEXT, B TEXT)", rows: [[.null, "b"]]))
        #expect(try SqliteReader(bytes: plain).readTable("T")?.rows[0][0] == .null)
        let aliased = MiniSqlite.build(
            MiniSqlite.Table("T", "CREATE TABLE T (A INTEGER PRIMARY KEY, B TEXT)", rows: [[.null, "b"]], rowIds: [77]))
        #expect(try SqliteReader(bytes: aliased).readTable("T")?.rows[0][0] == 77)
    }

    @Test func aPointsTableOfTheWrongSortIsRefusedWithTheWebsMessage() {
        let noCoordinate = lps([.null, "a", "", "", "", 0, .null], sql: "CREATE TABLE Points (Pedigree INTEGER PRIMARY KEY, ID TEXT)")
        #expect(throws: FormatError("This .LPS file contains no readable points.")) {
            try LpsReader.read(noCoordinate, fileName: "x.lps")
        }
    }

    // MARK: .ths

    let threatsSql =
        "CREATE TABLE THREATS (ID LONG, MILSTD_ID TEXT(15), LATITUDE_DEG DOUBLE, LONGITUDE_DEG DOUBLE, OFFICIAL_NAME TEXT(50), INFORMATION TEXT(255), SOURCE TEXT(32))"
    let radarSql =
        "CREATE TABLE THREATRADAR (ID LONG, RADAR_TYPE TINYINT, SHOW_MASK INTEGER, SHOW_RANGE_RINGS INTEGER, RANGE_NMI DOUBLE, ANTENNAE_HEIGHT_FT DOUBLE, AGL_NOT_MSL INTEGER, "
        + "ELEVATION1 LONG, ELEVATION2 LONG, ELEVATION3 LONG, COLOR1 LONG, COLOR2 LONG, COLOR3 LONG, MASK1_VIEWABLE INTEGER, MASK2_VIEWABLE INTEGER, MASK3_VIEWABLE INTEGER)"

    func ths(_ threats: [[SqlValue]], _ radars: [[SqlValue]]? = nil) -> Data {
        var tables = [MiniSqlite.Table("THREATS", threatsSql, rows: threats)]
        if let radars { tables.append(MiniSqlite.Table("THREATRADAR", radarSql, rows: radars)) }
        return Data(MiniSqlite.build(tables))
    }

    func onlyRadar(_ row: [SqlValue]) throws -> Radar {
        let threats = try ThsReader.read(ths([[1, "S", 34.0, -84.0, "x", "", ""]], [row]))
        return try #require(threats.first?.radars.first)
    }

    @Test func aThreatWithNoPositionIsSkippedWhereTheWebPutsItAt00() throws {
        let read = try ThsReader.read(
            ths([
                [1, "S", .null, -84.0, "no lat", "", ""],
                [2, "S", 34.0, .null, "no lon", "", ""],
                [3, "S", "n/a", -84.0, "text lat", "", ""],
                [4, "S", 34.0, -84.0, "fine", "", ""],
            ]))
        #expect(read.map(\.name) == ["fine"])
    }

    @Test func aPositionWrittenAsTextStillReads() throws {
        let read = try ThsReader.read(ths([[1, "S", " 34.5 ", "-84.25", "text", "", ""]]))
        #expect(read[0].lat == 34.5 && read[0].lon == -84.25)
    }

    /// Not in Android's: text is read as JavaScript's `Number()` reads it, as the web reads the file, so a hexadecimal position reads
    /// as its number. Android reads text by a decimal pattern of its own and skips it.
    @Test func aPositionInHexadecimalTextReadsAsTheWebReadsIt() throws {
        let read = try ThsReader.read(ths([[1, "S", "0x22", "-84", "hex", "", ""]]))
        #expect(read[0].lat == 34)
    }

    @Test func aThreatWithNoRadarRowsOrNoRadarTableAtAllGetsTheTwoDefaultRadars() throws {
        for radars: [[SqlValue]]? in [nil, []] {
            let read = try ThsReader.read(ths([[1, "S", 34.0, -84.0, "x", "", ""]], radars))
            #expect(read[0].radars == Radars.defaultPair())
        }
    }

    @Test func textDefaultsApplyToEmptyAndMissingValuesAndBlankButPresentTextIsTrimmedToNothing() throws {
        let read = try ThsReader.read(
            ths([
                [1, .null, 34.0, -84.0, .null, .null, .null],
                [2, "", 34.0, -84.0, "", "", ""],
                [3, "  ", 35.0, -85.0, "  ", "  info  ", "  "],
            ]))
        #expect(read.map(\.name) == ["Threat", "Threat", ""])
        #expect(read.map(\.milstdId) == ["SHGPEWMAI------", "SHGPEWMAI------", ""])
        #expect(read.map(\.source) == ["SOF", "SOF", ""])
        #expect(read.map(\.information) == ["", "", "info"])
    }

    @Test func radarsJoinTheirThreatByIdWhetherSqliteKeptTheIdAsAnIntegerOrAReal() throws {
        let read = try ThsReader.read(
            ths(
                [[1.0, "S", 34.0, -84.0, "real id", "", ""], [2, "S", 35.0, -85.0, "int id", "", ""]],
                [
                    [1, 0, 1, 1, 30.0, 10.0, 1, 100, 200, 300, 7, 8, 9, 1, 0, 1],
                    [2.0, 1, 1, 1, 12.0, 10.0, 1, 100, 200, 300, 7, 8, 9, 1, 0, 1],
                    [99, 1, 1, 1, 12.0, 10.0, 1, 100, 200, 300, 7, 8, 9, 1, 0, 1],  // belongs to nobody
                ]))
        #expect(read[0].radars.map(\.rangeNmi) == [30])
        #expect(read[1].radars.map(\.rangeNmi) == [12])
    }

    @Test func aRadarRowWithNullsTakesTheTypesDefaultsAndFlagsFollowTheWeb() throws {
        let r = try onlyRadar([1, 1] + [SqlValue](repeating: .null, count: 14))
        var template = Radars.default(1)
        template.aglNotMsl = false  // AGL_NOT_MSL defaults to false, the rest to true
        #expect(r == template)
    }

    @Test func valuesTheRadarRowDoesGiveWinAndATypeOtherThanDetectionIsAnEngagementRadarThatKeepsItsNumber() throws {
        let r = try onlyRadar([1, 2, 0, 1, 8.5, 33.0, 1, 120, 250, 480, 11, 12, 13, 0, 1, 2])
        #expect(r.type == 2)
        #expect([r.showMask, r.showRangeRings, r.aglNotMsl] == [false, true, true])
        #expect([r.rangeNmi, r.antennaHeightFt] == [8.5, 33])
        #expect(r.bands.map(\.altFt) == [120, 250, 480])
        #expect(r.bands.map(\.colorIndex) == [11, 12, 13])
        #expect(r.bands.map(\.viewable) == [false, true, true])
        // The colours are the engagement defaults: a .ths holds AMPS's colour number, not a colour.
        #expect(r.bands.map(\.color) == Radars.default(1).bands.map(\.color))
        #expect(r.bands.map(\.alpha) == Radars.default(1).bands.map(\.alpha))
    }

    @Test func aRadarValueThatIsNotANumberTakesTheDefaultWhereTheWebWouldCarryNaN() throws {
        let r = try onlyRadar([1, 0, 1, 1, "far", "tall", 1, "low", 250, 500, "red", 3, 5, 1, 1, 1])
        let template = Radars.default(0)
        #expect(r.rangeNmi == template.rangeNmi)
        #expect(r.antennaHeightFt == template.antennaHeightFt)
        #expect(r.bands[0].altFt == template.bands[0].altFt)
        #expect(r.bands[0].colorIndex == template.bands[0].colorIndex)
    }

    /// Not in Android's, which never meets it there: a number past what an `Int` holds is cut to Kotlin's 32-bit range as Kotlin's
    /// `toInt()` cuts it, where Swift's `Int(_:)` would end the app.
    @Test func aRadarTypeOrColourPastTheRangeOfAnIntIsCutAsKotlinCutsIt() throws {
        let r = try onlyRadar([1, 1e300, 1, 1, 8.5, 33.0, 1, 120, 250, 480, -1e300, 12, 13, 0, 1, 1])
        #expect(r.type == Int(Int32.max))
        #expect(r.bands[0].colorIndex == Int(Int32.min))
    }

    @Test func aTableListWithNoThreatsTableSaysSoWithTheWebsMessage() {
        let bytes = Data(MiniSqlite.build(MiniSqlite.Table("OTHER", "CREATE TABLE OTHER (A)")))
        #expect(throws: FormatError("No THREATS table found — is this an AMPS .ths file?")) { try ThsReader.read(bytes) }
    }
}
