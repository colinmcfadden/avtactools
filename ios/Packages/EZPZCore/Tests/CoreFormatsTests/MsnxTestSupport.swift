import CoreJS
import Foundation
import ZIPFoundation

@testable import CoreFormats

/// What the `.msnx` tests share: a package opened into its entries and made again, and two parsed parts compared.
enum MsnxTest {
    /// Every entry of a zip, folders included, in the order the archive lists them, as bytes.
    static func entries(_ bytes: Data) throws -> [(name: String, data: Data)] {
        let archive = try Archive(data: bytes, accessMode: .read)
        var out: [(name: String, data: Data)] = []
        for entry in archive {
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            out.append((entry.path, data))
        }
        return out
    }

    static func entry(_ entries: [(name: String, data: Data)], _ name: String) -> Data? { entries.first { $0.name == name }?.data }

    /// A zip of `parts`, in order, each deflated.
    static func zip(_ parts: [(name: String, data: Data)]) throws -> Data {
        let archive = try Archive(data: Data(), accessMode: .create)
        for (name, data) in parts {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) {
                (position: Int64, size: Int) in
                let start = Int(position)
                return data.subdata(in: start..<min(start + size, data.count))
            }
        }
        return archive.data!
    }

    /// A part parsed into the small DOM, as the writer parses one.
    static func parse(_ data: Data, _ label: String) throws -> XmlDocument { try MsnxXml.parse(utf8Text(data), label) }

    /// The first place two nodes differ, as a path, or nil when they are the same document content: names, namespaces, attributes (as a
    /// set: two serializers need not write them in one order), text, and children in order.
    static func difference(_ a: XmlNode, _ b: XmlNode, _ path: String) -> String? {
        if a.kind != b.kind { return "\(path): node kind \(a.kind) vs \(b.kind)" }
        if !a.name.utf16.elementsEqual(b.name.utf16) { return "\(path): \(a.name) vs \(b.name)" }
        if a.isElement {
            if a.namespaceURI != b.namespaceURI { return "\(path): namespace \(a.namespaceURI ?? "none") vs \(b.namespaceURI ?? "none")" }
            let attrsA = Dictionary(a.attributes.map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last })
            let attrsB = Dictionary(b.attributes.map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last })
            let differing = Set(attrsA.keys).union(attrsB.keys).filter {
                !(attrsA[$0] ?? "\u{0}").utf16.elementsEqual((attrsB[$0] ?? "\u{0}").utf16)
            }
            if !differing.isEmpty {
                return "\(path) attributes "
                    + differing.sorted().map { "\($0): \(attrsA[$0] ?? "none") vs \(attrsB[$0] ?? "none")" }.joined(separator: ", ")
            }
        } else if !a.value.utf16.elementsEqual(b.value.utf16) {
            return "\(path): text '\(a.value)' vs '\(b.value)'"
        }
        if a.children.count != b.children.count { return "\(path) (\(a.name)): \(a.children.count) children vs \(b.children.count)" }
        for i in a.children.indices {
            if let d = difference(a.children[i], b.children[i], "\(path)/\(a.name)[\(i)]") { return d }
        }
        return nil
    }

    /// The first part of `parts` whose document differs between the two packages, as a path, or nil.
    static func differingPart(_ expected: Data, _ actual: Data, _ parts: [String], _ label: String) throws -> String? {
        let web = try entries(expected)
        let ours = try entries(actual)
        for part in parts {
            let a = try parse(try need(entry(web, part), "the web's \(part)"), "the web's \(part)")
            let b = try parse(try need(entry(ours, part), "our \(part)"), "our \(part)")
            if let d = difference(a.root, b.root, "\(label) \(part)") { return d }
        }
        return nil
    }

    struct Missing: Error, CustomStringConvertible {
        let description: String
    }

    static func need<T>(_ value: T?, _ what: String) throws -> T {
        guard let value else { throw Missing(description: "\(what) is missing") }
        return value
    }

    /// A counter that hands out the ids the web's test stub does: `00000000-0000-4000-8000-000000000001`, then `…02`, from `start`.
    static func counter(from start: Int = 1) -> () -> String {
        var n = start - 1
        return {
            n += 1
            let digits = String(n)
            return "00000000-0000-4000-8000-" + String(repeating: "0", count: max(0, 12 - digits.count)) + digits
        }
    }
}
