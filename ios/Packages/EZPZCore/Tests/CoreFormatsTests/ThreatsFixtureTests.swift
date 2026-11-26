import CoreJS
import CoreModel
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// `.ths` threat files: read as the web reads them (`threats/parse.json`), and written as the backend writes them
/// (`threats/export.json` for the inputs, `sqlite/tables.json` for the rows the backend's exporter produced). Android's
/// ThreatsFixtureTest.
struct ThreatsFixtureTests {
    let parsed: JSONObject
    let export: JSONObject
    let tables: JSONObject
    let tolerance: Double

    init() throws {
        parsed = try Fixtures.load("threats/parse.json")
        export = try Fixtures.load("threats/export.json")
        tables = try Fixtures.load("sqlite/tables.json")["threats.ths"]!.objectValue!
        tolerance = parsed["tolerance"]!.numberValue!.value
    }

    func inputs() throws -> [Threat] { try ModelJSON().decodeList(Threat.self, from: export["threats"]!) }

    var dtg: String { export["dtg"]!.stringValue! }

    func instant(_ text: String) throws -> Date { try #require(ISO8601DateFormatter().date(from: text)) }

    func text(_ value: SqlValue?) -> String { value?.textValue ?? "" }

    // MARK: Reading

    @Test func eachFileReadsAsTheWebReadsIt() throws {
        for (file, expected) in parsed["files"]!.objectValue! {
            let threats = try ThsReader.read(try Fixtures.bytes("sqlite/\(file)"))
            let actual = JSONTree.array(JSONArray(threats.map { ModelJSON().encode($0) }))
            let differences = JSONCompare.differences(expected, actual, tolerance: tolerance)
            #expect(differences.isEmpty, "\(file): \(differences.prefix(10).joined(separator: "\n"))")
        }
    }

    @Test func theRefusalsSayWhatTheWebSays() throws {
        func message(_ key: String) -> String { parsed["errors"]![key]!.stringValue! }
        #expect(throws: FormatError(message("not SQLite"))) { try ThsReader.read(Data("not a database".utf8)) }
        #expect(throws: FormatError(message("no THREATS table"))) { try ThsReader.read(try Fixtures.bytes("sqlite/deep-tree.db")) }
        #expect(throws: FormatError(message("no readable threats"))) { try ThsReader.read(try Fixtures.bytes("sqlite/threats-empty.ths")) }
    }

    @Test func whatTheExporterWroteIsWhatTheReaderGivesBack() throws {
        let read = try ThsReader.read(try Fixtures.bytes("sqlite/threats.ths"))
        let sent = try inputs()
        #expect(read.count == sent.count)
        for (i, (was, now)) in zip(sent, read).enumerated() {
            #expect(was.lat == now.lat, "threat \(i + 1) lat")
            #expect(was.lon == now.lon, "threat \(i + 1) lon")
            // A threat written with no radar comes back with the two defaults.
            let types = was.radars.isEmpty ? [0, 1] : was.radars.map(\.type)
            #expect(now.radars.map(\.type) == types, "threat \(i + 1) radar types")
        }
        #expect(read[2].name == "Threat 3")  // the exporter named it
    }

    // MARK: Writing

    @Test func theDateIsWrittenAsAmpsWritesIt() throws {
        #expect(ThsExport.dtg(try instant(export["nowUtc"]!.stringValue!)) == dtg)
        #expect(ThsExport.dtg(try instant("2000-01-01T00:00:00Z")) == "01000000012000")
        #expect(ThsExport.dtg(try instant("2099-12-31T23:59:59Z")) == "31235959122099")
        // A part of a second is dropped, as java.time's formatter drops it, and a time before 1970 counts back.
        #expect(ThsExport.dtg(Date(timeIntervalSince1970: 0.999)) == "01000000011970")
        #expect(ThsExport.dtg(Date(timeIntervalSince1970: -0.5)) == "31235959121969")
    }

    @Test func everyRowTheBackendWritesTheAppWrites() throws {
        let rows = ThsExport.rows(try inputs(), dtg: dtg)
        for (table, ours) in [("THREATS", rows.threats), ("THREATRADAR", rows.radars), ("SYSTEM", rows.systems)] {
            let expected = tables[table]!.objectValue!
            let columns = expected["columns"]!.arrayValue!.elements.map { $0.stringValue! }
            let theirs = expected["rows"]!.arrayValue!.elements
            #expect(ours.count == theirs.count, "\(table) row count")
            for (r, row) in ours.enumerated() where r < theirs.count {
                let unknown = row.columns.filter { !columns.contains($0) }
                #expect(unknown.isEmpty, "\(table) writes columns the template does not have: \(unknown)")
                for (c, column) in columns.enumerated() {
                    let problem = SqlValues.difference(theirs[r][c]!, row[column])
                    #expect(problem == nil, "\(table) row \(r + 1), \(column)")
                }
            }
        }
    }

    @Test func theExportersRowsCoverTheQuirksTheFixtureIsThereToPin() throws {
        let rows = ThsExport.rows(try inputs(), dtg: "02123456102026")
        // Characters, not UTF-16 units: the emoji at the 50th character survives the cut.
        let names = rows.threats.map { text($0["OFFICIAL_NAME"]) }
        #expect(names[1] == String(repeating: "A", count: 49) + "😀")
        #expect(names[2] == "Threat 3")
        #expect(names[6] == "   ")  // spaces are text: only an empty name takes the default
        #expect(rows.threats[6]["MILSTD_ID"] == " ")
        #expect(text(rows.threats[1]["MILSTD_ID"]).utf16.count == 15)
        #expect(text(rows.threats[1]["INFORMATION"]).utf16.count == 255)
        #expect(text(rows.threats[1]["SOURCE"]).utf16.count == 32)
        // Two bands: the third colour is 1, not 5; a fractional altitude is cut toward zero.
        let twoBands = try #require(rows.radars.first { $0["ID"] == 4 })
        #expect(["COLOR1", "COLOR2", "COLOR3"].map { twoBands[$0] } == [7, 8, 1])
        #expect(["ELEVATION1", "ELEVATION2", "ELEVATION3"].map { twoBands[$0] } == [250, 0, 0])
        #expect(["MASK1_VIEWABLE", "MASK2_VIEWABLE", "MASK3_VIEWABLE"].map { twoBands[$0] } == [0, 1, 1])
        // A threat with no radar still has a system row, using neither.
        let marker = try #require(rows.systems.first { $0["SYSTEM_CODE"] == 6 })
        #expect([marker["USE_ENGAGEMENT"], marker["USE_DETECTION"]] == [0, 0])
        #expect(rows.systems.count == rows.threats.count)
    }

    @Test func textThatFitsInCharactersIsNotTouchedThoughItIsLongerInUtf16Units() {
        let name = String(repeating: "😀", count: 40)  // 40 characters, 80 UTF-16 units
        var threat = Threat(
            name: name, milstdId: "SHGPEWMAI------", lat: 34, lon: -84, information: String(repeating: "😀", count: 200), source: "S",
            radars: [])
        let row = ThsExport.rows([threat], dtg: "02123456102026").threats[0]
        #expect(row["OFFICIAL_NAME"] == .text(name))
        #expect(row["INFORMATION"] == .text(String(repeating: "😀", count: 200)))
        threat.name = String(repeating: "😀", count: 60)
        #expect(ThsExport.rows([threat], dtg: "02123456102026").threats[0]["OFFICIAL_NAME"] == .text(String(repeating: "😀", count: 50)))
    }

    /// Not in Android's: a name cut by code points, not by Swift's characters, so a letter and the combining mark after it count as
    /// two, as AMPS's column counts them.
    @Test func aNameIsCutByCodePointsNotGraphemes() {
        let accented = String(repeating: "e\u{301}", count: 30)  // 30 characters to Swift, 60 code points
        let threat = Threat(name: accented, milstdId: "S", lat: 34, lon: -84, information: "", source: "S", radars: [])
        let cut = ThsExport.rows([threat], dtg: "02123456102026").threats[0]["OFFICIAL_NAME"]?.textValue ?? ""
        #expect(cut.unicodeScalars.count == 50)
    }

    @Test func noThreatsNoRows() {
        let rows = ThsExport.rows([], dtg: "02123456102026")
        #expect(rows.threats.isEmpty && rows.radars.isEmpty && rows.systems.isEmpty)
    }
}
