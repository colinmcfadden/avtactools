import CoreJS
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// The reader against what SQLite itself says is in each table (`contracts/fixtures/sqlite/tables.json`, written from Python's
/// `sqlite3`). The web's reader and Android's are held to the same file, so none can drift apart. Android's SqliteFixtureTest.
struct SqliteFixtureTests {
    let tables: JSONObject

    init() throws { tables = try Fixtures.load("sqlite/tables.json") }

    func rows(_ file: String, _ table: String) -> [JSONTree] { tables[file]![table]!["rows"]!.arrayValue!.elements }

    @Test func everyTableOfEveryFileReadsAsSqliteReadsIt() throws {
        var checked = 0
        for (file, contents) in tables {
            let reader = try SqliteReader(try Fixtures.bytes("sqlite/\(file)"))
            for (table, expected) in contents.objectValue! {
                let label = "\(file) / \(table)"
                let actual = try #require(try reader.readTable(table), "\(label): no table")
                let columns = expected["columns"]!.arrayValue!.elements.map { $0.stringValue! }
                let rows = expected["rows"]!.arrayValue!.elements
                #expect(actual.columns == columns, "\(label)")
                #expect(actual.rows.count == rows.count, "\(label): row count")
                for (r, row) in rows.enumerated() where r < actual.rows.count {
                    for (c, value) in row.arrayValue!.elements.enumerated() {
                        let problem = SqlValues.difference(value, c < actual.rows[r].count ? actual.rows[r][c] : nil)
                        #expect(problem == nil, "\(label) row \(r + 1), \(columns[c])")
                    }
                }
                checked += 1
            }
        }
        #expect(checked >= 10)
    }

    @Test func theFixturesCoverWhatTheReaderIsFor() {
        #expect(rows("deep-tree.db", "Numbers").count == 3000)  // a b-tree three levels deep
        #expect(rows("local-points-large.lps", "Points").count > 400)  // interior pages
        let spill = rows("local-points-large.lps", "Points").map { ($0[2]?.stringValue ?? "").utf16.count }.max() ?? 0
        #expect(spill > 5000, "a value long enough to spill onto overflow pages")
        let kinds = Set(rows("values.db", "Mixed").map { $0[1]!.stringValue! })
        #expect(kinds == ["null", "int", "real", "text", "blob"])
    }

    @Test func aTableThatIsNotThereIsNilAndSoIsOneAskedForInAnotherCase() throws {
        let reader = try SqliteReader(try Fixtures.bytes("sqlite/local-points.lps"))
        #expect(try reader.readTable("Nope") == nil)
        #expect(try reader.readTable("points")?.rows.count == 13)
        #expect(try reader.readTable("POINTS")?.rows.count == 13)
    }

    @Test func aColumnIsFoundWithoutRegardToCase() throws {
        let table = try #require(try SqliteReader(try Fixtures.bytes("sqlite/local-points.lps")).readTable("Points"))
        let first = table.rows[0]
        #expect(table.value(first, "id") == "3MILE")
        #expect(table.value(first, "ID") == "3MILE")
        #expect(table.value(first, "NoSuchColumn") == .null)
        #expect(table.column("NoSuchColumn") == nil)
    }

    @Test func textInEitherUtf16ByteOrderReadsAsTheTextItIs() throws {
        for file in ["utf16le.db", "utf16be.db"] {
            let table = try #require(try SqliteReader(try Fixtures.bytes("sqlite/\(file)")).readTable("Words"))
            #expect(table.rows.map { $0[1] } == ["hello", "ÀÉÎ ⛰", "emoji 😀 pair", ""], "\(file)")
        }
    }

    @Test func aFileThatIsNotSqliteIsRefused() {
        for bytes in [Array("not a database".utf8), [], [UInt8](repeating: 0, count: 4096)] {
            #expect(throws: FormatError("This file is not a SQLite database.")) { try SqliteReader(bytes: bytes) }
        }
    }
}
