import CoreGeo
import CoreJS
import CoreModel
import Foundation

/// The orange line that measures an analysed LZ (the web's `feature/lzMeasure/lzMeasure.js`): a corner, the tip of its length and the
/// tip of its width, and where along each side the other's label sits. It is kept in the diagram's `graphics.measurements`, the
/// collection the saved shape has always had (and Android and a mission pack carry as they find it), as one item with a fixed id, so
/// moving it is saved, opened again and shared like any graphic. Until it is moved there is no item, and the line is laid along the
/// LZ's box.
public enum LzMeasure {
    public static let id = "lz-dimensions"
    public static let type = "lzDimensions"

    /// The line as drawn. The label positions are fractions of 0 to 1.
    public struct Line: Equatable, Sendable {
        public var corner: LatLon
        public var lengthTip: LatLon
        public var widthTip: LatLon
        public var lengthLabelAt: Double
        public var widthLabelAt: Double

        public init(corner: LatLon, lengthTip: LatLon, widthTip: LatLon, lengthLabelAt: Double = 0.1, widthLabelAt: Double = 0.1) {
            self.corner = corner
            self.lengthTip = lengthTip
            self.widthTip = widthTip
            self.lengthLabelAt = lengthLabelAt
            self.widthLabelAt = widthLabelAt
        }

        /// Its length and width in whole feet, as the web's labels say them (turf's distance, rounded).
        public var lengthFt: Int { LzMeasure.feet(corner, lengthTip) }
        public var widthFt: Int { LzMeasure.feet(corner, widthTip) }
    }

    /// Which part of the line a finger holds.
    public enum Part: String, Sendable, CaseIterable {
        case corner, lengthTip, widthTip
    }

    /// `Number.isFinite(p?.lat) && Number.isFinite(p?.lon)`: only JSON numbers.
    static func place(_ point: JSONTree?) -> LatLon? {
        guard case .number(let lat)? = Js.prop(point, "lat"), case .number(let lon)? = Js.prop(point, "lon"),
            lat.value.isFinite, lon.value.isFinite
        else { return nil }
        return LatLon(lat: lat.value, lon: lon.value)
    }

    /// `Number.isFinite(t) ? clamp(t, 0, 1) : 0.1`.
    static func fraction(_ value: JSONTree?) -> Double {
        guard case .number(let n)? = value, n.value.isFinite else { return 0.1 }
        return fraction(n.value)
    }

    static func fraction(_ t: Double) -> Double { t.isFinite ? max(0, min(1, t)) : 0.1 }

    /// The saved measurement among a diagram's measurements, or nil when there is none it can draw.
    public static func saved(_ measurements: [JSONTree]) -> Line? {
        guard
            let item = measurements.first(where: {
                Js.prop($0, "id")?.stringValue == id && Js.prop($0, "type")?.stringValue == type
            }),
            let corner = place(Js.prop(item, "corner")), let lengthTip = place(Js.prop(item, "lengthTip")),
            let widthTip = place(Js.prop(item, "widthTip"))
        else { return nil }
        return Line(
            corner: corner, lengthTip: lengthTip, widthTip: widthTip, lengthLabelAt: fraction(Js.prop(item, "lengthLabelAt")),
            widthLabelAt: fraction(Js.prop(item, "widthLabelAt")))
    }

    /// Where the line starts on an LZ that has none saved: along the north-west corner of its box. Nil for fewer than three points,
    /// or one that is not a place (`Math.max` of a NaN is NaN).
    public static func defaultLine(_ detectedLZ: JSONTree?) -> Line? {
        guard case .array(let points)? = detectedLZ, points.count >= 3 else { return nil }
        let lats = points.map { JsNumber.of(Js.prop($0, "0")) }
        let lons = points.map { JsNumber.of(Js.prop($0, "1")) }
        guard (lats + lons).allSatisfy(\.isFinite), let north = lats.max(), let south = lats.min(), let west = lons.min(),
            let east = lons.max()
        else { return nil }
        return Line(
            corner: LatLon(lat: north, lon: west), lengthTip: LatLon(lat: south, lon: west), widthTip: LatLon(lat: north, lon: east))
    }

    /// The line as drawn: the saved one, else the default for the LZ.
    public static func line(_ measurements: [JSONTree], _ detectedLZ: JSONTree?) -> Line? {
        saved(measurements) ?? defaultLine(detectedLZ)
    }

    /// The measurements with this line in place: the saved item changed where it stands (any field a newer version added to it
    /// kept), or added at the end.
    public static func with(_ measurements: [JSONTree], _ line: Line) -> [JSONTree] {
        func point(_ p: LatLon) -> JSONTree { .object(["lat": .number(p.lat), "lon": .number(p.lon)]) }
        let at = measurements.firstIndex { Js.prop($0, "id")?.stringValue == id }
        var item = at.flatMap { measurements[$0].objectValue } ?? JSONObject()
        for (key, value) in [
            ("id", JSONTree.string(id)), ("type", .string(type)), ("corner", point(line.corner)), ("lengthTip", point(line.lengthTip)),
            ("widthTip", point(line.widthTip)), ("lengthLabelAt", .number(fraction(line.lengthLabelAt))),
            ("widthLabelAt", .number(fraction(line.widthLabelAt))),
        ] {
            item = item.setting(key, value)
        }
        guard let at else { return measurements + [.object(item)] }
        var list = measurements
        list[at] = .object(item)
        return list
    }

    /// The line with `part` moved to `to`. The corner moves alone; the sides follow it.
    public static func moving(_ line: Line, _ part: Part, to: LatLon) -> Line {
        var moved = line
        switch part {
        case .corner: moved.corner = to
        case .lengthTip: moved.lengthTip = to
        case .widthTip: moved.widthTip = to
        }
        return moved
    }

    public static func position(_ line: Line, _ part: Part) -> LatLon {
        switch part {
        case .corner: line.corner
        case .lengthTip: line.lengthTip
        case .widthTip: line.widthTip
        }
    }

    /// turf's `distance` in feet, rounded as the web's label is: the haversine on turf's sphere (6,371,008.8 m) and its 3.28084.
    public static func feet(_ a: LatLon, _ b: LatLon) -> Int {
        let rad = Double.pi / 180
        let dLat = (b.lat - a.lat) * rad
        let dLon = (b.lon - a.lon) * rad
        let h = pow(sin(dLat / 2), 2) + pow(sin(dLon / 2), 2) * cos(a.lat * rad) * cos(b.lat * rad)
        let c = 2 * atan2(h.squareRoot(), (1 - h).squareRoot())
        return Int(Js.round(c * 6_371_008.8 * 3.28084))
    }
}
