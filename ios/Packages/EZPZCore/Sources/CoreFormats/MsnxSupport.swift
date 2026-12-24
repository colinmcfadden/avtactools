import CoreJS
import Foundation
import ZIPFoundation

// What the `.msnx` family shares and Android had from the JVM: text compared as Kotlin compares it, a few small regular expressions
// spelt out over ASCII, searching a part's bytes, and the zip read with a bound and written in memory.

// MARK: Text

/// Two texts as Kotlin's `==` compares them, by their UTF-16 units: Swift's `==` takes canonically equivalent text as equal, and an
/// id or a name in a file is the characters it was written with. Two nils are equal, as Kotlin's nullable `==` has them.
func same(_ a: String?, _ b: String?) -> Bool {
    switch (a, b) {
    case (nil, nil): true
    case (let a?, let b?): a.utf16.elementsEqual(b.utf16)
    default: false
    }
}

/// `text.startsWith(prefix)`, by UTF-16 units (Swift's `hasPrefix` compares characters, so a combining mark after the prefix fails it).
func starts(_ text: String, _ prefix: String) -> Bool { text.utf16.starts(with: prefix.utf16) }

/// `text.removePrefix(prefix)`, by UTF-16 units.
func removingPrefix(_ text: String, _ prefix: String) -> String {
    guard starts(text, prefix) else { return text }
    return String(text.unicodeScalars.dropFirst(prefix.unicodeScalars.count))
}

// MARK: Bytes

/// Where `pattern` first occurs in `bytes[from..<to]`, or nil. The parts searched are tens of megabytes in a real mission, so this
/// is `memmem`, not a loop in Swift.
func indexOf(_ pattern: [UInt8], in bytes: [UInt8], from: Int = 0, to: Int? = nil) -> Int? {
    let end = min(to ?? bytes.count, bytes.count)
    guard from >= 0, !pattern.isEmpty, end - from >= pattern.count else { return nil }
    return bytes.withUnsafeBufferPointer { buffer -> Int? in
        pattern.withUnsafeBufferPointer { needle -> Int? in
            guard let base = buffer.baseAddress, let found = memmem(base + from, end - from, needle.baseAddress!, needle.count) else {
                return nil
            }
            return UnsafeRawPointer(found) - UnsafeRawPointer(base)
        }
    }
}

/// Whether `bytes` holds `pattern` anywhere, ASCII letters matched in either case. A part's markup is ASCII, so folding ASCII alone
/// is enough to find `<!doctype` written any way; and it is quick over a part of megabytes.
func containsIgnoringASCIICase(_ bytes: [UInt8], _ pattern: String) -> Bool {
    let needle = Array(pattern.utf8).map(asciiLower)
    guard !needle.isEmpty, bytes.count >= needle.count else { return false }
    let first = needle[0]
    var i = 0
    let last = bytes.count - needle.count
    while i <= last {
        if asciiLower(bytes[i]) == first {
            var j = 1
            while j < needle.count && asciiLower(bytes[i + j]) == needle[j] { j += 1 }
            if j == needle.count { return true }
        }
        i += 1
    }
    return false
}

@inline(__always) func asciiLower(_ b: UInt8) -> UInt8 { b >= 0x41 && b <= 0x5A ? b | 0x20 : b }

/// The bytes as text, as Java's `String(bytes, UTF_8)` reads them: a sequence that is not UTF-8 is a replacement character.
func utf8Text(_ bytes: some Collection<UInt8>) -> String { String(decoding: bytes, as: UTF8.self) }

// MARK: Small regular expressions

/// A regular expression of the few shapes the AMPS readers use, matched as Java matches it (leftmost, greedy, backtracking) over
/// Unicode scalars, with every class spelt out in ASCII: `[0-9]`, never `\d`, and a letter's two cases written as a class, never a
/// case-insensitive flag, which would fold `ſ` and the Kelvin sign to ASCII where the web's `/i` does not.
struct AsciiPattern: Sendable {
    enum Piece: Sendable {
        /// Between `min` and `max` characters of `set` (greedy), captured as `group` when it has one.
        case run(AsciiSet, min: Int, max: Int, group: Int?)
        /// One of the words, ASCII letters in either case, captured as `group` when it has one. Tried in order, as an alternation.
        case words([String], group: Int?)
    }

    let pieces: [Piece]
    let groups: Int

    init(_ pieces: Piece...) {
        self.pieces = pieces
        var count = 0
        for piece in pieces {
            switch piece {
            case .run(_, _, _, let g?), .words(_, let g?): count = Swift.max(count, g)
            default: break
            }
        }
        groups = count
    }

    /// The first match anywhere in `text` (`Regex.find`), as the text of each group; nil when there is none.
    func find(_ text: String) -> [String]? { match(Array(text.unicodeScalars), anchored: false, whole: false) }

    /// A match of the whole text (`Regex.matches`).
    func matchesWhole(_ text: String) -> Bool { match(Array(text.unicodeScalars), anchored: true, whole: true) != nil }

    /// A match at the start (`^…` with `containsMatchIn`).
    func matchesStart(_ text: String) -> Bool { match(Array(text.unicodeScalars), anchored: true, whole: false) != nil }

    private func match(_ s: [Unicode.Scalar], anchored: Bool, whole: Bool) -> [String]? {
        let starts = anchored ? 0...0 : 0...s.count
        for start in starts {
            var captures = [Range<Int>?](repeating: nil, count: groups + 1)
            if step(s, 0, start, whole, &captures) {
                return (1...Swift.max(groups, 1)).map { g in
                    guard g <= groups, let r = captures[g] else { return "" }
                    return String(String.UnicodeScalarView(s[r]))
                }
            }
        }
        return nil
    }

    private func step(_ s: [Unicode.Scalar], _ index: Int, _ at: Int, _ whole: Bool, _ captures: inout [Range<Int>?]) -> Bool {
        guard index < pieces.count else { return !whole || at == s.count }
        switch pieces[index] {
        case .run(let set, let min, let max, let group):
            var end = at
            while end < s.count, end - at < max, set.contains(s[end]) { end += 1 }
            while end - at >= min {
                if let group { captures[group] = at..<end }
                if step(s, index + 1, end, whole, &captures) { return true }
                end -= 1
            }
            return false
        case .words(let words, let group):
            for word in words {
                let w = Array(word.unicodeScalars)
                guard at + w.count <= s.count else { continue }
                let fits = w.indices.allSatisfy { i in
                    let a = s[at + i]
                    return a.isASCII && asciiLower(UInt8(a.value)) == asciiLower(UInt8(w[i].value))
                }
                if fits {
                    if let group { captures[group] = at..<(at + w.count) }
                    if step(s, index + 1, at + w.count, whole, &captures) { return true }
                }
            }
            return false
        }
    }
}

/// A set of ASCII characters, for the classes `AsciiPattern` spells out.
struct AsciiSet: Sendable {
    private let low: UInt64
    private let high: UInt64

    init(_ characters: String) {
        var low: UInt64 = 0
        var high: UInt64 = 0
        for scalar in characters.unicodeScalars {
            precondition(scalar.isASCII, "an AsciiSet holds ASCII only")
            if scalar.value < 64 { low |= 1 << UInt64(scalar.value) } else { high |= 1 << UInt64(scalar.value - 64) }
        }
        self.low = low
        self.high = high
    }

    func contains(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 64 { return low & (1 << UInt64(v)) != 0 }
        if v < 128 { return high & (1 << UInt64(v - 64)) != 0 }
        return false
    }

    static let digits = AsciiSet("0123456789")
    static let digitsAndDot = AsciiSet("0123456789.")
    /// Java's `\s`, which is ASCII: space, tab, line feed, vertical tab, form feed, carriage return.
    static let space = AsciiSet(" \t\n\u{0B}\u{0C}\r")
}

// MARK: The zip

/// A zip's entries by name, in the order the archive lists them, as bytes. Setting a name already there keeps its place and replaces
/// its bytes, as a LinkedHashMap does, so a part the writer changes is written back where it was.
struct ZipParts {
    private(set) var names: [String] = []
    private var bytes: [UTF16Key: Data] = [:]

    subscript(name: String) -> Data? {
        get { bytes[UTF16Key(name)] }
        set {
            let key = UTF16Key(name)
            if let newValue {
                if bytes.updateValue(newValue, forKey: key) == nil { names.append(name) }
            } else if bytes.removeValue(forKey: key) != nil {
                names.removeAll { UTF16Key($0) == key }
            }
        }
    }
}

enum MsnxZip {
    static let unreadable = "Couldn't open this file as a .msnx mission archive."

    /// The entries `wanted` names (every entry, when it is nil), each read up to `maxPartBytes`. A mission comes from anyone, so a part
    /// is counted as it inflates and refused once past the bound, never held whole first: an entry's stated size can lie.
    static func read(
        _ data: Data, maxPartBytes: Int, wanted: ((String) -> Bool)? = nil, skipDirectories: Bool
    ) throws(FormatError)
        -> ZipParts
    {
        let archive: Archive
        do {
            archive = try Archive(data: data, accessMode: .read)
        } catch {
            throw FormatError(unreadable)
        }
        var parts = ZipParts()
        var sawEntry = false
        let bound = max(maxPartBytes, 0)
        for entry in archive {
            sawEntry = true
            let name = entry.path
            let isDirectory = entry.type == .directory || name.hasSuffix("/")
            if isDirectory && skipDirectories { continue }
            if let wanted, !wanted(name) { continue }
            var out = Data()
            do {
                if entry.type == .directory {
                    parts[name] = out
                    continue
                }
                let checksum = try archive.extract(entry, skipCRC32: false) { chunk in
                    if out.count + chunk.count > bound {
                        throw FormatError(
                            "This mission file is too large to open (\(name) expands past \(maxPartBytes / (1024 * 1024)) MB).")
                    }
                    out.append(chunk)
                }
                // ZipInputStream refuses an entry whose bytes do not match its checksum; so does this.
                if checksum != entry.checksum { throw FormatError(unreadable) }
            } catch let error as FormatError {
                throw error
            } catch {
                throw FormatError(unreadable)
            }
            parts[name] = out
        }
        if !sawEntry { throw FormatError(unreadable) }
        return parts
    }

    /// The entries as a zip, in order, each deflated (a name ending in `/` is a folder, as `ZipEntry` takes one).
    static func write(_ parts: ZipParts) throws(FormatError) -> Data {
        do {
            let archive = try Archive(data: Data(), accessMode: .create)
            for name in parts.names {
                let data = parts[name] ?? Data()
                if name.hasSuffix("/") {
                    try archive.addEntry(with: name, type: .directory, uncompressedSize: Int64(0)) { (_: Int64, _: Int) in Data() }
                } else {
                    try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) {
                        position, size in
                        let start = Int(position)
                        return data.subdata(in: start..<min(start + size, data.count))
                    }
                }
            }
            guard let data = archive.data else { throw FormatError("The mission file could not be written.") }
            return data
        } catch let error as FormatError {
            throw error
        } catch {
            throw FormatError("The mission file could not be written.")
        }
    }
}
