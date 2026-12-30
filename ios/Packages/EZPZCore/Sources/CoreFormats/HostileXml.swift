import CoreJS
import Foundation

/// Reading an XML file somebody sent (a GPX, a Garmin flight plan, a KML): the web's `utils/xmlFiles.js`. Such a file comes from
/// whoever sent it, so it is read as hostile input, as the mission reader reads an `.msnx`: nothing in these formats needs a document
/// type, and one is how an entity bomb gets in, so a document that declares one is refused by its **text** before `XMLParser` sees
/// anything (its entity settings are best effort, AGENTS.md §17).
///
/// iOS has no DOM (`XMLDocument` is the Mac's), so `XMLParser`'s events are made into a small tree of elements here: what the readers
/// ask of a DOM (an element's local name, its attributes, its child elements and its `textContent`) and no more.
enum HostileXml {
    static let notXml = "This file could not be read: it is not well-formed XML."
    static let declaresDtdWords = "This file declares a document type, which these files never need, so it was not read."

    /// Deeper than any real file nests. libxml2 refuses past 256 levels of its own accord; the cap here holds whatever the parser's
    /// settings, because a tree of elements is freed by recursion and one tens of thousands deep would end the app as it goes.
    static let maxDepth = 256

    /// The text of an XML file's bytes: UTF-16 by its byte order mark, else UTF-8, a UTF-8 mark dropped, as `TextDecoder` does
    /// (bytes that are not UTF-8 read as U+FFFD, never a refusal).
    static func decode(_ bytes: Data) -> String {
        let b = [UInt8](bytes)
        if b.count >= 2, b[0] == 0xFF, b[1] == 0xFE { return utf16(b.dropFirst(2), bigEndian: false) }
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF { return utf16(b.dropFirst(2), bigEndian: true) }
        let body = b.count >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF ? b.dropFirst(3) : b[...]
        return String(decoding: body, as: UTF8.self)
    }

    private static func utf16(_ bytes: ArraySlice<UInt8>, bigEndian: Bool) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var i = bytes.startIndex
        while i + 1 < bytes.endIndex {
            let first = UInt16(bytes[i])
            let second = UInt16(bytes[i + 1])
            units.append(bigEndian ? first << 8 | second : second << 8 | first)
            i += 2
        }
        // An odd byte at the end is half a character: TextDecoder writes U+FFFD for it.
        if i < bytes.endIndex { units.append(0xFFFD) }
        return String(decoding: units, as: UTF16.self)
    }

    /// Whether the text declares a document type or an entity. A description quoting `<!DOCTYPE` in a CDATA section does not.
    ///
    /// The web's one regular expression, walked in one pass whichever opens first: a comment, a CDATA section or a processing
    /// instruction is passed over whole, and anywhere else `<!` then JavaScript's white space then `DOCTYPE` or `ENTITY` (in any
    /// ASCII case: JavaScript's `/i` folds no other letter onto these) declares one. Stripping the comments and then the CDATA, or the
    /// other way, would let a file hide a real declaration between one that opens inside the other. An opener with no closer is no
    /// match, so the walk goes on inside it, as the expression's does.
    static func declaresDtd(_ text: String) -> Bool {
        let u = Array(text.utf16)
        var closers = Closers(u)
        var i = 0
        while i < u.count {
            guard u[i] == lt else {
                i += 1
                continue
            }
            if starts(u, i, "<!--"), let end = closers.next("-->", from: i + 4) {
                i = end
            } else if starts(u, i, "<![CDATA["), let end = closers.next("]]>", from: i + 9) {
                i = end
            } else if starts(u, i, "<?"), let end = closers.next("?>", from: i + 2) {
                i = end
            } else if declaration(u, i) {
                return true
            } else {
                i += 1
            }
        }
        return false
    }

    private static let lt = UInt16(UInt8(ascii: "<"))

    private static func starts(_ u: [UInt16], _ at: Int, _ prefix: String) -> Bool {
        let p = Array(prefix.utf16)
        guard at + p.count <= u.count else { return false }
        for k in 0..<p.count where u[at + k] != p[k] { return false }
        return true
    }

    private static func declaration(_ u: [UInt16], _ at: Int) -> Bool {
        guard at + 1 < u.count, u[at + 1] == UInt16(UInt8(ascii: "!")) else { return false }
        var j = at + 2
        while j < u.count, let scalar = Unicode.Scalar(u[j]), Js.isSpace(scalar) { j += 1 }
        return asciiWord(u, j, "DOCTYPE") || asciiWord(u, j, "ENTITY")
    }

    private static func asciiWord(_ u: [UInt16], _ at: Int, _ word: String) -> Bool {
        let w = Array(word.utf16)
        guard at + w.count <= u.count else { return false }
        for k in 0..<w.count {
            let c = u[at + k]
            let lower = c >= 0x41 && c <= 0x5A ? c + 0x20 : c
            if lower != (w[k] + 0x20) { return false }
        }
        return true
    }

    /// Where each closer next starts, remembered, so a file of many openers and no closer is read in one pass rather than searched
    /// to its end from each. The walk only goes forward, so a closer found at or after a later start is still the first after it, and
    /// none after an earlier start means none after a later one.
    private struct Closers {
        let u: [UInt16]
        var found: [String: Int?] = [:]

        init(_ u: [UInt16]) { self.u = u }

        /// The index just past the first `closer` at or after `from`, or nil if there is none.
        mutating func next(_ closer: String, from: Int) -> Int? {
            let c = Array(closer.utf16)
            if let known = found[closer] {
                guard let at = known else { return nil }
                if at >= from { return at + c.count }
            }
            var i = from
            while i + c.count <= u.count {
                if (0..<c.count).allSatisfy({ u[i + $0] == c[$0] }) {
                    found[closer] = .some(i)
                    return i + c.count
                }
                i += 1
            }
            found[closer] = .some(nil)
            return nil
        }
    }

    /// The document in `text`, or a refusal in words.
    static func parse(_ text: String) throws(FormatError) -> XmlElement {
        if declaresDtd(text) { throw FormatError(declaresDtdWords) }
        // The text is handed to the parser as UTF-8, so the declaration's own `encoding` (which names the bytes the file came in, now
        // read) must not make it read them as something else: as `DOMParser.parseFromString` does, the text is what counts.
        let builder = TreeBuilder()
        let parser = XMLParser(data: Data(withoutDeclaration(text).utf8))
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse(), !builder.failed, let root = builder.root else { throw FormatError(notXml) }
        return root
    }

    /// The text without a leading XML declaration (`<?xml version="1.0" encoding="…"?>`).
    private static func withoutDeclaration(_ text: String) -> Substring {
        var body = Substring(text)
        if body.unicodeScalars.first == "\u{FEFF}" { body = Substring(body.unicodeScalars.dropFirst()) }
        let scalars = body.unicodeScalars
        guard scalars.starts(with: "<?xml".unicodeScalars) else { return body }
        let after = scalars.dropFirst(5).first
        guard after == "?" || after.map({ $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }) == true else { return body }
        // The first `?>` ends it, as it ends any processing instruction.
        var previous: Unicode.Scalar?
        for index in scalars.indices {
            if previous == "?" && scalars[index] == ">" { return Substring(scalars[scalars.index(after: index)...]) }
            previous = scalars[index]
        }
        return body
    }

    /// `XMLParser`'s events as a tree. Names go by their local part (files in the wild use several namespaces for one format, or
    /// none), so the parser is not asked to resolve namespaces at all.
    private final class TreeBuilder: NSObject, XMLParserDelegate {
        let text = TextStore()
        var stack: [XmlElement] = []
        var root: XmlElement?
        var failed = false

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            guard stack.count < HostileXml.maxDepth else {
                failed = true
                parser.abortParsing()
                return
            }
            let element = XmlElement(qualifiedName: elementName, attributes: attributeDict, text: text)
            if let parent = stack.last { parent.children.append(element) } else if root == nil { root = element }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            stack.popLast()?.textEnd = text.pieces.count
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text.pieces.append(string) }

        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            text.pieces.append(String(decoding: block, as: UTF8.self))
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) { failed = true }
    }
}

/// The text of a document, in pieces in document order: an element's `textContent` is the run of pieces between its start and end.
final class TextStore {
    var pieces: [String] = []
}

/// One element of a parsed file: what the readers ask of a DOM element.
final class XmlElement {
    /// The name after any prefix (`localName`).
    let name: String
    /// By qualified name, as `getAttribute` looks them up.
    let attributes: [String: String]
    var children: [XmlElement] = []
    private let text: TextStore
    private let textStart: Int
    fileprivate(set) var textEnd: Int

    init(qualifiedName: String, attributes: [String: String], text: TextStore) {
        let scalars = qualifiedName.unicodeScalars
        if let colon = scalars.lastIndex(of: ":") {
            name = String(scalars[scalars.index(after: colon)...])
        } else {
            name = qualifiedName
        }
        self.attributes = attributes
        self.text = text
        textStart = text.pieces.count
        textEnd = text.pieces.count
    }

    /// Every piece of text inside the element, in order: comments and processing instructions are not text.
    var textContent: String { text.pieces[textStart..<max(textStart, textEnd)].joined() }

    func attribute(_ name: String) -> String? { attributes[name] }

    /// The child elements with any of `names`, in order.
    func children(_ names: String...) -> [XmlElement] { children.filter { named($0, names) } }

    /// The first child element with any of `names`.
    func child(_ names: String...) -> XmlElement? { children.first { named($0, names) } }

    /// The trimmed text of the first child with any of `names`, "" where it has none (`childText`).
    func childText(_ names: String...) -> String {
        guard let found = children.first(where: { named($0, names) }) else { return "" }
        return Js.trim(found.textContent)
    }

    /// Every element under this one with `name`, in document order (`getElementsByTagNameNS("*", name)`), walked without recursion.
    func descendants(_ name: String) -> [XmlElement] {
        var out: [XmlElement] = []
        var stack: [XmlElement] = children.reversed()
        while let next = stack.popLast() {
            if same(next.name, name) { out.append(next) }
            stack.append(contentsOf: next.children.reversed())
        }
        return out
    }
}

/// Names compared as JavaScript compares them, by UTF-16 units: Swift's `==` takes canonically equivalent text for the same.
func same(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }

private func named(_ element: XmlElement, _ names: [String]) -> Bool { names.contains { same(element.name, $0) } }

/// `childText` of an element that may not be there: "".
func childText(_ element: XmlElement?, _ names: String...) -> String {
    guard let element, let found = element.children.first(where: { named($0, names) }) else { return "" }
    return Js.trim(found.textContent)
}

/// A number written as a number (`strictNumber`). `Number("")` is 0 and `Number("0x10")` is 16, and a position made up of either
/// would be drawn somewhere nobody put it, so anything but `[+-]?(digits[.digits] | .digits)([eE][+-]?digits)?` is nil, and so is
/// one too large to be finite. ASCII digits only, as JavaScript's `\d` is.
func strictNumber(_ text: String?) -> Double? {
    let value = Js.trim(text ?? "")
    let u = Array(value.utf8)
    var i = 0
    func digits() -> Int {
        let start = i
        while i < u.count, u[i] >= 0x30, u[i] <= 0x39 { i += 1 }
        return i - start
    }
    if i < u.count, u[i] == 0x2B || u[i] == 0x2D { i += 1 }
    let whole = digits()
    if whole > 0 {
        if i < u.count, u[i] == 0x2E {
            i += 1
            _ = digits()
        }
    } else {
        guard i < u.count, u[i] == 0x2E else { return nil }
        i += 1
        guard digits() > 0 else { return nil }
    }
    if i < u.count, u[i] == 0x65 || u[i] == 0x45 {
        i += 1
        if i < u.count, u[i] == 0x2B || u[i] == 0x2D { i += 1 }
        guard digits() > 0 else { return nil }
    }
    guard i == u.count else { return nil }
    let number = JsNumber.parse(value)
    return number.isFinite ? number : nil
}

/// `(lat, lon)` from their text, or nil unless both are numbers in range (`readPosition`).
func readPosition(_ latText: String?, _ lonText: String?) -> LatLonPair? {
    guard let lat = strictNumber(latText), let lon = strictNumber(lonText), abs(lat) <= 90, abs(lon) <= 180 else { return nil }
    return LatLonPair(lat: lat, lon: lon)
}

struct LatLonPair {
    var lat: Double
    var lon: Double
}

/// A whole number as `toLocaleString("en-US")` writes it: `2,000`.
func withCommas(_ n: Int) -> String {
    let digits = String(n.magnitude)
    var out = ""
    for (index, digit) in digits.enumerated() {
        if index > 0 && (digits.count - index) % 3 == 0 { out.append(",") }
        out.append(digit)
    }
    return n < 0 ? "-" + out : out
}

/// `n one` or `n ones`, with the web's commas.
func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
    "\(withCommas(n)) \(n == 1 ? one : many ?? one + "s")"
}

/// JavaScript's `.slice(0, max)` of text, by UTF-16 units, except that a character outside the basic plane is never split
/// (`Js.cut`): a Swift String cannot hold the half a character the web would keep.
func slice(_ text: String, _ max: Int) -> String { Js.cut(text, max) }
