import CoreJS
import CoreModel
import Foundation

/// What a set of sketched routes is called before the person names it (Android's `RouteSetNames`): the web's own title, `SKETCHED
/// ROUTES`, then `SKETCHED ROUTES 2` and on. A set still called that offers *Save*, which names it; a named one, and an imported mission
/// (named for its file), says it is saved. In capitals, as the web writes them.
public enum RouteSetNames {
    static let base = "SKETCHED ROUTES"

    /// Whether `name` is still a made-up one.
    public static func isMadeUp(_ name: String) -> Bool {
        let n = Js.trim(name).uppercased()
        if n == base { return true }
        guard n.hasPrefix(base + " ") else { return false }
        let digits = n.dropFirst(base.count + 1)
        return !digits.isEmpty && digits.allSatisfy { ("0"..."9").contains($0) }
    }

    /// Why a made-up name cannot be what a set is saved or renamed as.
    public static let madeUpRefused = "Give it a name of its own: SKETCHED ROUTES is what a set is called until it is saved."

    /// The first of `SKETCHED ROUTES`, `SKETCHED ROUTES 2` … no set in `taken` is called.
    public static func next(_ taken: some Collection<String>) -> String {
        let used = Set(taken.map { Js.trim($0).lowercased() })
        if !used.contains(base.lowercased()) { return base }
        var n = 2
        while used.contains("\(base.lowercased()) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// `name` as a set is called: trimmed and in capitals.
    public static func clean(_ name: String) -> String { Js.trim(name).uppercased() }

    /// `name`, or the first free `NAME 2` … (the web's *Keep both*).
    public static func free(_ name: String, _ taken: some Collection<String>) -> String { LzNames.free(name, taken) }
}

/// What a point of a route is to a crew, as its bar's chips offer it (Android's `PointRole`): a checkpoint, the SP, the RP, the target,
/// or a point that only bends the line. The SP and the RP are both AMPS IP points, told apart by their names.
public enum PointRole: String, CaseIterable, Sendable {
    case checkpoint, sp, rp, target, shaping

    public var label: String {
        switch self {
        case .checkpoint: "Checkpoint"
        case .sp: "SP"
        case .rp: "RP"
        case .target: "TGT"
        case .shaping: "Shaping"
        }
    }

    public var meaning: String {
        switch self {
        case .checkpoint: "A turn point"
        case .sp: "Start point"
        case .rp: "Release point"
        case .target: "Target: the LZ or PZ"
        case .shaping: "Only bends the line"
        }
    }

    public var ptType: String? {
        switch self {
        case .checkpoint: "turn"
        case .sp, .rp: "ip"
        case .target: "target"
        case .shaping: nil
        }
    }

    public var standardName: String? {
        switch self {
        case .checkpoint: ".CP"
        case .sp: ".SP"
        case .rp: ".RP"
        case .target: ".TGT"
        case .shaping: nil
        }
    }
}

/// What a point is, and the name it has once made something else (Android's `PointRoles`).
public enum PointRoles {
    /// A shaping point, a target, a checkpoint (a turn point, or a type this version does not know), or an IP point that is the SP or
    /// the RP by its name. An IP point named neither is neither: nil.
    public static func roleOf(kind: String?, ptType: String?, name: String?) -> PointRole? {
        if kind != RoutePoint.kindAmps { return .shaping }
        if ptType == "target" { return .target }
        if ptType == "ip" {
            switch namedAs(name) {
            case "SP": return .sp
            case "RP": return .rp
            default: return nil
            }
        }
        return .checkpoint
    }

    /// The name a point called `name` has once it is made `role`. The SP and the RP take theirs; a checkpoint or the target keeps a name
    /// of the person's own and takes its own in place of none, or of one that only said what the point was (a checkpoint keeping a
    /// checkpoint's). A shaping point has none.
    public static func nameFor(_ role: PointRole, _ name: String?) -> String {
        guard let standard = role.standardName else { return "" }
        let own = name ?? ""
        let blank = Js.trim(own).isEmpty
        switch role {
        case .sp, .rp: return standard
        case .checkpoint: return blank || (saysWhatItIs(own) && !checkpointName(own)) ? standard : own
        default: return blank || saysWhatItIs(own) ? standard : own
        }
    }

    private static func namedAs(_ name: String?) -> String? {
        let b = bare(name)
        return ["SP", "RP"].first { tag in
            guard b.hasPrefix(tag) else { return false }
            let rest = b.dropFirst(tag.count)
            return rest.first.map { !$0.isLetter } ?? true
        }
    }

    private static let roleNames: Set<String> = ["SP", "RP", "TGT", "LZ", "PZ", "IP", "CP", "NEWPT"]

    private static func saysWhatItIs(_ name: String) -> Bool {
        roleNames.contains(bare(name)) || checkpointName(name) || namedAs(name) != nil
    }

    private static func checkpointName(_ name: String) -> Bool {
        let b = bare(name)
        return b.hasPrefix("CP") && b.dropFirst(2).allSatisfy { ("0"..."9").contains($0) }
    }

    private static func bare(_ name: String?) -> String {
        var s = Substring((name ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        if s.first == "." { s = s.dropFirst() }
        return String(s).uppercased()
    }
}
