import CoreJS
import CoreModel

/// An LZ/PZ diagram as a mission pack item: the web's `packLz.js`, held to `contracts/fixtures/packs/shared.json` and `describe.json`.
/// The item's data is the document the library saves, less what is each person's own:
///
///  - their view of it (base map, LZ outline, slope map), so one person switching to the sectional does not switch everyone;
///  - which of their own records it was, whether they have unsaved changes, and the times;
///  - the slope raster, which is redrawn from the boundary and never saved anywhere;
///  - its name, which is the item's own (`item.rename`).
public enum PackLz {
    public static let ownFields = ["id", "savedId", "dirty", "createdAt", "updatedAt", "view", "name"]

    /// The longest history sentence, in UTF-16 units as the web counts them.
    public static let maxSentence = 300

    private static let slopeRaster = "terrainData"

    // The names the web's normalizeLzDiagram reads, at each level an item's shape is built at. Each is either in the shape or left out of
    // it on purpose, so `carryUnknown` must never put one back: it would undo the reshape, or bring an old name back beside its new one.
    private static let analysisNames: Set<String> = [
        "customLZ", "detectedLZ", "terrainData", "results", "analysisResults", "gridElevation", "latLong",
    ]
    private static let graphicsNames: Set<String> = [
        "doghouses", "helicopters", "pzMarkers", "pzMarker", "sectorsOfFire", "goArounds", "goAround", "units", "measurements", "backstops",
        "exportBox",
    ]
    private static let topNames: Set<String> = analysisNames.union(graphicsNames).union([
        "schemaVersion", "status", "target", "targetLocation", "gridInput", "mapData", "flightData", "analysis", "graphics", "id",
        "savedId",
        "dirty", "createdAt", "updatedAt", "view", "name", "created_at", "updated_at", "mapStyle", "showLZOutline", "showHeatmap",
    ])
    private static let targetNames: Set<String> = ["lat", "lon", "mgrs", "latitude", "lng", "longitude"]

    /// The part of a diagram document a pack shares: the top-level own fields removed whatever their value, and the analysis's slope
    /// raster. No document is an empty one; one that is not an object is given back as it is.
    public static func sharedLzData(_ data: JSONTree?) -> JSONTree {
        guard let data, !data.isNull else { return .object(JSONObject()) }
        guard let object = data.objectValue else { return data }
        var shared = object.filter { !ownFields.contains($0) }
        if let analysis = shared["analysis"]?.objectValue, analysis.has(slopeRaster) {
            shared = shared.setting("analysis", .object(analysis.removing(slopeRaster)))
        }
        return .object(shared)
    }

    /// A diagram's data as its pack item has it: saved clean, without what is each person's own.
    public static func lzItemData(_ diagram: Diagram) -> JSONObject {
        sharedLzData(.object(DiagramJson.encode(DiagramNormalizer.serialize(diagram)))).objectValue ?? JSONObject()
    }

    /// The diagram an editor works on for `item`: its data read as the web reads a saved diagram, under the editor's id `localId` and
    /// the item's name, never saved as a record of anyone's own.
    public static func lzDiagramFromItem(_ localId: String, _ item: PackItemView, _ env: DiagramNormalizer.Environment) -> Diagram {
        let input = Js.spread(item.data).setting("id", .string(localId)).setting("name", .string(item.name)).setting("savedId", .null)
        return DiagramNormalizer.normalize(.object(input), options: DiagramNormalizer.Options(dirty: false), env: env)
    }

    /// `doc` (an item's shape) with the fields of `raw` (the item's data as the pack has it) that this version does not know put back:
    /// at the top, in the target, the analysis and the graphics object. **Not like the web**, which drops them (shared.json marks the
    /// case `webBug`): its first change to an item a newer version wrote would send null for each of them, for everyone in the pack.
    public static func carryUnknown(_ raw: JSONTree?, _ doc: JSONObject) -> JSONObject {
        guard let raw = raw?.objectValue else { return doc }
        var out = carried(raw, doc, topNames)
        for (level, names) in [("target", targetNames), ("analysis", analysisNames), ("graphics", graphicsNames)] {
            guard let from = raw[level]?.objectValue, let into = out[level]?.objectValue else { continue }
            let merged = carried(from, into, names)
            if merged !== into { out = out.setting(level, .object(merged)) }
        }
        return out
    }

    private static func carried(_ from: JSONObject, _ into: JSONObject, _ known: Set<String>) -> JSONObject {
        let unknown = from.filter { !known.contains($0) && $0 != slopeRaster && !into.has($0) }
        return unknown.isEmpty ? into : into.merging(unknown)
    }

    // MARK: - What a change was, in words, for the pack's history

    private static let collections: [(name: String, noun: @Sendable (JSONTree, Int) -> String)] = [
        ("helicopters", { _, index in "Chalk \(index + 1)" }),
        ("pzMarkers", { _, _ in "a PZ marker" }),
        (
            "sectorsOfFire",
            { element, index in
                let name = Js.prop(element, "name")
                return "sector \(Js.truthy(name) ? Js.text(name) : String(index + 1))"
            }
        ),
        ("goArounds", { _, _ in "a go-around" }),
        (
            "units",
            { element, _ in
                let designation = Js.prop(element, "uniqueDesignation")
                return Js.truthy(designation) ? "unit \(Js.text(designation))" : "a unit"
            }
        ),
        // By its label, else by what its box shows (id_val, "[RP1]", less its brackets).
        (
            "doghouses",
            { element, _ in
                let label = Js.prop(element, "label")
                if Js.truthy(label) { return "doghouse \(Js.text(label))" }
                var box = Js.prop(element, "id_val")?.stringValue ?? ""
                if box.hasPrefix("[") { box.removeFirst() }
                if box.hasSuffix("]") { box.removeLast() }
                return box.isEmpty ? "a doghouse" : "doghouse \(box)"
            }
        ),
        ("measurements", { _, _ in "a measurement" }),
        ("backstops", { _, _ in "a backstop" }),
    ]

    private static let positionKeys: Set<String> = [
        "lat", "lon", "lng", "position", "points", "center", "start", "end", "tip", "anchor",
    ]
    private static let turnKeys = ["heading", "rotation", "direction", "bearing"]

    /// Ids for the objects a JavaScript `Map` would file by reference, across one sentence.
    final class References {
        private var count = 0
        func next() -> String {
            count += 1
            return String(count)
        }
    }

    /// The elements of a list with an id, by it: an id twice keeps the place of the first and stands for the last.
    struct ById {
        var keys: [UTF16Key] = []
        var found: [UTF16Key: (element: JSONTree, index: Int)] = [:]

        init(_ list: JSONTree?, _ references: References) {
            let followed = (list?.arrayValue ?? JSONArray()).filter { Js.truthy($0) && Js.prop($0, "id") != nil }
            for (i, element) in followed.enumerated() {
                let key = Js.mapKey(Js.prop(element, "id"), unique: references.next)
                if found.updateValue((element, i), forKey: key) == nil { keys.append(key) }
            }
        }
    }

    /// The keys of either version whose values differ as JSON.
    static func changedKeys(_ before: JSONTree?, _ after: JSONTree?) -> [String] {
        var seen: Set<UTF16Key> = []
        return (Js.keys(before) + Js.keys(after)).filter { key in
            seen.insert(UTF16Key(key)).inserted && !PackDiff.sameData(Js.prop(before, key), Js.prop(after, key))
        }
    }

    private static func graphicPhrases(_ before: JSONTree?, _ after: JSONTree?, _ lz: String) -> [String] {
        let references = References()
        var phrases: [String] = []
        for collection in collections {
            let was = ById(Js.prop(Js.prop(before, "graphics"), collection.name), references)
            let now = ById(Js.prop(Js.prop(after, "graphics"), collection.name), references)
            for key in now.keys {
                guard let entry = now.found[key] else { continue }
                let what = collection.noun(entry.element, entry.index)
                guard let old = was.found[key] else {
                    phrases.append("added \(what) to \(lz)")
                    continue
                }
                let keys = changedKeys(old.element, entry.element)
                if keys.isEmpty { continue }
                if keys.contains(where: positionKeys.contains) {
                    phrases.append("moved \(what) on \(lz)")
                } else if keys.contains(where: turnKeys.contains) {
                    phrases.append("turned \(what)\(turnedTo(entry.element, isDoghouse: collection.name == "doghouses")) on \(lz)")
                } else {
                    phrases.append("changed \(what) on \(lz)")
                }
            }
            for key in was.keys where now.found[key] == nil {
                if let entry = was.found[key] { phrases.append("removed \(collection.noun(entry.element, entry.index)) from \(lz)") }
            }
        }
        return phrases
    }

    // A doghouse keeps its heading as the text its box shows ("105°"), and is said to be turned to it as the box shows it.
    private static func turnedTo(_ element: JSONTree, isDoghouse: Bool) -> String {
        if isDoghouse, let shown = Js.filled(Js.prop(element, "heading")?.stringValue) {
            return " to \(shown.hasSuffix("°") ? shown : shown + "°")"
        }
        for key in turnKeys {
            let value = Js.prop(element, key)
            if value?.isNull == true || value?.stringValue?.isEmpty == true { continue }
            let number = Js.toNumber(value)
            if number.isFinite { return " to \(JsNumber.toText(Js.round(number)))°" }
        }
        return ""
    }

    private static func flightPhrase(_ before: JSONTree?, _ after: JSONTree?, _ lz: String) -> String? {
        let now = Js.prop(after, "flightData")
        let keys = changedKeys(Js.prop(before, "flightData"), now)
        if keys.isEmpty { return nil }
        for (key, words) in [("landing_hdg", "the landing heading"), ("takeoff_hdg", "the takeoff heading")] {
            let value = Js.prop(now, key)
            if keys.contains(key), Js.truthy(value) { return "changed \(words) to \(Js.text(value)) on \(lz)" }
        }
        return "changed the flight data on \(lz)"
    }

    /// One sentence for the pack's history about a change to an LZ item ("Sam B. moved Chalk 2 on LZ IBIS."), held to describe.json's
    /// `lz` cases: the most telling change is named. Cut to 300 UTF-16 units, never through a character.
    public static func describeLzChange(_ before: JSONTree?, _ after: JSONTree?, _ name: String?, _ actor: String?) -> String {
        let lz = Js.filled(name) ?? "the LZ/PZ"
        func differs(_ level: String, _ key: String) -> Bool {
            !PackDiff.sameData(Js.prop(Js.prop(before, level), key), Js.prop(Js.prop(after, level), key))
        }
        let what: String
        if Js.prop(before, "status")?.stringValue != "analyzed", Js.prop(after, "status")?.stringValue == "analyzed" {
            what = "analyzed \(lz)"
        } else if !PackDiff.sameData(Js.prop(before, "target"), Js.prop(after, "target")) {
            what = Js.truthy(Js.prop(after, "target")) ? "moved the target of \(lz)" : "cleared the target of \(lz)"
        } else if differs("analysis", "customLZ") {
            what = "drew the boundary of \(lz)"
        } else if differs("analysis", "detectedLZ") {
            what = "changed the boundary of \(lz)"
        } else if let phrase = graphicPhrases(before, after, lz).first ?? flightPhrase(before, after, lz) {
            what = phrase
        } else {
            what = differs("graphics", "exportBox") ? "set the LZ card area on \(lz)" : "edited \(lz)"
        }
        return Js.cut("\(PackSentences.who(actor)) \(what).", maxSentence)
    }
}
