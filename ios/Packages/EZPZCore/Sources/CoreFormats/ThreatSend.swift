import CoreJS
import CoreModel
import Foundation

/// What the server is asked for when threats are sent to ForeFlight, ATAK or Google Earth (`POST /api/threats-kmz`): the web's
/// `threatExport.js`, held to `contracts/fixtures/threats/send.json`. Every open set in one file, or the one chosen, each a folder of its
/// own; a set with no threats is left out; hidden threats go in too, since hiding one is how the map looks, not what the mission holds.
public enum ThreatSend {
    /// The most the server takes in one file.
    public static let maxThreats = 1_000

    public enum Format: String, Sendable, CaseIterable { case kmz, kml }

    public struct Group: Equatable, Sendable {
        public var name: String
        public var threats: [Threat]

        public init(name: String, threats: [Threat]) {
            self.name = name
            self.threats = threats
        }
    }

    public static func count(_ groups: [Group]) -> Int { groups.reduce(0) { $0 + $1.threats.count } }

    /// The request's body.
    public static func body(_ groups: [Group], fileName: String, format: Format) -> JSONTree {
        let sets = groups.filter { !$0.threats.isEmpty }.map { group in
            JSONTree.object(["name": .string(group.name), "threats": .array(group.threats.map { ModelJSON().encode($0) })])
        }
        return .object(["fileName": .string(fileName), "format": .string(format.rawValue), "sets": .array(sets)])
    }

    /// A file name from a set's name, or `threats`, that every system can keep, with the extension asked for. **Not like the web**: cut to
    /// 80 characters, where the web's cut can split an emoji in two.
    public static func fileName(_ base: String, _ ext: String) -> String {
        var stem = base
        for known in [".msnx", ".kmz", ".kml", ".ths"] where stem.lowercased().hasSuffix(known) {
            stem = String(stem.dropLast(known.count))
            break
        }
        var out = ""
        var unsafe = false
        for scalar in stem.unicodeScalars {
            if scalar.value < 0x20 || "\\/:*?\"<>|".unicodeScalars.contains(scalar) {
                if !unsafe { out += "_" }
                unsafe = true
            } else {
                out.unicodeScalars.append(scalar)
                unsafe = false
            }
        }
        let cut = String(Js.trim(out).prefix(80))
        return (cut.isEmpty ? "threats" : cut) + "." + ext
    }
}
