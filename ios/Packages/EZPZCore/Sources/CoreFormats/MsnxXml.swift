import CoreJS
import Foundation

// iOS has no DOM (`XMLDocument` is macOS only), so the `.msnx` parts are read by Foundation's `XMLParser` into the small DOM below:
// only what the reader, the writer and the mutator do to a part, with the semantics of the DOM the web's `parseMsnx.js` and
// `mutateMsnx.js` use (`children`, `getElementsByTagName`, `textContent`, `cloneNode(true)`, `insertBefore`), so the same steps give
// the same document.

/// A node of the small DOM: an element (its name as written, `msnx:point`; its namespace; its attributes in the order they were
/// written; its children), or a text, CDATA, comment or processing instruction.
final class XmlNode {
    enum Kind { case element, text, cdata, comment, instruction }

    let kind: Kind
    /// An element's name as written (`msnx:point`), or an instruction's target.
    var name: String
    /// The text of a text, CDATA or comment node, or an instruction's data.
    var value: String
    /// The namespace the element's prefix (or the default namespace) is bound to where it stands. Nil for one in none.
    var namespaceURI: String?
    /// In the order the file wrote them: `XMLParser` hands them over as a dictionary, so the order is read from the text
    /// (`StartTags`), and a document comes out as it went in.
    private(set) var attributes: [(name: String, value: String)] = []
    private(set) var children: [XmlNode] = []
    private(set) weak var parent: XmlNode?

    init(kind: Kind, name: String = "", value: String = "", namespaceURI: String? = nil) {
        self.kind = kind
        self.name = name
        self.value = value
        self.namespaceURI = namespaceURI
    }

    /// A new element (the DOM's `createElement`, or `createElementNS` with a namespace).
    static func element(_ name: String, namespace: String? = nil) -> XmlNode {
        XmlNode(kind: .element, name: name, namespaceURI: namespace)
    }

    static func text(_ value: String) -> XmlNode { XmlNode(kind: .text, value: value) }

    var isElement: Bool { kind == .element }

    // MARK: Attributes

    /// `getAttribute(name)`: the value, or empty text when there is none, as the DOM answers.
    func getAttribute(_ name: String) -> String { attribute(name) ?? "" }

    func attribute(_ name: String) -> String? { attributes.first { same($0.name, name) }?.value }

    /// `setAttribute` (and `setAttributeNS` by its qualified name): one already there keeps its place and takes the value.
    func setAttribute(_ name: String, _ value: String) {
        if let i = attributes.firstIndex(where: { same($0.name, name) }) {
            attributes[i].value = value
        } else {
            attributes.append((name, value))
        }
    }

    // MARK: The tree

    /// `appendChild`: a node that is somewhere else leaves there first.
    func append(_ child: XmlNode) {
        child.parent?.remove(child)
        child.parent = self
        children.append(child)
    }

    /// `removeChild`. A node that is not a child is left where it is.
    func remove(_ child: XmlNode) {
        guard let i = children.firstIndex(where: { $0 === child }) else { return }
        children.remove(at: i)
        child.parent = nil
    }

    /// `insertBefore(child, reference)`: before `reference`, or at the end when it is nil (the DOM's `insertBefore(x, nextSibling)` of
    /// the last child).
    func insert(_ child: XmlNode, before reference: XmlNode?) {
        guard let reference, let i = children.firstIndex(where: { $0 === reference }) else {
            append(child)
            return
        }
        child.parent?.remove(child)
        child.parent = self
        // The reference may have moved if the child was before it here.
        let at = children.firstIndex(where: { $0 === reference }) ?? i
        children.insert(child, at: at)
    }

    func removeAllChildren() {
        for child in children { child.parent = nil }
        children.removeAll()
    }

    var nextSibling: XmlNode? {
        guard let parent, let i = parent.children.firstIndex(where: { $0 === self }), i + 1 < parent.children.count else { return nil }
        return parent.children[i + 1]
    }

    /// `textContent`: an element's text and CDATA below it, joined; a text node's own text. Comments and instructions are not text.
    var textContent: String {
        switch kind {
        case .text, .cdata, .comment, .instruction: return value
        case .element:
            var out = ""
            collectText(into: &out)
            return out
        }
    }

    private func collectText(into out: inout String) {
        for child in children {
            switch child.kind {
            case .text, .cdata: out += child.value
            case .element: child.collectText(into: &out)
            case .comment, .instruction: break
            }
        }
    }

    /// `cloneNode(true)`: a copy of the whole subtree, standing nowhere.
    func clone() -> XmlNode {
        let copy = XmlNode(kind: kind, name: name, value: value, namespaceURI: namespaceURI)
        copy.attributes = attributes
        for child in children { copy.append(child.clone()) }
        return copy
    }
}

/// A parsed part: its root element. What came before or after the root (the declaration, a comment) is not kept, as the writer
/// never wrote it back.
final class XmlDocument {
    let root: XmlNode

    init(root: XmlNode) { self.root = root }
}

/// The few things the `.msnx` writer does to a parsed XML part, named as the web's `mutateMsnx.js` names them. They are not a
/// general XML toolkit: they do what the web's DOM calls do on the template, so the same steps give the same document.
enum MsnxXml {
    static let msnxNS = "http://www.xplan.com/MSNX/v1.0"
    static let bom = "\u{FEFF}"

    /// Parses one part. A DOCTYPE is refused by *text* before anything is built, as the reader does: an AMPS file can come from anyone,
    /// and an external entity could read a file off the device. (`XMLParser` resolves none unless asked; the text check is the one
    /// that must hold whatever the parser does.)
    static func parse(_ text: String, _ label: String) throws(FormatError) -> XmlDocument {
        var bytes = Array(text.utf8)
        // A byte order mark in front of the text is not part of the document.
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        if containsIgnoringASCIICase(bytes, "<!DOCTYPE") || containsIgnoringASCIICase(bytes, "<!ENTITY") {
            throw FormatError("\(label) has a DTD, which a mission file does not.")
        }
        guard let doc = build(bytes, resolveExternalEntities: false) else {
            throw FormatError("Failed to parse \(label) in the mission template.")
        }
        return doc
    }

    /// `bytes` read by `XMLParser` into the small DOM, or nil when it is not well-formed XML. `resolveExternalEntities` is the test
    /// seam for a parser with no hardening: the text check in front of this is what must hold either way.
    static func build(_ bytes: [UInt8], resolveExternalEntities: Bool) -> XmlDocument? {
        let parser = XMLParser(data: Data(bytes))
        // Names stay as written ("msnx:point"), which is how every lookup asks for them; namespaces are worked out here.
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = resolveExternalEntities
        let builder = Builder(bytes)
        parser.delegate = builder
        guard parser.parse(), builder.failed == false, let root = builder.root else { return nil }
        return XmlDocument(root: root)
    }

    /// Builds the tree as `XMLParser` reports it. Text in pieces is joined into one node, as a DOM parser coalesces it.
    private final class Builder: NSObject, XMLParserDelegate {
        var root: XmlNode?
        var failed = false
        private var stack: [XmlNode] = []
        private var scopes: [[String: String]] = [["xml": "http://www.w3.org/XML/1998/namespace"]]
        private var tags: StartTags

        init(_ bytes: [UInt8]) { tags = StartTags(bytes) }

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            let element = XmlNode.element(elementName)
            var remaining = attributes
            for name in tags.next() {
                if let value = remaining.removeValue(forKey: name) { element.setAttribute(name, value) }
            }
            // Never expected (the text was read in step with the parser), but an attribute is never dropped for it.
            for name in remaining.keys.sorted() { element.setAttribute(name, remaining[name]!) }

            var scope = scopes.last!
            for (name, value) in element.attributes {
                if name == "xmlns" {
                    scope[""] = value
                } else if starts(name, "xmlns:") {
                    scope[String(name.dropFirst(6))] = value
                }
            }
            scopes.append(scope)
            let prefix = elementName.firstIndex(of: ":").map { String(elementName[..<$0]) } ?? ""
            element.namespaceURI = scope[prefix].flatMap { $0.isEmpty ? nil : $0 }

            if let parent = stack.last { parent.append(element) } else if root == nil { root = element } else { failed = true }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
            scopes.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { addText(string) }

        func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) { addText(whitespaceString) }

        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            stack.last?.append(XmlNode(kind: .cdata, value: utf8Text(block)))
        }

        func parser(_ parser: XMLParser, foundComment comment: String) {
            stack.last?.append(XmlNode(kind: .comment, value: comment))
        }

        func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
            stack.last?.append(XmlNode(kind: .instruction, name: target, value: data ?? ""))
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) { failed = true }

        private func addText(_ text: String) {
            guard let parent = stack.last, !text.isEmpty else { return }
            if let last = parent.children.last, last.kind == .text {
                last.value += text
            } else {
                parent.append(.text(text))
            }
        }
    }

    // MARK: The DOM calls the web makes

    /// The element children, in order (the DOM's `children`).
    static func children(_ el: XmlNode) -> [XmlNode] { el.children.filter(\.isElement) }

    static func directChildren(_ el: XmlNode, _ tagName: String) -> [XmlNode] { children(el).filter { same($0.name, tagName) } }

    static func findDirectChild(_ el: XmlNode, _ tagName: String) -> XmlNode? {
        el.children.first { $0.isElement && same($0.name, tagName) }
    }

    static func requireChild(_ el: XmlNode, _ tagName: String) throws(FormatError) -> XmlNode {
        guard let child = findDirectChild(el, tagName) else {
            throw FormatError("The mission template has no <\(tagName)> where one is expected (in <\(el.name)>).")
        }
        return child
    }

    /// Every element below `el` with this name, in document order (`getElementsByTagName`), as a list that does not change when the
    /// tree does.
    static func descendants(_ el: XmlNode, _ tagName: String) -> [XmlNode] {
        var out: [XmlNode] = []
        func walk(_ node: XmlNode) {
            for child in node.children where child.isElement {
                if same(child.name, tagName) { out.append(child) }
                walk(child)
            }
        }
        walk(el)
        return out
    }

    /// A document's `getElementsByTagName`, which counts the root itself.
    static func elements(_ doc: XmlDocument, _ tagName: String) -> [XmlNode] {
        (same(doc.root.name, tagName) ? [doc.root] : []) + descendants(doc.root, tagName)
    }

    static func clearChildren(_ el: XmlNode) { el.removeAllChildren() }

    /// `textContent = text`: whatever was inside is gone, and an empty text leaves nothing at all.
    static func setText(_ el: XmlNode, _ text: String) {
        el.removeAllChildren()
        if !text.isEmpty { el.append(.text(text)) }
    }

    static func setDirectChildText(_ el: XmlNode, _ tagName: String, _ text: String) {
        if let child = findDirectChild(el, tagName) { setText(child, text) }
    }

    static func clone(_ el: XmlNode) -> XmlNode { el.clone() }

    /// The value of the first `item` below `el` whose key is `key`, or nil.
    static func getItemValue(_ el: XmlNode, _ key: String) -> String? {
        for item in descendants(el, "item") {
            if let keyEl = findDirectChild(item, "key"), same(keyEl.textContent, key) {
                return findDirectChild(item, "attribute").flatMap { findDirectChild($0, "value") }?.textContent
            }
        }
        return nil
    }

    /// Sets the first `item` below `el` with this key; an element with no such item is left alone.
    static func setItemValue(_ el: XmlNode, _ key: String, _ value: String) {
        for item in descendants(el, "item") {
            if let keyEl = findDirectChild(item, "key"), same(keyEl.textContent, key) {
                if let valueEl = findDirectChild(item, "attribute").flatMap({ findDirectChild($0, "value") }) { setText(valueEl, value) }
                return
            }
        }
    }

    static func findCoordinateValueEl(_ pointEl: XmlNode) -> XmlNode? {
        for item in descendants(pointEl, "item") {
            if let keyEl = findDirectChild(item, "key"), same(keyEl.textContent, "Coordinate") {
                return findDirectChild(item, "attribute").flatMap { findDirectChild($0, "value") }
            }
        }
        return nil
    }

    /// `34.5N/84.2W`: the positive numbers JavaScript writes, then the hemispheres (a zero is north and east).
    static func formatCoordinate(_ lat: Double, _ lon: Double) -> String {
        "\(JsNumber.toText(abs(lat)))\(lat >= 0 ? "N" : "S")/\(JsNumber.toText(abs(lon)))\(lon >= 0 ? "E" : "W")"
    }

    // MARK: Writing

    /// The document as UTF-8 with exactly one XML declaration, `decl`, and a byte order mark in front if asked (the mission's XML parts
    /// carry one, the GPX does not). Written by hand rather than by a library that would reorder the attributes or reflow the text:
    /// the document must come out as it went in, apart from what the writer changed.
    static func serialize(_ doc: XmlDocument, _ decl: String, bom: Bool) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(64 * 1024)
        if bom { out += [0xEF, 0xBB, 0xBF] }
        out += Array(decl.utf8)
        write(doc.root, &out)
        return Data(out)
    }

    private static func write(_ node: XmlNode, _ out: inout [UInt8]) {
        switch node.kind {
        case .element:
            out.append(0x3C)
            out += node.name.utf8
            for (name, value) in node.attributes {
                out.append(0x20)
                out += name.utf8
                out += [0x3D, 0x22]
                escapeAttribute(value, &out)
                out.append(0x22)
            }
            if node.children.isEmpty {
                out += [0x2F, 0x3E]
            } else {
                out.append(0x3E)
                for child in node.children { write(child, &out) }
                out += [0x3C, 0x2F]
                out += node.name.utf8
                out.append(0x3E)
            }
        case .text: escapeText(node.value, &out)
        case .cdata:
            out += Array("<![CDATA[".utf8)
            out += node.value.utf8
            out += Array("]]>".utf8)
        case .comment:
            out += Array("<!--".utf8)
            out += node.value.utf8
            out += Array("-->".utf8)
        case .instruction:
            out += Array("<?".utf8)
            out += node.name.utf8
            out.append(0x20)
            out += node.value.utf8
            out += Array("?>".utf8)
        }
    }

    private static func escapeText(_ text: String, _ out: inout [UInt8]) {
        for b in text.utf8 {
            switch b {
            case 0x26: out += Array("&amp;".utf8)
            case 0x3C: out += Array("&lt;".utf8)
            case 0x3E: out += Array("&gt;".utf8)
            case 0x0D: out += Array("&#13;".utf8)
            default: out.append(b)
            }
        }
    }

    private static func escapeAttribute(_ text: String, _ out: inout [UInt8]) {
        for b in text.utf8 {
            switch b {
            case 0x26: out += Array("&amp;".utf8)
            case 0x3C: out += Array("&lt;".utf8)
            case 0x3E: out += Array("&gt;".utf8)
            case 0x22: out += Array("&quot;".utf8)
            case 0x09: out += Array("&#9;".utf8)
            case 0x0A: out += Array("&#10;".utf8)
            case 0x0D: out += Array("&#13;".utf8)
            default: out.append(b)
            }
        }
    }
}

/// The names of each start tag's attributes, in the order the text writes them, read one tag at a time in step with `XMLParser`
/// (which reports every start tag in document order but hands its attributes over as a dictionary). It skips what is not a start
/// tag: comments, CDATA, instructions, a declaration, end tags. It trusts the text only as far as `XMLParser` does: a document that
/// is not well formed fails the parse, whatever this read.
struct StartTags {
    private let bytes: [UInt8]
    private var at = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func next() -> [String] {
        while let open = indexOf([0x3C], in: bytes, from: at) {
            let rest = open + 1
            if has("!--", at: rest) {
                at = skip(past: "-->", from: rest + 3)
            } else if has("![CDATA[", at: rest) {
                at = skip(past: "]]>", from: rest + 8)
            } else if has("?", at: rest) {
                at = skip(past: "?>", from: rest + 1)
            } else if has("!", at: rest) || has("/", at: rest) {
                at = skip(past: ">", from: rest)
            } else {
                return readTag(from: rest)
            }
        }
        at = bytes.count
        return []
    }

    private func has(_ text: String, at i: Int) -> Bool {
        let t = Array(text.utf8)
        return i + t.count <= bytes.count && Array(bytes[i..<(i + t.count)]) == t
    }

    private func skip(past text: String, from i: Int) -> Int {
        guard let found = indexOf(Array(text.utf8), in: bytes, from: min(i, bytes.count)) else { return bytes.count }
        return found + text.utf8.count
    }

    private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D }

    private mutating func readTag(from start: Int) -> [String] {
        var i = start
        // The element's name.
        while i < bytes.count, !Self.isSpace(bytes[i]), bytes[i] != 0x2F, bytes[i] != 0x3E { i += 1 }
        var names: [String] = []
        while i < bytes.count {
            while i < bytes.count, Self.isSpace(bytes[i]) { i += 1 }
            guard i < bytes.count else { break }
            if bytes[i] == 0x3E {
                i += 1
                break
            }
            if bytes[i] == 0x2F {
                i += 1
                continue
            }
            let nameStart = i
            while i < bytes.count, !Self.isSpace(bytes[i]), bytes[i] != 0x3D, bytes[i] != 0x3E, bytes[i] != 0x2F { i += 1 }
            names.append(utf8Text(bytes[nameStart..<i]))
            while i < bytes.count, Self.isSpace(bytes[i]) { i += 1 }
            guard i < bytes.count, bytes[i] == 0x3D else { continue }
            i += 1
            while i < bytes.count, Self.isSpace(bytes[i]) { i += 1 }
            guard i < bytes.count, bytes[i] == 0x22 || bytes[i] == 0x27 else { continue }
            let quote = bytes[i]
            i += 1
            while i < bytes.count, bytes[i] != quote { i += 1 }
            i += 1
        }
        at = min(i, bytes.count)
        return names
    }
}
