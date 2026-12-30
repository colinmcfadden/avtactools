import CoreJS
import CoreModel

/// Readers for the AMPS / Mission X attribute value formats, the inverse of what AMPS writes into a mission's `points.xml` and
/// `legs.xml`. A port of `ampsParse.js`.
///
///     AirspeedValue  "raw 80 Ground Knot"
///     CruiseWind     "0 T/0 m/s"           (direction in degrees true / speed in m/s)
///     CmdAlt         "341.0712 MM"         (metres MSL)
///     Elevation      "325.8312 m DAFIF"    (metres of ground, source-tagged)
///     CmdClockTime   "9/17/2025 12:00:00.0000 AM"
///
/// These formats are reverse-engineered, so the readers are as forgiving as the web's: a value that does not fit comes back nil
/// rather than throwing.
enum AmpsParse {
    /// The factor `ampsParse.js` uses, which is not the one aircraft geometry uses.
    static let ftPerM = 3.28084
    private static let mpsToKts = 1 / 0.514444

    /// JavaScript's `Math.round`: halves go up.
    static func jsRound(_ x: Double) -> Double { Js.round(x) }

    private static let space1 = AsciiPattern.Piece.run(.space, min: 1, max: .max, group: nil)
    private static let space0 = AsciiPattern.Piece.run(.space, min: 0, max: .max, group: nil)

    /// `([\d.]+)\s+(Ground|Indicated|True)\s+Knot`, case-insensitive.
    private static let airspeedPattern = AsciiPattern(
        .run(.digitsAndDot, min: 1, max: .max, group: 1), space1, .words(["Ground", "Indicated", "True"], group: 2), space1,
        .words(["Knot"], group: nil))

    /// `(-?[\d.]+)\s*T\s*/\s*([\d.]+)\s*m/s`, case-insensitive. The minus sign is its own piece inside the first group.
    private static let windPattern = AsciiPattern(
        .run(AsciiSet("-"), min: 0, max: 1, group: 1), .run(.digitsAndDot, min: 1, max: .max, group: 2), space0,
        .words(["T"], group: nil), space0, .run(AsciiSet("/"), min: 1, max: 1, group: nil), space0,
        .run(.digitsAndDot, min: 1, max: .max, group: 3), space0, .words(["m/s"], group: nil))

    /// `-?[\d.]+`.
    private static let metersPattern = AsciiPattern(
        .run(AsciiSet("-"), min: 0, max: 1, group: 1), .run(.digitsAndDot, min: 1, max: .max, group: 2))

    /// `(\d{1,2})/(\d{1,2})/(\d{4})\s+(\d{1,2}):(\d{2}):(\d{2})(?:[.\d]*)?\s*(AM|PM)`, case-insensitive.
    private static let clockPattern = AsciiPattern(
        .run(.digits, min: 1, max: 2, group: 1), .run(AsciiSet("/"), min: 1, max: 1, group: nil),
        .run(.digits, min: 1, max: 2, group: 2), .run(AsciiSet("/"), min: 1, max: 1, group: nil),
        .run(.digits, min: 4, max: 4, group: 3), space1,
        .run(.digits, min: 1, max: 2, group: 4), .run(AsciiSet(":"), min: 1, max: 1, group: nil),
        .run(.digits, min: 2, max: 2, group: 5), .run(AsciiSet(":"), min: 1, max: 1, group: nil),
        .run(.digits, min: 2, max: 2, group: 6), .run(.digitsAndDot, min: 0, max: .max, group: nil), space0,
        .words(["AM", "PM"], group: 7))

    /// JavaScript's `parseFloat`: the number a string *starts with*, NaN if it starts with none. So `"12.5px"` is 12.5 and `""` is NaN.
    static func jsParseFloat(_ text: String?) -> Double {
        guard let text else { return .nan }
        return JsNumber.parseFloat(text)
    }

    /// `"raw 80 Ground Knot"` to 80 ground.
    static func airspeed(_ raw: String?) -> Airspeed? {
        guard let raw, let m = airspeedPattern.find(raw) else { return nil }
        return Airspeed(jsRound(jsParseFloat(m[0])), m[1].lowercased())
    }

    /// `"270 T/10.5 m/s"` to 270 degrees at 20 knots.
    static func wind(_ raw: String?) -> Wind? {
        guard let raw, let m = windPattern.find(raw) else { return nil }
        return Wind(dirTrue: jsRound(jsParseFloat(m[0] + m[1])), speedKts: jsRound(jsParseFloat(m[2]) * mpsToKts))
    }

    /// Metres to whole feet, as the plan stores ground elevations and planned altitudes.
    static func feetFromMeters(_ meters: Double) -> Double { jsRound(meters * ftPerM) }

    /// The leading number of a metres-tagged field (`"341.07 MM"`, `"325 m DAFIF"`), in metres.
    static func meters(_ raw: String?) -> Double? {
        guard let raw, let m = metersPattern.find(raw) else { return nil }
        return jsParseFloat(m[0] + m[1])
    }

    /// A clock as AMPS writes it: its date (`2025-09-17`) and time of day (`13:30:00`).
    struct Clock: Hashable, Sendable {
        let date: String
        let time: String
    }

    static func clock(_ raw: String?) -> Clock? {
        guard let raw, let m = clockPattern.find(raw) else { return nil }
        // At most two ASCII digits, so it is a number.
        var hour = Int(m[3])! % 12
        if m[6].uppercased() == "PM" { hour += 12 }
        return Clock(date: "\(m[2])-\(pad2(m[0]))-\(pad2(m[1]))", time: "\(pad2(String(hour))):\(m[4]):\(m[5])")
    }

    private static func pad2(_ text: String) -> String { text.utf16.count >= 2 ? text : "0" + text }
}
