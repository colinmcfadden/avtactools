import Foundation
import Testing

@testable import CoreFormats

/// The test builder's own output: read back by the reader, and (when asked) written out for SQLite to check. Android's
/// MiniSqliteTest.
struct MiniSqliteTests {
    let table = MiniSqlite.Table(
        "T", "CREATE TABLE T (ID INTEGER PRIMARY KEY, N, S TEXT, B BLOB, R REAL)",
        rows: [
            [.null, 0, "zero", .blob([]), 0.5],
            [.null, 1, "one", .blob([1, 2, 3]), -1.25],
            [.null, -1, "ÀÉ 😀", .blob([0]), 1e300],
            [.null, 300, "", .null, .null],
            [.null, -70000, .text(String(repeating: "x", count: 200)), .null, .real(5e-324)],
            [.null, .integer(1 << 40), "", .null, .null],
            [.null, .integer(.min), "", .null, .null],
            [.null, .integer(.max), "", .null, .null],
        ],
        rowIds: [5, 6, 7, 8, 9, 10, 11, 12]
    )

    @Test func whatItBuildsReadsBackAsItWasWritten() throws {
        let read = try #require(try SqliteReader(bytes: MiniSqlite.build(table)).readTable("T"))
        #expect(read.columns == ["ID", "N", "S", "B", "R"])
        #expect(read.rows.map { $0[0] } == [5, 6, 7, 8, 9, 10, 11, 12])  // the rowid alias
        #expect(read.rows.map { $0[1] } == [0, 1, -1, 300, -70000, .integer(1 << 40), .integer(.min), .integer(.max)])
        #expect(read.rows.map { $0[2] } == ["zero", "one", "ÀÉ 😀", "", .text(String(repeating: "x", count: 200)), "", "", ""])
        #expect(read.rows[1][3] == .blob([1, 2, 3]))
        #expect(read.rows[3][3] == .null)
        #expect(read.rows.prefix(3).map { $0[4] } == [0.5, -1.25, 1e300])
        #expect(read.rows[4][4] == .real(5e-324))
    }

    @Test func itWritesInEitherUtf16OrderToo() throws {
        for encoding in [MiniSqlite.utf16le, MiniSqlite.utf16be] {
            let read = try #require(try SqliteReader(bytes: MiniSqlite.build(table, encoding: encoding)).readTable("T"))
            #expect(read.rows[2][2] == "ÀÉ 😀", "encoding \(encoding)")
        }
    }

    /// Set `MINISQLITE_DUMP` to a folder to write the databases out, and open them with the `sqlite3` tool.
    @Test func itCanWriteAFileForSqliteToCheck() throws {
        guard let folder = ProcessInfo.processInfo.environment["MINISQLITE_DUMP"] else { return }
        let base = URL(fileURLWithPath: folder, isDirectory: true)
        try Data(MiniSqlite.build(table)).write(to: base.appending(path: "mini.db"))
        try Data(MiniSqlite.build(table, encoding: MiniSqlite.utf16le)).write(to: base.appending(path: "mini16.db"))
    }
}
