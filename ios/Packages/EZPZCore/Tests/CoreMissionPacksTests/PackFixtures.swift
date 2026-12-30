import CoreJS
import CoreModel
import CoreTesting
import Testing

@testable import CoreMissionPacks

/// Strict comparison of JSON: null kept apart from absent, numbers by value, and (when asked) every object's keys in JavaScript's
/// order, since the order of an item's keys is the order a later diff of it lists its operations in.
enum StrictJSON {
    static func differences(_ expected: JSONTree?, _ actual: JSONTree?, order: Bool = true, path: String = "$") -> [String] {
        switch (expected, actual) {
        case (nil, nil), (.null?, .null?): return []
        case (.object(let e)?, .object(let a)?):
            var out: [String] = []
            for key in e.keys where !a.has(key) { out.append("\(path).\(key): missing") }
            for key in a.keys where !e.has(key) { out.append("\(path).\(key): not expected") }
            if order, out.isEmpty, e.keys != a.keys { out.append("\(path): keys \(a.keys), expected \(e.keys)") }
            for key in e.keys where a.has(key) { out += differences(e[key], a[key], order: order, path: "\(path).\(key)") }
            return out
        case (.array(let e)?, .array(let a)?):
            if e.count != a.count { return ["\(path): \(a.count) elements, expected \(e.count)"] }
            return e.indices.flatMap { differences(e[$0], a[$0], order: order, path: "\(path)[\($0)]") }
        case (.number(let e)?, .number(let a)?): return e.value == a.value ? [] : ["\(path): \(a.text), expected \(e.text)"]
        case (.string(let e)?, .string(let a)?): return e.utf16.elementsEqual(a.utf16) ? [] : ["\(path): \"\(a)\", expected \"\(e)\""]
        case (.bool(let e)?, .bool(let a)?): return e == a ? [] : ["\(path): \(a), expected \(e)"]
        default:
            return [
                "\(path): \(actual.map { String(describing: $0).prefix(120).description } ?? "nothing"), expected \(expected.map { String(describing: $0).prefix(120).description } ?? "nothing")"
            ]
        }
    }
}

func expectSame(
    _ expected: JSONTree?, _ actual: JSONTree?, _ what: String, order: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
) {
    let differences = StrictJSON.differences(expected, actual, order: order)
    #expect(differences.isEmpty, "\(what):\n\(differences.prefix(12).joined(separator: "\n"))", sourceLocation: sourceLocation)
}

/// What the tests of the pack fixtures share (Android's PackFixtures).
enum PackFixtures {
    static let pack = "6f1c2a9e-3b7d-4c55-9a10-2d8e5f7b4c31"

    static func cases(_ file: String, _ section: String = "cases") throws -> [JSONObject] {
        try Fixtures.load("packs/\(file).json")[section]?.arrayValue?.compactMap(\.objectValue) ?? []
    }

    static func name(_ value: JSONObject) -> String { value["name"]?.stringValue ?? "?" }
    static func webBug(_ value: JSONObject) -> Bool { value["webBug"]?.boolValue == true }

    static func item(_ json: JSONTree?) -> PackItemView {
        PackItemView(
            uuid: json?["uuid"]?.stringValue ?? "", kind: json?["kind"]?.stringValue ?? "", name: json?["name"]?.stringValue ?? "",
            data: json?["data"] ?? .null)
    }

    static func localId(_ item: PackItemView) -> String { PackRef.localId(pack, item.uuid) }

    /// An environment that never reads the clock and never makes an id: the shapes must not need either.
    static let env = DiagramNormalizer.Environment(
        now: { "2026-10-05T13:00:00.000Z" }, newId: { fatalError("a pack item's diagram is never given a random id") })

    static let lz = LzPackKind(env: env)

    /// Applies `ops` to item data as the server would, each one well formed and applied.
    static func applyAll(
        _ kind: String, _ data: JSONTree, _ ops: [JSONObject], sourceLocation: SourceLocation = #_sourceLocation
    ) -> JSONTree {
        var items: PackItems = ["it": PackItemState(kind: kind, name: "IT", data: data)]
        for (i, op) in ops.enumerated() {
            let result = PackOps.apply(items, .object(op.setting("item", .string("it"))))
            #expect(result.status == .applied, "op \(i) applies: \(result.reason ?? "")", sourceLocation: sourceLocation)
            items = result.items
        }
        return items["it"]?.data ?? .null
    }
}
