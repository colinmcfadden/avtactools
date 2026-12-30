import CoreJS
import CoreModel
import Foundation

/// Reads an AMPS `.LPS` file (local points) into a `LocalPointSet`.
///
/// An `.LPS` is a SpatiaLite database: a `Points` table whose `Coordinate` column holds a POINT geometry blob. Android's `LpsReader`, a
/// port of `parseLps.js`, held to `contracts/fixtures/localpoints`.
///
/// Rows the web skips are skipped here: a coordinate that is missing, short, not a POINT, or not in the SpatiaLite layout. One thing is
/// stricter: a point whose coordinates are not numbers at all is skipped too, where the web would pass NaN to its map.
public enum LpsReader {
    private static let notAnLps = "This doesn't look like an .LPS local points file."
    private static let noTable = "No Points table found — is this an .LPS local points file?"
    private static let noPoints = "This .LPS file contains no readable points."

    /// `fileName` names the set (without its `.lps`).
    public static func read(_ bytes: Data, fileName: String) throws(FormatError) -> LocalPointSet {
        let reader: SqliteReader
        do {
            reader = try SqliteReader(bytes)
        } catch {
            throw FormatError(notAnLps)
        }
        guard let table = try reader.readTable("Points") else { throw FormatError(noTable) }

        var points: [LocalPoint] = []
        for row in table.rows {
            guard case .blob(let blob) = table.value(row, "Coordinate"), let coordinate = decodeSpatialitePoint(blob) else { continue }
            // .LPS Elevation values are feet. Anything that is not a number is no elevation.
            let elevation: Double? =
                switch table.value(row, "Elevation") {
                case .integer(let i): Double(i)
                case .real(let d): d
                default: nil
                }
            points.append(
                LocalPoint(
                    name: Js.trim(JsText.text(table.value(row, "ID"), or: "")),
                    description: Js.trim(JsText.text(table.value(row, "Description"), or: "")),
                    // An empty group name is "Default"; a blank-but-present one stays blank, as on the web.
                    group: Js.trim(JsText.text(table.value(row, "GroupName"), or: "Default")),
                    icon: Js.trim(JsText.text(table.value(row, "IconName"), or: "")),
                    elevationFt: elevation,
                    lat: coordinate.lat,
                    lon: coordinate.lon
                ))
        }
        if points.isEmpty { throw FormatError(noPoints) }
        return LocalPointSet(name: withoutExtension(fileName), points: points)
    }

    /// The name less a last `.lps` in any case (the web's `/\.lps$/i`): ASCII letters only, as JavaScript folds them.
    private static func withoutExtension(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        guard scalars.count >= 4 else { return name }
        let tail = scalars.suffix(4).map(\.value)
        let isLps = tail[0] == 0x2E && tail[1] | 0x20 == 0x6C && tail[2] | 0x20 == 0x70 && tail[3] | 0x20 == 0x73
        return isLps ? String(String.UnicodeScalarView(scalars.dropLast(4))) : name
    }

    /// A SpatiaLite POINT blob: `[0]` 0x00, `[1]` byte order, `[2..5]` SRID, `[6..37]` the bounding box (four doubles), `[38]` 0x7C,
    /// `[39..42]` the geometry class (1 is a POINT), `[43..50]` x, `[51..58]` y, `[59]` 0xFE.
    private static func decodeSpatialitePoint(_ blob: [UInt8]) -> (lat: Double, lon: Double)? {
        guard blob.count >= 59, blob[0] == 0 else { return nil }
        let little = blob[1] == 1
        func bits(_ at: Int, _ count: Int) -> UInt64 {
            var value: UInt64 = 0
            for i in 0..<count { value = value << 8 | UInt64(blob[little ? at + count - 1 - i : at + i]) }
            return value
        }
        guard bits(39, 4) == 1 else { return nil }  // only POINT geometries appear in .LPS files
        let x = Double(bitPattern: bits(43, 8))
        let y = Double(bitPattern: bits(51, 8))
        guard x.isFinite, y.isFinite else { return nil }
        return (lat: y, lon: x)
    }
}
