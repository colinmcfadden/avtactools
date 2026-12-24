import CoreJS
import CoreModel
import Foundation

/// ForeFlight's one documented link (`foreflightmobile://maps/search?q=…`, docs/IOS_PLAN.md §3.1) for a place: its lat/long as the
/// route links write each point (`34.783817/-84.082190`), which ForeFlight's search takes and shows on its map.
public enum ForeFlightLinks {
    public static func place(_ at: LatLon) -> URL? {
        URL(
            string: "foreflightmobile://maps/search?q="
                + encodeUriComponent("\(JsNumber.toFixed(at.lat, 6))/\(JsNumber.toFixed(at.lon, 6))"))
    }

    /// JavaScript's `encodeURIComponent`, as the route links are written.
    static func encodeUriComponent(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            let c = Character(Unicode.Scalar(byte))
            if c.isASCII && (c.isLetter || c.isNumber || "-_.!~*'()".contains(c)) {
                out.append(c)
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}
