import CoreJS
import Foundation

/// A server's body that could not be read as the type it should be.
public struct BodyError: Error, Sendable, CustomStringConvertible {
    public let path: String
    public let problem: String
    public var description: String { "\(path): \(problem)" }
}

/// A body the server sends, read field by field out of the JSON tree, so a document inside it (an LZ's diagram, a route set) keeps
/// its key order, its numbers' text and its nulls (docs/IOS_PLAN.md §6), which `Codable` would lose.
///
/// Reading tolerates a field a newer server adds (an installed app must keep working); `strict` refuses one, which is how the tests
/// hold every type to the responses recorded from the real server (Android's `DtoFixtureTest`).
public protocol ServerBody: Sendable {
    init(fields: inout Fields) throws(BodyError)
}

extension ServerBody {
    public static func read(_ tree: JSONTree, strict: Bool = false, path: String = "$") throws(BodyError) -> Self {
        guard case .object(let object) = tree else { throw BodyError(path: path, problem: "not an object") }
        var fields = Fields(object, path: path, strict: strict)
        let value = try Self(fields: &fields)
        try fields.finish()
        return value
    }

    /// A list of these, as a body (`GET /api/lz`).
    public static func list(_ tree: JSONTree, strict: Bool = false, path: String = "$") throws(BodyError) -> [Self] {
        guard case .array(let array) = tree else { throw BodyError(path: path, problem: "not a list") }
        var out: [Self] = []
        for (i, element) in array.enumerated() { out.append(try read(element, strict: strict, path: "\(path)[\(i)]")) }
        return out
    }
}

/// The fields of one object, as they are read. Every key asked for is noted, so `finish` can refuse, when strict, a key nobody read.
/// A key whose value is null reads as absent for an optional field, as kotlinx reads it with `explicitNulls = false`.
public struct Fields {
    public let object: JSONObject
    let path: String
    let strict: Bool
    private var read: Set<UTF16Key> = []

    init(_ object: JSONObject, path: String, strict: Bool) {
        self.object = object
        self.path = path
        self.strict = strict
    }

    func fail(_ key: String, _ problem: String) -> BodyError { BodyError(path: path + "." + key, problem: problem) }

    private mutating func value(_ key: String) -> JSONTree? {
        read.insert(UTF16Key(key))
        guard let value = object[key], !value.isNull else { return nil }
        return value
    }

    public mutating func optionalString(_ key: String) throws(BodyError) -> String? {
        guard let value = value(key) else { return nil }
        guard case .string(let s) = value else { throw fail(key, "not text") }
        return s
    }

    public mutating func string(_ key: String) throws(BodyError) -> String {
        guard let s = try optionalString(key) else { throw fail(key, "missing") }
        return s
    }

    public mutating func optionalBool(_ key: String) throws(BodyError) -> Bool? {
        guard let value = value(key) else { return nil }
        guard case .bool(let b) = value else { throw fail(key, "not true or false") }
        return b
    }

    public mutating func bool(_ key: String) throws(BodyError) -> Bool {
        guard let b = try optionalBool(key) else { throw fail(key, "missing") }
        return b
    }

    public mutating func bool(_ key: String, default fallback: Bool) throws(BodyError) -> Bool { try optionalBool(key) ?? fallback }

    public mutating func optionalDouble(_ key: String) throws(BodyError) -> Double? {
        guard let value = value(key) else { return nil }
        guard case .number(let n) = value else { throw fail(key, "not a number") }
        return n.value
    }

    public mutating func double(_ key: String) throws(BodyError) -> Double {
        guard let d = try optionalDouble(key) else { throw fail(key, "missing") }
        return d
    }

    public mutating func optionalInt(_ key: String) throws(BodyError) -> Int? {
        guard let value = value(key) else { return nil }
        guard let n = Self.int(value) else { throw fail(key, "not a whole number") }
        return n
    }

    public mutating func int(_ key: String) throws(BodyError) -> Int {
        guard let n = try optionalInt(key) else { throw fail(key, "missing") }
        return n
    }

    /// A whole number, written as one: `3`, never `3.0` or `"3"`, as kotlinx reads an `Int`.
    static func int(_ value: JSONTree) -> Int? {
        guard case .number(let n) = value, n.text.allSatisfy({ $0 == "-" || Ascii.isDigit($0) }), let i = Int(n.text) else { return nil }
        return i
    }

    /// The value as it is, null included; nil only when the key is absent.
    public mutating func tree(_ key: String) -> JSONTree? {
        read.insert(UTF16Key(key))
        return object[key]
    }

    public mutating func optionalObject(_ key: String) throws(BodyError) -> JSONObject? {
        guard let value = value(key) else { return nil }
        guard case .object(let o) = value else { throw fail(key, "not an object") }
        return o
    }

    public mutating func object(_ key: String) throws(BodyError) -> JSONObject {
        guard let o = try optionalObject(key) else { throw fail(key, "missing") }
        return o
    }

    public mutating func optionalArray(_ key: String) throws(BodyError) -> JSONArray? {
        guard let value = value(key) else { return nil }
        guard case .array(let a) = value else { throw fail(key, "not a list") }
        return a
    }

    public mutating func array(_ key: String) throws(BodyError) -> JSONArray {
        guard let a = try optionalArray(key) else { throw fail(key, "missing") }
        return a
    }

    /// A nested body.
    public mutating func body<T: ServerBody>(_ key: String, _: T.Type = T.self) throws(BodyError) -> T {
        guard let b: T = try optionalBody(key) else { throw fail(key, "missing") }
        return b
    }

    public mutating func optionalBody<T: ServerBody>(_ key: String, _: T.Type = T.self) throws(BodyError) -> T? {
        guard let value = value(key) else { return nil }
        return try T.read(value, strict: strict, path: path + "." + key)
    }

    /// A list of nested bodies.
    public mutating func bodies<T: ServerBody>(_ key: String, _: T.Type = T.self) throws(BodyError) -> [T] {
        guard let value = value(key) else { throw fail(key, "missing") }
        return try T.list(value, strict: strict, path: path + "." + key)
    }

    public mutating func optionalInts(_ key: String) throws(BodyError) -> [Int]? {
        guard let array = try optionalArray(key) else { return nil }
        var out: [Int] = []
        for element in array {
            guard let n = Self.int(element) else { throw fail(key, "not a list of whole numbers") }
            out.append(n)
        }
        return out
    }

    public mutating func doubles(_ key: String) throws(BodyError) -> [Double] {
        var out: [Double] = []
        for element in try array(key) {
            guard case .number(let n) = element else { throw fail(key, "not a list of numbers") }
            out.append(n.value)
        }
        return out
    }

    public mutating func doubleLists(_ key: String) throws(BodyError) -> [[Double]] {
        var out: [[Double]] = []
        for element in try array(key) {
            guard case .array(let inner) = element else { throw fail(key, "not a list of lists") }
            var row: [Double] = []
            for value in inner {
                guard case .number(let n) = value else { throw fail(key, "not a list of numbers") }
                row.append(n.value)
            }
            out.append(row)
        }
        return out
    }

    /// An object of `true` and `false` by name (an account's features).
    public mutating func flags(_ key: String) throws(BodyError) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for entry in try object(key) {
            guard case .bool(let b) = entry.value else { throw fail(key + "." + entry.key, "not true or false") }
            out[entry.key] = b
        }
        return out
    }

    /// Refuses, when strict, a field nobody read: a type has fallen behind the server.
    func finish() throws(BodyError) {
        guard strict else { return }
        if let unread = object.keys.first(where: { !read.contains(UTF16Key($0)) }) {
            throw BodyError(path: path + "." + unread, problem: "sent by the server and not read")
        }
    }
}
