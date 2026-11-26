import Foundation

/// What a file somebody sent to the app is.
public enum FileKind: Sendable, Hashable {
    /// An AMPS `.LPS`: a SQLite database with a `Points` table.
    case localPoints
    /// An AMPS `.ths`: a SQLite database with a `THREATS` table.
    case threats
    /// An AMPS `.msnx`: a zip of XML documents.
    case mission
    /// Not something the app opens.
    case unknown
}

/// Tells what a file is by what is in it, falling back to what it is called. An `.LPS` and a `.ths` have no media type of their own
/// and arrive from other apps as `application/octet-stream`, so the name cannot be trusted and the content decides: a SQLite database
/// is asked for its tables, a zip is a mission. Only when the content does not say (a file cut short, a database with neither table)
/// does the extension choose, so the reader for that kind refuses it in its own words ("This doesn't look like an AMPS .ths threat
/// file") rather than the app saying only "unknown".
///
/// The file comes from whoever sent it, so this reads nothing but the header and the schema, and a damaged file is `.unknown` (or the
/// kind its name claims) and never an error.
public enum FileKinds {
    private static let zipMagic: [UInt8] = [0x50, 0x4B, 0x03, 0x04]

    public static func detect(_ name: String?, _ bytes: Data) -> FileKind {
        let hinted = byName(name)
        if bytes.starts(with: zipMagic) { return .mission }
        guard bytes.starts(with: SqliteReader.magic) else { return hinted ?? .unknown }
        guard let reader = try? SqliteReader(bytes) else { return hinted ?? .unknown }
        // A schema that will not read is no table, not a failure.
        let threats = (try? reader.hasTable("THREATS")) ?? false
        let points = (try? reader.hasTable("Points")) ?? false
        switch (threats, points) {
        case (true, true): return hinted == .localPoints ? .localPoints : .threats
        case (true, false): return .threats
        case (false, true): return .localPoints
        case (false, false): return hinted ?? .unknown
        }
    }

    /// What the name claims, or nil. Only the extension counts; the same file may arrive as `Points.LPS` or `points.lps`. Compared by
    /// code points, as Kotlin's `endsWith` compares, not by Swift's characters.
    public static func byName(_ name: String?) -> FileKind? {
        guard let lower = name?.lowercased().unicodeScalars else { return nil }
        func endsWith(_ suffix: String) -> Bool { lower.reversed().starts(with: suffix.unicodeScalars.reversed()) }
        if endsWith(".lps") { return .localPoints }
        if endsWith(".ths") { return .threats }
        if endsWith(".msnx") { return .mission }
        return nil
    }
}
