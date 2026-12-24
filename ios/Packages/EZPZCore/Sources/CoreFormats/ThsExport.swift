import CoreModel
import CorePlanning
import Foundation

/// The rows of an AMPS `.ths` for a set of threats. Android's `ThsExport`, a port of `build_ths_bytes` in `backend/ths_export.py`,
/// held to what that function writes (`contracts/fixtures/threats/export.json`).
///
/// A `.ths` is a SQLite database, and writing one is the platform's job: copy the bundled `threat_template.ths` (a real file with its
/// data removed, so the schema AMPS expects survives exactly), empty its `THREATS`, `THREATRADAR`, `SYSTEM` and `LINKS` tables, and
/// insert these rows. This holds everything that is a decision rather than plumbing: what goes in each column, what is cut to fit and
/// what a missing value becomes.
///
/// Rows are keyed by column name, in the order the backend names them. A column a row does not name takes its default (NULL, in the
/// template).
public enum ThsExport {
    /// One row: its columns and their values, in order.
    public struct Row: Sendable {
        public let columns: [String]
        public let values: [SqlValue]

        init(_ pairs: KeyValuePairs<String, SqlValue>) {
            columns = pairs.map(\.key)
            values = pairs.map(\.value)
        }

        /// The value of `column` (its name exactly), or nil if the row does not name it.
        public subscript(_ column: String) -> SqlValue? {
            columns.firstIndex { $0.utf16.elementsEqual(column.utf16) }.map { values[$0] }
        }
    }

    public struct Rows: Sendable {
        public let threats: [Row]
        public let radars: [Row]
        public let systems: [Row]
    }

    // AMPS's column widths: text is cut to them. Characters (code points), not UTF-16 units, so a symbol outside the Basic
    // Multilingual Plane (an emoji) is never split in two.
    private static let nameMax = 50
    private static let milstdMax = 15
    private static let informationMax = 255
    private static let sourceMax = 32

    /// What the backend writes into each threat's `CORRELATION_CODE`: this plus the threat's number.
    private static let correlationBase: Int64 = 2_100_000_000

    /// The colour numbers a band takes when the radar gave fewer than three.
    private static let defaultColors: [Int64] = [1, 3, 5]

    /// The `DATE_TIME` AMPS expects: `DDHHMMSSMMYYYY`, in UTC. Counted on the proleptic Gregorian calendar, as java.time counts.
    public static func dtg(_ at: Date) -> String {
        let seconds = Int64(at.timeIntervalSince1970.rounded(.down))
        let days = seconds >= 0 ? seconds / 86_400 : -((-seconds + 86_399) / 86_400)
        let ofDay = seconds - days * 86_400
        let date = LocalDate(epochDay: days)
        func two(_ n: Int64) -> String { n < 10 ? "0\(n)" : "\(n)" }
        let year = String(date.year)
        return two(Int64(date.day)) + two(ofDay / 3600) + two(ofDay / 60 % 60) + two(ofDay % 60) + two(Int64(date.month))
            + String(repeating: "0", count: Swift.max(0, 4 - year.count)) + year
    }

    public static func rows(_ threats: [Threat], dtg: String) -> Rows {
        var threatRows: [Row] = []
        var radarRows: [Row] = []
        var systemRows: [Row] = []

        for (index, threat) in threats.enumerated() {
            let id = Int64(index + 1)
            let name = cut(threat.name.isEmpty ? "Threat \(id)" : threat.name, nameMax)

            threatRows.append(
                Row([
                    "ID": .integer(id),
                    "CORRELATION_CODE": .integer(correlationBase + id),
                    "MILSTD_ID": .text(cut(threat.milstdId.isEmpty ? Radars.defaultMilstdId : threat.milstdId, milstdMax)),
                    "LATITUDE_DEG": .real(threat.lat),
                    "LONGITUDE_DEG": .real(threat.lon),
                    "DATE_TIME": .text(dtg),
                    "OFFICIAL_NAME": .text(name),
                    "APPROVED_NICKNAME": .text(""),
                    "ELLIPSE_ANGLE_DEG": .real(0),
                    "ELLIPSE_SMAJ_NMI": .real(0),
                    "ELLIPSE_SMIN_NMI": .real(0),
                    "INFORMATION": .text(cut(threat.information, informationMax)),
                    "SHOW_THREAT": flag(threat.showThreat),
                    "SHOW_ELLIPSES": .integer(0),
                    "ENABLE_EDIT": .integer(1),
                    "SOURCE": .text(cut(threat.source.isEmpty ? Radars.defaultSource : threat.source, sourceMax)),
                    "OB_TYPE": .integer(0),
                    "LABEL_TEXT_LEFT": .text(""),
                    "LABEL_TEXT_RIGHT": .text(""),
                    "geom": .null,
                ]))

            for radar in threat.radars {
                let bands = radar.bands
                // The three bands' altitudes, colours and visibility. A radar with fewer than three bands is padded, and the colours
                // are padded with all three defaults *after* the colours it did have (`zip(bands, (1, 3, 5)) + [1, 3, 5]` in the
                // backend), so with two bands the third colour is 1 rather than 5. That is what the backend writes today, and so what
                // these rows say.
                let altitudes = bands.map { KotlinNumbers.toLong($0.altFt) } + [0, 0, 0]
                let colors = bands.prefix(defaultColors.count).map { Int64($0.colorIndex) } + defaultColors
                let viewable = bands.map { flag($0.viewable) } + [.integer(1), .integer(1), .integer(1)]

                radarRows.append(
                    Row([
                        "ID": .integer(id),
                        "RADAR_TYPE": .integer(Int64(radar.type)),
                        "RADAR_LATITUDE_DEG": .real(0),
                        "RADAR_LONGITUDE_DEG": .real(0),
                        "SHOW_MASK": flag(radar.showMask),
                        "SHOW_RANGE_RINGS": flag(radar.showRangeRings),
                        "RANGE_NMI": .real(radar.rangeNmi),
                        "RANGE_LIMITED": .integer(0),
                        "CUSTOM_RANGE_NMI": .real(0),
                        "RADAR_ELEVATION": .integer(0),
                        "ANTENNAE_HEIGHT_FT": .real(radar.antennaHeightFt),
                        "AGL_NOT_MSL": flag(radar.aglNotMsl),
                        "ELEVATION1": .integer(altitudes[0]),
                        "ELEVATION2": .integer(altitudes[1]),
                        "ELEVATION3": .integer(altitudes[2]),
                        "DRAW_STYLE": .integer(2),
                        "BRUSH_STYLE": .integer(0),
                        "COLOR1": .integer(colors[0]),
                        "COLOR2": .integer(colors[1]),
                        "COLOR3": .integer(colors[2]),
                        "MASK1_VIEWABLE": viewable[0],
                        "MASK2_VIEWABLE": viewable[1],
                        "MASK3_VIEWABLE": viewable[2],
                        "geom": .null,
                    ]))
            }

            systemRows.append(
                Row([
                    "SYSTEM_CODE": .integer(id),
                    "SYSTEM_GROUP": .integer(2),
                    "SYSTEM_NAME": .text(name),
                    "EQUIPMENT_FKEY": .integer(id),
                    "USE_ENGAGEMENT": flag(threat.radars.contains { $0.type == Radars.engagement }),
                    "USE_DETECTION": flag(threat.radars.contains { $0.type == Radars.detection }),
                ]))
        }
        return Rows(threats: threatRows, radars: radarRows, systems: systemRows)
    }

    private static func flag(_ value: Bool) -> SqlValue { .integer(value ? 1 : 0) }

    /// The first `max` characters (code points) of `text`.
    private static func cut(_ text: String, _ max: Int) -> String {
        let scalars = text.unicodeScalars
        guard scalars.count > max else { return text }
        return String(String.UnicodeScalarView(scalars.prefix(max)))
    }
}
