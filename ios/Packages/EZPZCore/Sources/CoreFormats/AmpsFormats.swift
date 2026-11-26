import CoreJS
import CoreModel

/// The attribute value formats AMPS / Mission X keep in the mission's XML parts (the web's `ampsFormats.js`), written with JavaScript's
/// number text (`JsNumber.toText`) because the web builds them by putting a computed number into a template literal and the files
/// must agree digit for digit:
///
/// | | |
/// |---|---|
/// | `AirspeedValue` | `raw 40 Ground Knot` |
/// | `CruiseWind` | `0 T/0 m/s` |
/// | `PlanAltitudeValue` | `raw15.24 m Foot AGL` |
/// | `CmdAlt` | `940.0032000000001 MM` (metres MSL) |
/// | `Elevation` | `924.7632000000001 m User` |
/// | `CmdClockTime` | `1/7/2026 6:24:09.0000 PM` |
public enum AmpsFormats {
    public static let ftToM = 0.3048
    public static let ktsToMps = 0.514444

    private static func text(_ value: Double) -> String { JsNumber.toText(value) }

    /// An airspeed type this does not know is written as ground speed, as the web does.
    public static func airspeed(_ airspeed: Airspeed) -> String {
        let name =
            same(airspeed.type, "ground")
            ? "Ground" : same(airspeed.type, "indicated") ? "Indicated" : same(airspeed.type, "true") ? "True" : "Ground"
        return "raw \(text(airspeed.value)) \(name) Knot"
    }

    public static func wind(_ dirTrue: Double, _ speedKts: Double) -> String { "\(text(dirTrue)) T/\(text(speedKts * ktsToMps)) m/s" }

    /// Anything but `msl` is above ground level.
    public static func planAltitude(_ valueFt: Double, _ ref: String) -> String {
        "raw\(text(valueFt * ftToM)) m Foot \(same(ref, "msl") ? "MSL" : "AGL")"
    }

    public static func cmdAlt(_ mslFt: Double) -> String { "\(text(mslFt * ftToM)) MM" }

    public static func elevation(_ groundFt: Double) -> String { "\(text(groundFt * ftToM)) m User" }

    /// `M/D/YYYY h:mm:ss.0000 AM`: no padding on the month, day or hour, a twelve-hour clock, and no fraction of a second.
    public static func clockTime(_ time: LocalDateTime) -> String {
        var hours12 = time.hour % 12
        if hours12 == 0 { hours12 = 12 }
        let meridiem = time.hour < 12 ? "AM" : "PM"
        return "\(time.month)/\(time.day)/\(time.year) \(hours12):\(two(time.minute)):\(two(time.second)).0000 \(meridiem)"
    }

    private static func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
}
