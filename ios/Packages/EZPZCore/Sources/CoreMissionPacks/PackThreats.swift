import CoreJS
import CoreModel

/// A set of threats as a mission pack item: the pure part of the web's `packThreats.js`, held to `contracts/fixtures/packs/threats.json`.
/// Everyone shares where a threat is and what it is. Whether it is shown, and its terrain mask, are each person's own, and are never
/// sent: a mask is hundreds of kilobytes of picture, and every operation stays in the pack's log for good. A mask that came with a copy
/// from the Library is drawn while it still fits.
public enum PackThreats {
    private static let own: Set<String> = ["visible", "mask", "maskLoading", "maskError"]
    private static let radarFields = ["type", "rangeNmi", "antennaHeightFt", "aglNotMsl", "showMask", "showRangeRings"]
    private static let bandFields = ["altFt", "color", "alpha", "colorIndex", "viewable"]

    /// A set as the web's `threatSetFromItem` reads one: each threat with this person's own fields beside it, what could not be read, and
    /// the document's own fields.
    public struct Read: Sendable {
        public var threats: [JSONObject]
        public var unreadable: [JSONTree]
        public var version: JSONTree
        public var extras: JSONObject
    }

    /// What everyone shares of one threat (anything that is not an object as it is).
    public static func sharedThreat(_ threat: JSONTree) -> JSONTree {
        threat.objectValue.map { .object($0.filter { !own.contains($0) }) } ?? threat
    }

    /// What everyone shares of a set's data: the data, with each of its threats' own fields left out.
    public static func sharedThreatData(_ data: JSONTree?) -> JSONTree? {
        guard let object = data?.objectValue, let threats = object["threats"]?.arrayValue else { return data }
        return .object(object.setting("threats", .array(threats.map(sharedThreat))))
    }

    private static func picked(_ value: JSONTree?, _ keys: [String]) -> [(String, JSONTree)] {
        keys.compactMap { key in Js.prop(value, key).map { (key, $0) } }
    }

    /// What a terrain mask depends on (the web's `maskSubject`): where the threat is and what its radars are, each field that is there.
    private static func subject(of threat: JSONTree?) -> JSONTree {
        func list(_ value: JSONTree?, _ key: String) -> JSONArray { Js.prop(value, key)?.arrayValue ?? JSONArray() }
        let radars = list(threat, "radars").map { radar -> JSONTree in
            let bands = list(radar, "bands").map { JSONTree.object(JSONObject(picked($0, bandFields))) }
            return .object(JSONObject(picked(radar, radarFields) + [("bands", .array(bands))]))
        }
        return .object(JSONObject(picked(threat, ["lat", "lon"]) + [("radars", .array(radars))]))
    }

    private static func fitting(_ mask: JSONTree?, _ threat: JSONTree) -> JSONTree? {
        guard let made = Js.prop(mask, "for"), Js.truthy(made), ThreatSets.sameValue(made, subject(of: threat)) else { return nil }
        return mask
    }

    /// Whether a threat can be read at all (the web's `readableThreat`): an object with a place and radars, each with its bands.
    private static func readable(_ threat: JSONTree) -> Bool {
        guard let object = threat.objectValue, Js.numberOf(object["lat"]) != nil, Js.numberOf(object["lon"]) != nil,
            let radars = object["radars"]?.arrayValue
        else { return false }
        return radars.allSatisfy { Js.truthy($0) && Js.prop($0, "bands")?.arrayValue != nil }
    }

    /// An item's data as this person's set. Each threat with an id of its own is read, with what `previous` (the set as it stood here)
    /// held for it: whether it was shown, a mask that still fits where the item has none that does, and a mask being worked out for the
    /// same place. A threat that cannot be read, or whose id another has, is kept to be written back rather than lost.
    public static func threatSetFromItem(_ data: JSONTree?, previous: JSONTree?) -> Read {
        let fields = data?.objectValue ?? JSONObject()
        var before: [UTF16Key: JSONTree] = [:]
        for threat in Js.prop(previous, "threats")?.arrayValue ?? JSONArray() {
            if let key = Js.prop(threat, "id").flatMap(Js.idKey) { before[key] = threat }
        }
        var seen: Set<UTF16Key> = []
        var read = Read(
            threats: [], unreadable: [],
            version: fields["version"].flatMap { $0.isNull ? nil : $0 } ?? .number(Double(ThreatSets.documentVersion)),
            extras: fields.filter { $0 != "threats" && $0 != "version" })
        for threat in fields["threats"]?.arrayValue ?? JSONArray() {
            let shared = sharedThreat(threat)
            guard readable(threat), let object = shared.objectValue, let key = object["id"].flatMap(Js.idKey), seen.insert(key).inserted
            else {
                read.unreadable.append(shared)
                continue
            }
            let had = before[key]
            let sameSubject = had != nil && ThreatSets.sameValue(subject(of: had), subject(of: shared))
            let visible = Js.prop(had, "visible").flatMap { $0.isNull ? nil : $0 } ?? .bool(true)
            let mask = fitting(Js.prop(threat, "mask"), shared) ?? fitting(Js.prop(had, "mask"), shared) ?? .null
            read.threats.append(
                object.setting("visible", visible).setting("mask", mask)
                    .setting("maskLoading", .bool(sameSubject && Js.truthy(Js.prop(had, "maskLoading"))))
                    .setting("maskError", (sameSubject ? Js.prop(had, "maskError") : nil) ?? .null))
        }
        return read
    }

    /// A set as its item's data: the threats as everyone shares them, then what could not be read.
    public static func threatSetDoc(_ set: Read) -> JSONObject {
        set.extras.setting("version", set.version)
            .setting("threats", .array(set.threats.map { sharedThreat(.object($0)) } + set.unreadable))
    }

    /// One sentence for the pack's history about a change: the first threat added, moved or changed, else the first removed.
    public static func describeThreatChange(_ before: JSONTree?, _ after: JSONTree?, _ name: String?, _ actor: String?) -> String {
        let set = Js.filled(name) ?? "the threats"
        func byId(_ value: JSONTree?) -> (keys: [UTF16Key], found: [UTF16Key: JSONTree]) {
            var keys: [UTF16Key] = []
            var found: [UTF16Key: JSONTree] = [:]
            for threat in Js.prop(value, "threats")?.arrayValue ?? JSONArray() {
                guard let key = threat.objectValue?["id"].flatMap(Js.idKey) else { continue }
                if found.updateValue(threat, forKey: key) == nil { keys.append(key) }
            }
            return (keys, found)
        }
        func called(_ threat: JSONTree?) -> String {
            let name = Js.prop(threat, "name")
            return Js.truthy(name) ? "the threat \(Js.text(name))" : "a threat"
        }
        func changed(
            _ was: (keys: [UTF16Key], found: [UTF16Key: JSONTree]), _ now: (keys: [UTF16Key], found: [UTF16Key: JSONTree])
        ) -> String? {
            for key in now.keys {
                let threat = now.found[key]
                guard let old = was.found[key] else { return "added \(called(threat)) to \(set)" }
                if ["lat", "lon"].contains(where: { !Js.strictEquals(Js.prop(old, $0), Js.prop(threat, $0)) }) {
                    return "moved \(called(threat))"
                }
                if !PackDiff.sameData(old, threat) { return "changed \(called(threat))" }
            }
            return was.keys.first { now.found[$0] == nil }.map { "removed \(called(was.found[$0])) from \(set)" }
        }
        let what = changed(byId(before), byId(after)) ?? "edited \(set)"
        return Js.cut("\(PackSentences.who(actor)) \(what).", PackLz.maxSentence)
    }

    /// The `item.create` that puts `threats` in the pack as a new set; `count` is how many sets the pack has.
    public static func newThreatSetOp(
        name: String?, threats: [JSONTree], actor: String?, count: Int, newId: () -> String
    ) -> JSONObject {
        let data = JSONObject([("version", .number(Double(ThreatSets.documentVersion))), ("threats", .array(threats.map(sharedThreat)))])
        return PackSentences.newItemOp(
            .threatset, item: PackSentences.packItemId(.threatset, newId()), name: name, count: count, data: .object(data), actor: actor)
    }
}
