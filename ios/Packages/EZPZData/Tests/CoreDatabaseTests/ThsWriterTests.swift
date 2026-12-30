import CoreFormats
import CoreJS
import CoreModel
import CoreTemplates
import CoreTesting
import Foundation
import GRDB
import Testing

@testable import CoreDatabase

/// The `.ths` written here, read back by our own reader and by SQLite, held to the file the backend writes for the same threats
/// (`threats/export.json` the inputs, `sqlite/threats.ths` and `tables.json` what it wrote).
@Suite(.serialized) struct ThsWriterTests {
    private let export: JSONObject
    private let built: Data
    /// When the backend's file says it was written (`dtg` of export.json).
    private static let written = "2026-10-02T12:34:56Z"

    init() throws {
        export = try Fixtures.load("threats/export.json")
        let threats = try ModelJSON().decodeList(Threat.self, from: export["threats"]!)
        let at = try #require(ISO8601DateFormatter().date(from: Self.written))
        built = try ThsWriter.build(threats, now: at, template: try #require(Templates.threats()))
    }

    @Test func everyRowOfEveryTableIsTheBackends() throws {
        let theirs = try SqliteReader(try Fixtures.bytes("sqlite/threats.ths"))
        let ours = try SqliteReader(built)
        for table in ["THREATS", "THREATRADAR", "SYSTEM", "LINKS"] {
            let a = try #require(try theirs.readTable(table))
            let b = try #require(try ours.readTable(table))
            #expect(a.columns == b.columns)
            #expect(a.rows == b.rows, "\(table)")
        }
        #expect(try ThsReader.read(built) == ThsReader.read(try Fixtures.bytes("sqlite/threats.ths")))
    }

    /// AMPS expects exactly its schema: a table more than the template's is the kind of thing that makes an import fail unseen.
    @Test func theSchemaIsTheTemplates() throws {
        func schema(_ bytes: Data) throws -> [String] {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).ths")
            defer { try? FileManager.default.removeItem(at: url) }
            try bytes.write(to: url)
            return try DatabaseQueue(path: url.path).read {
                try String.fetchAll($0, sql: "SELECT type || name || coalesce(sql, '') FROM sqlite_master ORDER BY rowid")
            }
        }
        #expect(try schema(built) == schema(try #require(Templates.threats())))
    }

    @Test func nothingOfItStaysBehind() throws {
        let left = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter {
            $0.hasPrefix("ths-")
        }
        #expect(left.isEmpty)
    }

    @Test func noThreatsIsAnEmptyFile() throws {
        let empty = try ThsWriter.build([], template: try #require(Templates.threats()))
        #expect(try SqliteReader(empty).readTable("THREATS")?.rows.isEmpty == true)
    }
}
