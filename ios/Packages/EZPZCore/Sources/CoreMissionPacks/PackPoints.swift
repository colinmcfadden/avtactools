import CoreJS

/// A set of local points as a mission pack item: the pure part of the web's `usePackPoints.js`, held to
/// `contracts/fixtures/packs/shared.json` (`points`) and `describe.json` (`points`, `newPointSetOp`). Its data is the list of points
/// the library saves; its colour and whether it is shown are each person's own and never in the pack.
public enum PackPoints {
    /// Why a set with no points is refused: the pack's server would take it, but a library copy of it could never be saved.
    public static let emptyPointSet = "empty_point_set"

    /// Points ready to go in a pack: the same points in the same order, each with an id no other has. An id is kept if it is text or a
    /// finite number; anything else is `pt-<index>`. Ids are told apart with their type (7 and "7" are two), and one already taken has
    /// `-<index>` added until it is free. Points that are not a list are none.
    public static func pointsForPack(_ points: JSONTree?) -> JSONArray {
        var seen: Set<UTF16Key> = []
        return JSONArray(
            (points?.arrayValue ?? JSONArray()).enumerated().map { index, point in
                var id = Js.prop(point, "id").flatMap { Js.isId($0) ? $0 : nil } ?? .string("pt-\(index)")
                while let key = Js.idKey(id), seen.contains(key) { id = .string("\(Js.text(id))-\(index)") }
                if let key = Js.idKey(id) { seen.insert(key) }
                return .object(Js.spread(point).setting("id", id))
            })
    }

    /// The `item.create` that puts `points` in the pack as a new set, or nil when they come to none, before an id is taken.
    public static func newPointSetOp(name: String?, points: JSONTree?, actor: String?, newId: () -> String) -> JSONObject? {
        let list = pointsForPack(points)
        if list.isEmpty { return nil }
        return PackSentences.newItemOp(
            .pointset, item: PackSentences.packItemId(.pointset, newId()), name: name, count: 0, data: .array(list), actor: actor)
    }

    /// One sentence for the pack's history about a change to a point set: added, else removed, else the one point changed or how many.
    public static func describePointsChange(_ before: JSONTree?, _ after: JSONTree?, _ name: String?, _ actor: String?) -> String {
        let set = Js.filled(name) ?? "the points"
        var refs = 0
        // `new Map(list.map((p) => [p.id, p]))`: no filter, so every point without an id is one, under undefined.
        func byId(_ list: JSONTree?) -> (keys: [UTF16Key], values: [UTF16Key: JSONTree]) {
            var keys: [UTF16Key] = []
            var values: [UTF16Key: JSONTree] = [:]
            for point in list?.arrayValue ?? JSONArray() {
                let key = Js.mapKey(Js.prop(point, "id")) {
                    refs += 1
                    return String(refs)
                }
                if values.updateValue(point, forKey: key) == nil { keys.append(key) }
            }
            return (keys, values)
        }
        let was = byId(before)
        let now = byId(after)
        let added = now.keys.count { was.values[$0] == nil }
        let removed = was.keys.count { now.values[$0] == nil }
        let changed = now.keys.filter { was.values[$0] != nil && !PackDiff.sameData(was.values[$0], now.values[$0]) }
        func points(_ count: Int) -> String { count == 1 ? "point" : "points" }
        let what: String
        if added > 0 {
            what = "added \(added) \(points(added)) to \(set)"
        } else if removed > 0 {
            what = "removed \(removed) \(points(removed)) from \(set)"
        } else if changed.count == 1 {
            let named = Js.prop(now.values[changed[0]], "name")
            what = "changed \(Js.truthy(named) ? Js.text(named) : "a point") in \(set)"
        } else {
            what = changed.isEmpty ? "edited \(set)" : "changed \(changed.count) points in \(set)"
        }
        return Js.cut("\(PackSentences.who(actor)) \(what).", PackLz.maxSentence)
    }
}
