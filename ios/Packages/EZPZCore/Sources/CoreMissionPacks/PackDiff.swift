import CoreJS

/// The data of a pack item would have to be replaced whole, which no operation does.
public struct PackDiffError: Error {}

/// What an editor's change to a pack item is sent as: the operations that turn the item's data as the pack has it into the data as the
/// editor has it, which `PackOps` then applies. The web's `packDiff.js`, held to every case of `contracts/fixtures/packs/diff.json`:
/// the same change becomes the same operations, in the same order. Small and addressed by id, so two people changing different things
/// never touch each other's work (docs/MISSION_PACKS.md §3):
///
///  - an object's changed fields go as one `patch` at that object, and a field that is itself an object, or a list of things with ids,
///    is followed into rather than replaced;
///  - in a list whose elements all have ids, an element that went is a `remove`, a new one an `insert` after its neighbour, a changed
///    one a patch at that element, and one that moved a `remove` and an `insert`;
///  - anything else that changed (a number, a boundary of [lat, lon] pairs) goes whole, as a field of its object's patch.
///
/// A missing field and a null one are the same here: no operation deletes a key, so a field that went is sent as null.
///
/// Not like the web, on purpose (diff.json marks these `webBug`): only an object's own fields are read, never one from JavaScript's
/// prototype, and `__proto__` is data like any other key.
public enum PackDiff {
    /// Whether `a` and `b` are equal as JSON, with a missing field and a null one the same. Numbers compare by value, text is never a
    /// number, key order does not matter and list order does.
    public static func sameData(_ a: JSONTree?, _ b: JSONTree?) -> Bool {
        let aNull = a?.isNull ?? true
        let bNull = b?.isNull ?? true
        if aNull || bNull { return aNull && bNull }
        switch (a, b) {
        case (.array(let x)?, .array(let y)?):
            return x === y || (x.count == y.count && zip(x, y).allSatisfy { sameData($0, $1) })
        case (.object(let x)?, .object(let y)?):
            if x === y { return true }
            return x.entries.allSatisfy { sameData($0.value, y[$0.key]) } && y.entries.allSatisfy { x.has($0.key) || $0.value.isNull }
        default: return Js.strictEquals(a, b)
        }
    }

    /// The operations (without `item` or `client_op_id`) that turn `before` into `after`. Throws if the item's data would have to be
    /// replaced whole: an object turned into something else, or a list with no ids.
    public static func diffData(_ before: JSONTree?, _ after: JSONTree?) throws(PackDiffError) -> [JSONObject] {
        var out: [JSONObject] = []
        try diffValue([], before, after, &out)
        return out
    }

    /// The same, as operations on pack item `item`, ready to be sent.
    public static func diffItem(_ item: String, _ before: JSONTree?, _ after: JSONTree?) throws(PackDiffError) -> [JSONObject] {
        try diffData(before, after).map { $0.setting("item", .string(item)) }
    }

    /// The positions in `values` of its longest run that only goes up: the elements of a list that kept their order. When several runs
    /// are as long, the one the web's `longestRising` picks, because which elements are said to have moved is in the operations.
    static func longestRising(_ values: [Int]) -> Set<Int> {
        var tails: [Int] = []
        var tailIndex: [Int] = []
        var previous = [Int](repeating: -1, count: values.count)
        for (i, value) in values.enumerated() {
            var lo = 0
            var hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if tails[mid] < value { lo = mid + 1 } else { hi = mid }
            }
            if lo == tails.count {
                tails.append(value)
                tailIndex.append(i)
            } else {
                tails[lo] = value
                tailIndex[lo] = i
            }
            previous[i] = lo > 0 ? tailIndex[lo - 1] : -1
        }
        var kept: Set<Int> = []
        var i = tailIndex.last ?? -1
        while i >= 0 {
            kept.insert(i)
            i = previous[i]
        }
        return kept
    }

    /// The ids' keys of a list whose elements are all objects with an id, no id twice: one whose elements can be addressed. An empty
    /// list is one. Nil for anything else.
    private static func idKeys(_ value: JSONTree?) -> [UTF16Key]? {
        guard let list = value?.arrayValue else { return nil }
        var keys: [UTF16Key] = []
        keys.reserveCapacity(list.count)
        for element in list {
            guard let id = element.objectValue?["id"], let key = Js.idKey(id) else { return nil }
            keys.append(key)
        }
        return Set(keys).count == keys.count ? keys : nil
    }

    // Only ever reached with two objects or two lists with ids, or at the top: anything else is sent whole in its object's patch.
    private static func diffValue(
        _ path: [JSONTree], _ before: JSONTree?, _ after: JSONTree?, _ out: inout [JSONObject]
    ) throws(PackDiffError) {
        if sameData(before, after) { return }
        if let before = before?.objectValue, let after = after?.objectValue {
            try diffObject(path, before, after, &out)
        } else if let was = idKeys(before), let now = idKeys(after), let before = before?.arrayValue, let after = after?.arrayValue {
            try diffList(path, before, was, after, now, &out)
        } else {
            throw PackDiffError()
        }
    }

    private static func diffObject(
        _ path: [JSONTree], _ before: JSONObject, _ after: JSONObject, _ out: inout [JSONObject]
    ) throws(PackDiffError) {
        var fields: [(String, JSONTree)] = []
        var deeper: [String] = []
        // The new version's keys, then those only the old one had, each in JavaScript's order: the order the operations come out in is
        // part of the contract.
        for key in after.keys + before.keys.filter({ !after.has($0) }) {
            let was = before[key]
            let now = after[key]
            if sameData(was, now) { continue }
            let objects = was?.objectValue != nil && now?.objectValue != nil
            // Keys that would reach a prototype are never followed into: a change under one goes whole. The web's, kept so both send
            // the same.
            if !PackOps.forbiddenKeys.contains(key), objects || (idKeys(was) != nil && idKeys(now) != nil) {
                deeper.append(key)
            } else {
                fields.append((key, now ?? .null))
            }
        }
        if !fields.isEmpty {
            out.append(JSONObject([("type", .string("patch")), ("path", .array(path)), ("value", .object(JSONObject(fields)))]))
        }
        for key in deeper { try diffValue(path + [.string(key)], before[key], after[key], &out) }
    }

    private static func diffList(
        _ path: [JSONTree], _ before: JSONArray, _ beforeKeys: [UTF16Key], _ after: JSONArray, _ afterKeys: [UTF16Key],
        _ out: inout [JSONObject]
    ) throws(PackDiffError) {
        let was = Dictionary(uniqueKeysWithValues: beforeKeys.enumerated().map { ($1, $0) })
        let now = Set(afterKeys)
        func segment(_ element: JSONTree) -> JSONTree { .object(["id": element["id"] ?? .null]) }

        // Those still there whose order did not change stay put; the rest of those still there moved.
        let stayed = afterKeys.filter { was[$0] != nil }
        let inOrder = longestRising(stayed.compactMap { was[$0] })
        let moved = Set(stayed.enumerated().filter { !inOrder.contains($0.offset) }.map(\.element))

        for (element, key) in zip(before, beforeKeys) where !now.contains(key) || moved.contains(key) {
            out.append(JSONObject([("type", .string("remove")), ("path", .array(path + [segment(element)]))]))
        }
        for (index, element) in after.enumerated() {
            let key = afterKeys[index]
            if let old = was[key], !moved.contains(key) {
                try diffValue(path + [segment(element)], before[old], element, &out)
            } else {
                let neighbour = index == 0 ? .null : after[index - 1]["id"] ?? .null
                out.append(JSONObject([("type", .string("insert")), ("path", .array(path)), ("after", neighbour), ("value", element)]))
            }
        }
    }
}
