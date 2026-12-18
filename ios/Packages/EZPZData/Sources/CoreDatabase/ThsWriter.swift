import CoreFormats
import CoreModel
import Foundation
import GRDB

/// Writes an AMPS `.ths` from threats (Android's `ThsWriter`): copies the bundled template, empties its `THREATS`, `THREATRADAR`, `SYSTEM`
/// and `LINKS` tables, and inserts the rows `ThsExport` says. SQLite itself writes it, because that is a database and not a format to
/// imitate.
///
/// - **The schema must come out as it went in**: nothing is made in it, and the template's one virtual table (`@INFO_SCHEMA_COLUMNS`, a
///   module only AMPS has) is never touched, which SQLite allows.
/// - **The file holds threats, so it does not stay**: it is built in a folder of its own that is deleted whatever happens.
public enum ThsWriter {
    static let emptied = ["THREATS", "THREATRADAR", "SYSTEM", "LINKS"]

    /// The `.ths` for `threats`, dated `now` (UTC, as AMPS writes it), on `template`.
    public static func build(_ threats: [Threat], now: Date = Date(), template: Data) throws -> Data {
        let rows = ThsExport.rows(threats, dtg: ThsExport.dtg(now))
        let folder = FileManager.default.temporaryDirectory.appending(path: "ths-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "threats.ths")
        try template.write(to: file)
        var configuration = Configuration()
        configuration.foreignKeysEnabled = false  // as the backend's writer, and AMPS
        let queue = try DatabaseQueue(path: file.path, configuration: configuration)
        try queue.write { db in
            for table in emptied { try db.execute(sql: "DELETE FROM \(table)") }
            try insert(rows.threats, into: "THREATS", db)
            try insert(rows.radars, into: "THREATRADAR", db)
            try insert(rows.systems, into: "SYSTEM", db)
        }
        try queue.close()
        return try Data(contentsOf: file)
    }

    private static func insert(_ rows: [ThsExport.Row], into table: String, _ db: Database) throws {
        for row in rows {
            let names = row.columns.map { "\"\($0)\"" }.joined(separator: ", ")
            let places = row.columns.map { _ in "?" }.joined(separator: ", ")
            try db.execute(sql: "INSERT INTO \(table) (\(names)) VALUES (\(places))", arguments: StatementArguments(row.values.map(value)))
        }
    }

    private static func value(_ v: SqlValue) -> DatabaseValue {
        switch v {
        case .null: .null
        case .integer(let n): n.databaseValue
        case .real(let d): d.databaseValue
        case .text(let s): s.databaseValue
        case .blob(let b): Data(b).databaseValue
        }
    }
}
