import CoreJS
import CoreModel
import Foundation

/// Reads an AMPS `.ths` threat file into `Threat`s.
///
/// A `.ths` is a SQLite database: a `THREATS` table for each threat's identity and position, and a `THREATRADAR` table of detection
/// and engagement radars, tied to a threat by `ID`. Android's `ThsReader`, a port of `parseThs.js`, held to
/// `contracts/fixtures/threats`.
///
/// What a file does not say is filled from the web's defaults for a radar of that type (its range, antenna height and band
/// altitudes), and the overlay colours always come from those defaults: a `.ths` stores AMPS's colour *number*, not a colour.
///
/// Two places are stricter than the web, which has no good answer for either. A threat with no position (a NULL, or text that is not
/// a number) is skipped rather than placed at 0°, 0°, and a radar value that is not a number takes the radar type's default rather
/// than becoming NaN.
public enum ThsReader {
    private static let notAThs = "This doesn't look like an AMPS .ths threat file."
    private static let noTable = "No THREATS table found — is this an AMPS .ths file?"
    private static let noThreats = "This .ths file contains no readable threats."

    public static func read(_ bytes: Data) throws(FormatError) -> [Threat] {
        let reader: SqliteReader
        do {
            reader = try SqliteReader(bytes)
        } catch {
            throw FormatError(notAThs)
        }
        guard let threats = try reader.readTable("THREATS") else { throw FormatError(noTable) }
        let radars = try reader.readTable("THREATRADAR")

        var radarsByThreat: [Key: [[SqlValue]]] = [:]
        if let radars {
            for row in radars.rows {
                guard let id = key(radars.value(row, "ID")) else { continue }
                radarsByThreat[id, default: []].append(row)
            }
        }

        var out: [Threat] = []
        for row in threats.rows {
            guard let lat = coordinate(threats.value(row, "LATITUDE_DEG")), let lon = coordinate(threats.value(row, "LONGITUDE_DEG"))
            else { continue }
            let radarRows = key(threats.value(row, "ID")).flatMap { radarsByThreat[$0] } ?? []
            let parsed = radars.map { table in radarRows.map { radar(table, $0) } } ?? []
            out.append(
                Threat(
                    name: Js.trim(JsText.text(threats.value(row, "OFFICIAL_NAME"), or: Radars.defaultName)),
                    milstdId: Js.trim(JsText.text(threats.value(row, "MILSTD_ID"), or: Radars.defaultMilstdId)),
                    lat: lat,
                    lon: lon,
                    information: Js.trim(JsText.text(threats.value(row, "INFORMATION"), or: "")),
                    source: Js.trim(JsText.text(threats.value(row, "SOURCE"), or: Radars.defaultSource)),
                    showThreat: true,
                    radars: parsed.isEmpty ? Radars.defaultPair() : parsed
                ))
        }
        if out.isEmpty { throw FormatError(noThreats) }
        return out
    }

    private static func radar(_ table: SqlTable, _ row: [SqlValue]) -> Radar {
        let typeNumber = JsText.number(table.value(row, "RADAR_TYPE"))
        let type = typeNumber.isFinite && typeNumber != 0 ? KotlinNumbers.toInt(typeNumber) : 0
        var radar = Radars.default(type)
        radar.bands = radar.bands.enumerated().map { i, band in
            RadarBand(
                altFt: number(table.value(row, "ELEVATION\(i + 1)"), band.altFt),
                color: band.color,
                alpha: band.alpha,
                colorIndex: KotlinNumbers.toInt(number(table.value(row, "COLOR\(i + 1)"), Double(band.colorIndex))),
                viewable: flag(table.value(row, "MASK\(i + 1)_VIEWABLE"), true)
            )
        }
        radar.rangeNmi = number(table.value(row, "RANGE_NMI"), radar.rangeNmi)
        radar.antennaHeightFt = number(table.value(row, "ANTENNAE_HEIGHT_FT"), radar.antennaHeightFt)
        radar.aglNotMsl = flag(table.value(row, "AGL_NOT_MSL"), false)
        radar.showMask = flag(table.value(row, "SHOW_MASK"), true)
        radar.showRangeRings = flag(table.value(row, "SHOW_RANGE_RINGS"), true)
        return radar
    }

    /// A threat's `ID` as a map key: numbers match whether SQLite stored them as integers or reals, and are told apart as a boxed
    /// Kotlin `Double` tells them (every NaN alike, 0 and -0 apart); text by its UTF-16 units.
    private enum Key: Hashable {
        case number(UInt64)
        case text(UTF16Key)
    }

    private static func key(_ id: SqlValue) -> Key? {
        func number(_ d: Double) -> Key { .number(d.isNaN ? Double.nan.bitPattern : d.bitPattern) }
        return switch id {
        case .integer(let i): number(Double(i))
        case .real(let d): number(d)
        case .text(let s): .text(UTF16Key(s))
        case .null, .blob: nil
        }
    }

    /// A latitude or longitude: a number in the file, or nil.
    private static func coordinate(_ value: SqlValue) -> Double? {
        if value.isNull { return nil }
        let number = JsText.number(value)
        return number.isFinite ? number : nil
    }

    /// `Number(value ?? default)`, with a value that is not a number taking the default as well.
    private static func number(_ value: SqlValue, _ fallback: Double) -> Double {
        if value.isNull { return fallback }
        let number = JsText.number(value)
        return number.isFinite ? number : fallback
    }

    /// `Number(value ?? default) !== 0`: NULL is the default, and anything that is not zero is true.
    private static func flag(_ value: SqlValue, _ fallback: Bool) -> Bool {
        value.isNull ? fallback : JsText.number(value) != 0
    }
}
