import CoreGeo
import CoreJS
import CoreModel
import Foundation

/// What an LZ card says besides its picture: the web's `ExportModal` form, filled from the open LZ/PZ and then the person's to change. The
/// same values go to the server for the workbook (`fields`) and onto the PDF drawn on the device.
public struct LzCardForm: Equatable, Sendable {
    public var label = "LZ"
    public var name = ""
    public var objective = ""
    public var mgrs = ""
    public var latLong = ""
    public var elevation = ""
    public var callSign = ""
    public var freq = ""
    public var landingFormation = "STAG RIGHT"
    public var takeoffFormation = "STAG RIGHT"
    public var spacing = "N/A"
    public var landDir = ""
    public var takeoffDir = ""
    public var goAround = "LEFT"
    public var weaponsControl = "HOLD"
    public var weaponsStatus = "STOWED"
    public var door = "OPEN"
    public var load = "LEFT"
    public var remarks = ""
    /// The NOTAMs put into the remarks.
    public private(set) var notams: [String] = []

    /// One choice of a list: what the card says, and what the person reads.
    public struct Choice: Equatable, Sendable, Identifiable {
        public let value: String
        public let words: String
        public var id: String { value }
        init(_ value: String, _ words: String? = nil) {
            self.value = value
            self.words = words ?? value
        }
    }

    public static let labels = [Choice("LZ"), Choice("PZ")]
    public static let formations = [
        Choice("STAG LEFT"), Choice("STAG RIGHT"), Choice("TRAIL"), Choice("ECHELON LEFT"), Choice("ECHELON RIGHT"), Choice("VEE"),
        Choice("COMBAT CRUISE"), Choice("CBT CRUISE L", "COMBAT CRUISE LEFT"), Choice("CBT CRUISE R", "COMBAT CRUISE RIGHT"),
        Choice("CBT TRAIL", "COMBAT TRAIL"), Choice("CBT SPREAD", "COMBAT SPREAD"),
    ]
    public static let spacings = [Choice("N/A"), Choice("TIGHT"), Choice("CLOSE"), Choice("LOOSE"), Choice("EXT", "EXTENDED")]
    public static let controls = [
        Choice("NONE", "None"), Choice("HOLD", "WEAPONS HOLD"), Choice("TIGHT", "WEAPONS TIGHT"), Choice("FREE", "WEAPONS FREE"),
    ]
    public static let statuses = [Choice("NONE", "None"), Choice("ARMED"), Choice("LOADED"), Choice("STOWED"), Choice("CLEARED")]
    public static let sides = [Choice("LEFT", "Left"), Choice("RIGHT", "Right")]
    public static let doors = [Choice("OPEN", "Open"), Choice("CLOSED", "Closed")]

    public init() {}

    /// The card for an analysed LZ/PZ. **Not like the web:** its name is the LZ/PZ's own when it has one (`LZ HAWK` is an LZ called HAWK),
    /// which the web leaves to be typed; the go-around's side is the one drawn, which the web leaves at left; and the door starts at the
    /// first of its choices, where the web sends a word that is not among them.
    public init(_ diagram: Diagram, named: Bool) {
        if named {
            let words = diagram.name.uppercased().split(separator: " ", maxSplits: 1).map(String.init)
            if words.count == 2, ["LZ", "PZ"].contains(words[0]) {
                (label, name) = (words[0], words[1])
            } else {
                name = words.joined(separator: " ")
            }
        }
        if let t = diagram.target {
            // The grid the LZ/PZ keeps, as its card in the panel says it; one kept without its spaces is written again.
            mgrs = t.mgrs.contains(" ") ? t.mgrs : MgrsConverter.toMgrs(t.lat, t.lon)?.format() ?? t.mgrs
            let said = diagram.analysis.latLong.stringValue ?? ""
            latLong = said.isEmpty ? PlaceSearch.formatLatLong(t.lat, t.lon) : said
        }
        let feet = Self.text(diagram.analysis.gridElevation)
        elevation = feet.isEmpty ? "" : "\(feet)' MSL"
        landDir = Self.text(diagram.flightData["landing_hdg"])
        takeoffDir = Self.text(diagram.flightData["takeoff_hdg"])
        let drawn = diagram.graphics.goArounds.first?.objectValue?["direction"]?.stringValue?.uppercased()
        if let side = drawn, Self.sides.contains(where: { $0.value == side }) { goAround = side }
    }

    private static func text(_ value: JSONTree?) -> String {
        switch value {
        case .string(let s): s
        case .number(let n): JsNumber.toText(n.value)
        default: ""
        }
    }

    // MARK: NOTAMs

    /// Puts a NOTAM into the remarks, or takes it out of them.
    public mutating func toggle(notam: String) {
        if notams.contains(notam) {
            notams.removeAll { $0 == notam }
            for piece in ["\n\n\(notam)", notam] {
                if let range = remarks.range(of: piece) {
                    remarks.removeSubrange(range)
                    break
                }
            }
            remarks = remarks.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            notams.append(notam)
            remarks = remarks.isEmpty ? notam : "\(remarks)\n\n\(notam)"
        }
    }

    // MARK: What is sent and drawn

    /// The formation and the spacing as the card's one cell says them (the server's rule): `STAG RIGHT/TIGHT`.
    static func joined(_ words: [String], without: String) -> String {
        words.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0.lowercased() != without }.joined(separator: "/")
    }

    public var landing: String { Self.joined([landingFormation, spacing], without: "n/a") }
    public var takeoff: String { Self.joined([takeoffFormation, spacing], without: "n/a") }
    public var weapons: String { Self.joined([weaponsStatus, weaponsControl], without: "none") }

    /// The form as `POST /api/generate-excel` takes it, in the web's order.
    public var fields: [(String, String)] {
        [
            ("lz_label", label), ("lz_name", name), ("objective", objective), ("mgrs_grid", mgrs), ("lat_long", latLong),
            ("elevation", elevation), ("call_sign", callSign), ("freq", freq), ("ldg_formation", landingFormation),
            ("to_formation", takeoffFormation), ("land_dir", landDir), ("go_around", goAround), ("takeoff_dir", takeoffDir),
            ("weapons_control", weaponsControl), ("weapons_status", weaponsStatus), ("door", door), ("load", load), ("remarks", remarks),
            ("spacing", spacing),
        ]
    }

    /// `LZ_HAWK_Card.xlsx`: what a file of the card is called, nothing in it a file system would refuse.
    public func fileName(_ ending: String) -> String {
        let safe = (name.isEmpty ? "CARD" : name).map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        return "\(label)_\(String(safe).prefix(60))_\(ending)"
    }
}
