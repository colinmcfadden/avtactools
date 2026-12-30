import CoreJS

// What JavaScript does that only the pack ports ask (Android's core-missionpacks `Js`); the rest is CoreJS's.
extension Js {
    /// The fields `{...value}` makes: an object's own, a list's elements and a text's characters keyed by position, and nothing from
    /// null, a number or a boolean.
    static func spread(_ value: JSONTree?) -> JSONObject {
        if let object = value?.objectValue { return object }
        return JSONObject(keys(value).compactMap { key in prop(value, key).map { (key, $0) } })
    }

    /// The key a JavaScript `Map` files `id` under (SameValueZero): each value by value, 1 and 1.0 the same. An object or a list is a
    /// key by reference, which two versions of a document never share, so `unique` gives each one a key of its own.
    static func mapKey(_ id: JSONTree?, unique: () -> String) -> UTF16Key {
        switch id {
        case nil: UTF16Key("undefined")
        case .null?: UTF16Key("null")
        case .object?, .array?: UTF16Key("ref:" + unique())
        case .string(let text)?: UTF16Key("string:" + text)
        case .number(let number)?: UTF16Key("number:" + JsNumber.toText(number.value))
        case .bool(let value)?: UTF16Key("boolean:\(value)")
        }
    }

    /// Whether two texts are the same to JavaScript: by their UTF-16 units, never Swift's canonical equivalence.
    static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.utf16.elementsEqual(b.utf16)
    }

    /// `text || nil`: a text that is there and not empty.
    static func filled(_ text: String?) -> String? { text?.isEmpty == false ? text : nil }
}

extension JSONTree {
    /// Whether this is the same instance as `other` (an object or a list), or the same simple value: what no edit touched keeps its
    /// instance, so a caller tells cheaply what changed, whatever an item's size.
    public func isIdentical(to other: JSONTree?) -> Bool {
        switch (self, other) {
        case (.object(let a), .object(let b)?): a === b
        case (.array(let a), .array(let b)?): a === b
        case (.object, _), (.array, _), (_, .object?), (_, .array?), (_, nil): false
        case (_, let other?): self == other
        }
    }
}

extension JSONArray {
    func replacing(_ index: Int, with value: JSONTree) -> JSONArray {
        var all = elements
        all[index] = value
        return JSONArray(all)
    }
}

extension JSONObject {
    /// These fields with `patch` laid over them: a key already here keeps its place, a new one goes last, as a spread does.
    func merging(_ patch: JSONObject) -> JSONObject {
        JSONObject(entries.map { ($0.key, $0.value) } + patch.entries.map { ($0.key, $0.value) })
    }

    /// JavaScript's `key: value` in an object literal: a value that is undefined leaves the key out.
    func assigning(_ key: String, _ value: JSONTree?) -> JSONObject {
        if let value { setting(key, value) } else { removing(key) }
    }

    func filter(keys keep: (String) -> Bool) -> JSONObject {
        JSONObject(entries.filter { keep($0.key) }.map { ($0.key, $0.value) })
    }

    func text(_ key: String) -> String? { self[key]?.stringValue }
}
