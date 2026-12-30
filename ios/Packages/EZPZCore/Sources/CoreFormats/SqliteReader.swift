import CoreJS
import Foundation

/// One value of a row, as SQLite keeps it: NULL, an integer, a real, text or a blob. (Android's reader hands back `Any?`: null, a
/// Long, a Double, a String or a ByteArray.) Text is compared by its UTF-16 units, as Kotlin and JavaScript compare it, never by
/// Swift's canonical equivalence.
public enum SqlValue: Hashable, Sendable, CustomStringConvertible {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob([UInt8])

    public var isNull: Bool { if case .null = self { true } else { false } }
    public var integerValue: Int64? { if case .integer(let i) = self { i } else { nil } }
    public var realValue: Double? { if case .real(let d) = self { d } else { nil } }
    public var textValue: String? { if case .text(let s) = self { s } else { nil } }
    public var blobValue: [UInt8]? { if case .blob(let b) = self { b } else { nil } }

    public static func == (a: SqlValue, b: SqlValue) -> Bool {
        switch (a, b) {
        case (.null, .null): true
        case (.integer(let x), .integer(let y)): x == y
        case (.real(let x), .real(let y)): x == y
        case (.text(let x), .text(let y)): x.utf16.elementsEqual(y.utf16)
        case (.blob(let x), .blob(let y)): x == y
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .null: hasher.combine(0)
        case .integer(let i): hasher.combine(i)
        case .real(let d): hasher.combine(d)
        case .text(let s): hasher.combine(UTF16Key(s))
        case .blob(let b): hasher.combine(b)
        }
    }

    public var description: String {
        switch self {
        case .null: "null"
        case .integer(let i): "\(i)"
        case .real(let d): "\(d) (real)"
        case .text(let s): "\"\(s)\""
        case .blob(let b): "a blob of \(b.count) bytes"
        }
    }
}

extension SqlValue: ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral {
    public init(integerLiteral value: Int64) { self = .integer(value) }
    public init(floatLiteral value: Double) { self = .real(value) }
    public init(stringLiteral value: String) { self = .text(value) }
}

/// One table: its column names, and every row as a list of values in column order.
public struct SqlTable: Sendable {
    public let columns: [String]
    public let rows: [[SqlValue]]
    private let index: [UTF16Key: Int]

    init(columns: [String], rows: [[SqlValue]]) {
        self.columns = columns
        self.rows = rows
        var index: [UTF16Key: Int] = [:]
        for (i, name) in columns.enumerated() where index[UTF16Key(name.lowercased())] == nil {
            index[UTF16Key(name.lowercased())] = i
        }
        self.index = index
    }

    /// The position of `name`, matched without regard to case as SQL does, or nil if the table has no such column.
    public func column(_ name: String) -> Int? { index[UTF16Key(name.lowercased())] }

    /// `name`'s value in `row`: NULL if it is NULL or the table has no such column.
    public func value(_ row: [SqlValue], _ name: String) -> SqlValue {
        guard let i = column(name), i < row.count else { return .null }
        return row[i]
    }
}

/// A read-only SQLite 3 reader: just enough to pull every row of a table out of a database file, which is what `.LPS` local points
/// and `.ths` threats need. Android's `SqliteReader`, a port of the web's `sqliteReader.js`, held to what SQLite itself reads out of
/// the same files (`contracts/fixtures/sqlite`).
///
/// It reads table b-trees (interior and leaf pages) and follows overflow pages. It leaves out writing, indexes, `WITHOUT ROWID`
/// tables, virtual tables and write-ahead-log sidecars: none of those carry what these files hold. Text is read in the database's own
/// encoding (UTF-8, or UTF-16 either way).
///
/// The file comes from whoever sent it, so nothing in it is trusted: every page number, cell offset and length is checked against the
/// file, a page may be reached only once (a b-tree that loops back on itself is refused rather than followed forever), and a damaged
/// file ends in a `FormatError` (Android's `SqliteException`), never an out-of-range trap or an endless walk. In Swift an index out of
/// range ends the app, where on the JVM it was an exception, so every read goes through a check.
///
/// The whole file is held in memory: the caller decides how large a file it will read.
public struct SqliteReader: Sendable {
    private enum Encoding { case utf8, utf16le, utf16be }

    private let data: [UInt8]
    private let pageSize: Int
    private let usableSize: Int
    private let pageCount: Int
    private let encoding: Encoding

    public init(_ data: Data) throws(FormatError) { try self.init(bytes: [UInt8](data)) }

    public init(bytes data: [UInt8]) throws(FormatError) {
        self.data = data
        guard data.count >= Self.headerSize, data.starts(with: Self.magic) else {
            throw FormatError("This file is not a SQLite database.")
        }
        let rawPageSize = Int(data[16]) << 8 | Int(data[17])
        let pageSize = rawPageSize == 1 ? 65536 : rawPageSize
        guard pageSize >= 512, pageSize <= 65536, pageSize & (pageSize - 1) == 0 else { throw Self.damaged("it has an invalid page size") }
        self.pageSize = pageSize
        usableSize = pageSize - Int(data[20])
        guard usableSize >= 480 else { throw Self.damaged("it reserves too much of each page") }
        // Only whole pages count: a page cut short by a truncated download is not there.
        pageCount = data.count / pageSize
        guard pageCount >= 1 else { throw Self.damaged("it is cut short") }
        switch Int(data[56]) << 24 | Int(data[57]) << 16 | Int(data[58]) << 8 | Int(data[59]) {
        case 0, 1: encoding = .utf8
        case 2: encoding = .utf16le
        case 3: encoding = .utf16be
        default: throw Self.damaged("it has an unknown text encoding")
        }
    }

    /// Every row of `tableName` (matched without regard to case), or nil if the database has no such table. A column that is an alias
    /// for the row id (`INTEGER PRIMARY KEY`) is stored as NULL in each row and is read back as the row id, as SQLite itself returns it.
    public func readTable(_ tableName: String) throws(FormatError) -> SqlTable? {
        guard let schema = try findTable(tableName) else { return nil }
        let definition = parseColumns(schema.sql)
        var rows: [[SqlValue]] = []
        try walk(schema.rootPage) { (rowId, values) throws(FormatError) in
            var row: [SqlValue] = []
            row.reserveCapacity(definition.names.count)
            for i in definition.names.indices {
                let value = i < values.count ? values[i] : .null
                row.append(value.isNull && i == definition.rowIdColumn ? .integer(rowId) : value)
            }
            rows.append(row)
        }
        return SqlTable(columns: definition.names, rows: rows)
    }

    /// Whether the database has a table called `tableName` (matched without regard to case); no row is read.
    public func hasTable(_ tableName: String) throws(FormatError) -> Bool { try findTable(tableName) != nil }

    // MARK: The schema

    private struct TableSchema {
        let rootPage: Int
        let sql: String
    }

    private func findTable(_ tableName: String) throws(FormatError) -> TableSchema? {
        var found: TableSchema?
        let wanted = UTF16Key(tableName.lowercased())
        let pageCount = pageCount
        try walk(1) { (_, values) throws(FormatError) in
            guard found == nil, values.count > 1, values[0] == .text("table"), case .text(let name) = values[1],
                UTF16Key(name.lowercased()) == wanted
            else { return }
            guard values.count > 3, case .integer(let rootPage) = values[3], rootPage >= 1, rootPage <= Int64(pageCount) else {
                throw Self.damaged("its table list points past the end of the file")
            }
            found = TableSchema(rootPage: Int(rootPage), sql: values.count > 4 ? values[4].textValue ?? "" : "")
        }
        return found
    }

    // MARK: Walking a table b-tree

    private typealias Visit = (_ rowId: Int64, _ values: [SqlValue]) throws(FormatError) -> Void

    private func walk(_ rootPage: Int, _ visit: Visit) throws(FormatError) {
        var seen = Set<Int>()
        try walkPage(rootPage, 0, &seen, visit)
    }

    private func walkPage(_ page: Int, _ depth: Int, _ seen: inout Set<Int>, _ visit: Visit) throws(FormatError) {
        if depth > Self.maxDepth { throw Self.damaged("a table is nested too deeply") }
        let start = try pageStart(page)
        if !seen.insert(page).inserted { throw Self.damaged("a table loops back on itself") }

        // Page 1 hosts the 100-byte file header before its b-tree content.
        let header = start + (page == 1 ? Self.headerSize : 0)
        try need(header, 12)
        let type = Int(data[header])
        let cellCount = try u16(header + 3)

        switch type {
        case Self.interiorTable:
            let pointers = header + 12
            try need(pointers, cellCount * 2)
            let lowest = pointers - start + cellCount * 2
            for i in 0..<cellCount {
                let cell = start + (try cellOffset(try u16(pointers + i * 2), lowest, minimum: 4))
                try walkPage(try u32Page(cell), depth + 1, &seen, visit)
            }
            try walkPage(try u32Page(header + 8), depth + 1, &seen, visit)
        case Self.leafTable:
            let pointers = header + 8
            try need(pointers, cellCount * 2)
            let lowest = pointers - start + cellCount * 2
            for i in 0..<cellCount {
                var at = start + (try cellOffset(try u16(pointers + i * 2), lowest, minimum: 2))
                let payloadSize = try varint(at)
                at += varintLength(at)
                let rowId = try varint(at)
                at += varintLength(at)
                if payloadSize < 0 || payloadSize > Int64(data.count) { throw Self.damaged("a row is larger than the file") }
                let size = Int(payloadSize)
                let payload = try readPayload(at, size, localPayloadSize(size), start + usableSize, &seen)
                try visit(rowId, try decodeRecord(payload))
            }
        default:
            throw Self.damaged("it has an unexpected page type (\(type)) where a table should be")
        }
    }

    /// Where a cell is on its page, checked: after the cell pointers (`lowest`) and with room for `minimum` bytes.
    private func cellOffset(_ offset: Int, _ lowest: Int, minimum: Int) throws(FormatError) -> Int {
        if offset < lowest || offset + minimum > usableSize { throw Self.damaged("a row sits outside its page") }
        return offset
    }

    /// How much of a table-leaf payload lives on the page itself, per the SQLite file format.
    private func localPayloadSize(_ payloadSize: Int) -> Int {
        let maxLocal = usableSize - 35
        if payloadSize <= maxLocal { return payloadSize }
        let minLocal = (usableSize - 12) * 32 / 255 - 23
        let k = minLocal + (payloadSize - minLocal) % (usableSize - 4)
        return k <= maxLocal ? k : minLocal
    }

    /// A row's whole payload, following its chain of overflow pages when it does not fit on the page.
    private func readPayload(
        _ at: Int, _ payloadSize: Int, _ localSize: Int, _ pageEnd: Int, _ seen: inout Set<Int>
    )
        throws(FormatError) -> [UInt8]
    {
        let onPage = localSize + (localSize < payloadSize ? 4 : 0)
        if at + onPage > pageEnd { throw Self.damaged("a row runs past the end of its page") }
        try need(at, onPage)
        var payload = [UInt8]()
        payload.reserveCapacity(payloadSize)
        payload.append(contentsOf: data[at..<(at + localSize)])
        if localSize >= payloadSize { return payload }

        var overflow = try u32(at + localSize)
        while payload.count < payloadSize {
            if overflow == 0 { throw Self.damaged("a long value ends before it should") }
            guard overflow >= 1, overflow <= pageCount else { throw Self.damaged("a long value points past the end of the file") }
            let page = overflow
            if !seen.insert(page).inserted { throw Self.damaged("a long value loops back on itself") }
            let off = try pageStart(page)
            let chunk = Swift.min(usableSize - 4, payloadSize - payload.count)
            try need(off, 4 + chunk)
            payload.append(contentsOf: data[(off + 4)..<(off + 4 + chunk)])
            overflow = try u32(off)
        }
        return payload
    }

    // MARK: A row

    private func decodeRecord(_ payload: [UInt8]) throws(FormatError) -> [SqlValue] {
        var cursor = Cursor(bytes: payload)
        let headerSize = try cursor.varint()
        if headerSize < 1 || headerSize > Int64(payload.count) { throw Self.damaged("a row's header does not fit in the row") }
        var types: [Int64] = []
        while cursor.position < headerSize { types.append(try cursor.varint()) }
        if cursor.position != Int(headerSize) { throw Self.damaged("a row's header is malformed") }

        var values: [SqlValue] = []
        values.reserveCapacity(types.count)
        var at = Int(headerSize)
        for type in types {
            if type == 10 || type == 11 || type < 0 { throw Self.damaged("a row has a value of an unsupported type (\(type))") }
            let length = serialLength(type)
            if length < 0 || at + length > payload.count { throw Self.damaged("a row's value runs past the end of the row") }
            switch type {
            case 0: values.append(.null)
            case 1...6: values.append(.integer(Self.signedBigEndian(payload, at, length)))
            case 7: values.append(.real(Double(bitPattern: UInt64(bitPattern: Self.signedBigEndian(payload, at, 8)))))
            case 8: values.append(.integer(0))
            case 9: values.append(.integer(1))
            default:
                if type % 2 == 0 {
                    values.append(.blob(Array(payload[at..<(at + length)])))
                } else {
                    values.append(.text(decodeText(payload[at..<(at + length)])))
                }
            }
            at += length
        }
        return values
    }

    private func serialLength(_ type: Int64) -> Int {
        switch type {
        case 0, 8, 9: return 0
        case 1...4: return Int(type)
        case 5: return 6
        case 6, 7: return 8
        case 10, 11: return -1
        default:
            let length = (type - 12) / 2
            return length >= 0 && length <= Int64(data.count) ? Int(length) : -1
        }
    }

    /// Text in the database's own encoding. Bytes that are not text in it read as U+FFFD, as Java's decoder reads them, and so does
    /// a last odd byte of UTF-16.
    private func decodeText(_ bytes: ArraySlice<UInt8>) -> String {
        switch encoding {
        case .utf8:
            return String(decoding: bytes, as: UTF8.self)
        case .utf16le, .utf16be:
            var units: [UInt16] = []
            units.reserveCapacity(bytes.count / 2)
            var i = bytes.startIndex
            while i + 1 < bytes.endIndex {
                let (a, b) = (UInt16(bytes[i]), UInt16(bytes[i + 1]))
                units.append(encoding == .utf16le ? b << 8 | a : a << 8 | b)
                i += 2
            }
            if bytes.count % 2 == 1 { units.append(0xFFFD) }
            return String(decoding: units, as: UTF16.self)
        }
    }

    private static func signedBigEndian(_ bytes: [UInt8], _ at: Int, _ length: Int) -> Int64 {
        var value: Int64 = bytes[at] >= 0x80 ? -1 : 0  // sign-extend, then build the two's-complement number
        for i in 0..<length { value = value << 8 | Int64(bytes[at + i]) }
        return value
    }

    // MARK: Bytes

    private struct Cursor {
        let bytes: [UInt8]
        var position = 0

        mutating func varint() throws(FormatError) -> Int64 {
            var value: Int64 = 0
            for _ in 0..<8 {
                guard position < bytes.count else { throw SqliteReader.damaged("a row ends in the middle of a number") }
                let byte = bytes[position]
                position += 1
                value = value << 7 | Int64(byte & 0x7F)
                if byte & 0x80 == 0 { return value }
            }
            guard position < bytes.count else { throw SqliteReader.damaged("a row ends in the middle of a number") }
            let last = bytes[position]
            position += 1
            return value << 8 | Int64(last)
        }
    }

    private func varint(_ at: Int) throws(FormatError) -> Int64 {
        try need(at, 1)
        var value: Int64 = 0
        for i in 0..<8 {
            try need(at + i, 1)
            let byte = data[at + i]
            value = value << 7 | Int64(byte & 0x7F)
            if byte & 0x80 == 0 { return value }
        }
        try need(at + 8, 1)
        return value << 8 | Int64(data[at + 8])
    }

    /// How many bytes the varint at `at` takes. Only called once `varint(at)` has checked those bytes are in the file.
    private func varintLength(_ at: Int) -> Int {
        for i in 0..<8 where data[at + i] & 0x80 == 0 { return i + 1 }
        return 9
    }

    private func pageStart(_ page: Int) throws(FormatError) -> Int {
        if page < 1 || page > pageCount { throw Self.damaged("a table points past the end of the file") }
        return (page - 1) * pageSize
    }

    private func u16(_ at: Int) throws(FormatError) -> Int {
        try need(at, 2)
        return Int(data[at]) << 8 | Int(data[at + 1])
    }

    private func u32(_ at: Int) throws(FormatError) -> Int {
        try need(at, 4)
        return Int(data[at]) << 24 | Int(data[at + 1]) << 16 | Int(data[at + 2]) << 8 | Int(data[at + 3])
    }

    private func u32Page(_ at: Int) throws(FormatError) -> Int {
        let page = try u32(at)
        if page < 1 || page > pageCount { throw Self.damaged("a table points past the end of the file") }
        return page
    }

    private func need(_ at: Int, _ length: Int) throws(FormatError) {
        if at < 0 || length < 0 || at + length > data.count { throw Self.damaged("it is cut short") }
    }

    fileprivate static func damaged(_ why: String) -> FormatError { FormatError("This SQLite file is damaged: \(why).") }

    static let magic: [UInt8] = Array("SQLite format 3\u{0}".utf8)
    private static let headerSize = 100
    private static let interiorTable = 5
    private static let leafTable = 13

    /// SQLite's own limit is 20 levels; a bit of room costs nothing.
    private static let maxDepth = 24
}

// MARK: - CREATE TABLE

struct ColumnDefinitions: Equatable {
    let names: [String]
    let rowIdColumn: Int
}

/// The column names of a `CREATE TABLE` statement, in order, and which one (if any) is an alias for the row id. Splits the
/// parenthesised body at depth-zero commas, skipping quoted names, string literals and comments, and leaves out table constraints.
///
/// Android reads the keywords with Kotlin regular expressions whose case folding is Unicode's (so `ſ` stood for `S` and the Kelvin
/// sign for `K`); here, as in SQLite and the web, keywords match ASCII letters in either case and nothing else.
func parseColumns(_ createSql: String) -> ColumnDefinitions {
    var names: [String] = []
    var declared: [[Unicode.Scalar]] = []
    var tablePrimaryKey: String?
    for part in splitBody(Array(createSql.unicodeScalars)) {
        let text = kotlinTrim(part)
        if text.isEmpty { continue }
        if SqlText.startsWithConstraint(text) {
            if let key = SqlText.tablePrimaryKey(text) { tablePrimaryKey = String(String.UnicodeScalarView(splitName(key).name)) }
            continue
        }
        let (name, rest) = splitName(text)
        names.append(String(String.UnicodeScalarView(name)))
        declared.append(rest)
    }
    var rowIdColumn = -1
    for (i, rest) in declared.enumerated() where rowIdColumn < 0 {
        let keyed = tablePrimaryKey.map { $0.lowercased().utf16.elementsEqual(names[i].lowercased().utf16) } ?? false
        if SqlText.isRowIdAlias(rest) || (keyed && SqlText.isIntegerType(rest)) { rowIdColumn = i }
    }
    return ColumnDefinitions(names: names, rowIdColumn: rowIdColumn)
}

/// The parts of the table's parenthesised body, split at commas that are not inside brackets, quotes or comments.
private func splitBody(_ sql: [Unicode.Scalar]) -> [[Unicode.Scalar]] {
    func startsWith(_ at: Int, _ text: String) -> Bool {
        let wanted = Array(text.unicodeScalars)
        return at + wanted.count <= sql.count && Array(sql[at..<(at + wanted.count)]) == wanted
    }
    var parts: [[Unicode.Scalar]] = []
    var current: [Unicode.Scalar] = []
    var depth = 0
    var i = 0
    var started = false
    while i < sql.count {
        let c = sql[i]
        if c == "-" && startsWith(i, "--") {
            i = sql[i...].firstIndex(of: "\n") ?? sql.count
            continue
        }
        if c == "/" && startsWith(i, "/*") {
            var end = sql.count
            var j = i + 2
            while j + 1 < sql.count {
                if sql[j] == "*" && sql[j + 1] == "/" {
                    end = j + 2
                    break
                }
                j += 1
            }
            i = end
            continue
        }
        if c == "'" || c == "\"" || c == "`" || c == "[" {
            let close: Unicode.Scalar = c == "[" ? "]" : c
            var j = i + 1
            while j < sql.count {
                if sql[j] == close {
                    // A doubled quote is a literal one.
                    if close != "]" && j + 1 < sql.count && sql[j + 1] == close {
                        j += 2
                        continue
                    }
                    break
                }
                j += 1
            }
            if started { current.append(contentsOf: sql[i..<Swift.min(j + 1, sql.count)]) }
            i = j + 1
            continue
        }
        if c == "(" {
            depth += 1
            if depth == 1 && !started {
                started = true
                i += 1
                continue
            }
        } else if c == ")" {
            depth -= 1
            if depth == 0 && started {
                parts.append(current)
                return parts
            }
        } else if c == "," && depth == 1 && started {
            parts.append(current)
            current = []
            i += 1
            continue
        }
        if started { current.append(c) }
        i += 1
    }
    return started ? parts + [current] : []
}

/// A column definition's name (unquoted) and the rest of it.
private func splitName(_ definition: [Unicode.Scalar]) -> (name: [Unicode.Scalar], rest: [Unicode.Scalar]) {
    let first = definition[0]
    if first == "\"" || first == "`" || first == "[" {
        let close: Unicode.Scalar = first == "[" ? "]" : first
        var name: [Unicode.Scalar] = []
        var j = 1
        while j < definition.count {
            if definition[j] == close {
                if close != "]" && j + 1 < definition.count && definition[j + 1] == close {
                    name.append(close)
                    j += 2
                    continue
                }
                break
            }
            name.append(definition[j])
            j += 1
        }
        return (name, Array(definition[Swift.min(j + 1, definition.count)...]))
    }
    let end = definition.firstIndex(where: isKotlinWhitespace) ?? definition.count
    return (Array(definition[..<end]), Array(definition[end...]))
}

/// Kotlin's `Char.isWhitespace()`, which `trim()` and the name's end go by: Java's white space (U+001C to U+001F among it) or a
/// Unicode space separator (the no-break spaces among them).
private func isKotlinWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x09...0x0D, 0x1C...0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: true
    default: false
    }
}

private func kotlinTrim(_ text: [Unicode.Scalar]) -> [Unicode.Scalar] {
    guard let first = text.firstIndex(where: { !isKotlinWhitespace($0) }) else { return [] }
    let last = text.lastIndex(where: { !isKotlinWhitespace($0) })!
    return Array(text[first...last])
}

/// The regular expressions Android reads a column definition with, as small matchers: `\s` is Java's ASCII white space, `\b` a
/// boundary between `[A-Za-z0-9_]` and anything else, and keywords match ASCII letters in either case.
private enum SqlText {
    static func isSpace(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x09...0x0D, 0x20: true
        default: false
        }
    }

    static func isWord(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: true
        default: false
        }
    }

    /// Whether `word` (upper-case ASCII) is at `at`, in either case.
    static func keyword(_ s: [Unicode.Scalar], _ at: Int, _ word: String) -> Bool {
        let letters = Array(word.unicodeScalars)
        guard at >= 0, at + letters.count <= s.count else { return false }
        for (i, letter) in letters.enumerated() {
            let c = s[at + i].value
            guard c == letter.value || (c >= 0x61 && c <= 0x7A && c - 0x20 == letter.value) else { return false }
        }
        return true
    }

    /// `\b` before `at`, where the character at `at` is a word character: nothing that is one before it.
    static func wordEndsAt(_ s: [Unicode.Scalar], _ at: Int) -> Bool { at >= s.count || !isWord(s[at]) }

    static func skipSpace(_ s: [Unicode.Scalar], _ from: Int) -> Int {
        var i = from
        while i < s.count, isSpace(s[i]) { i += 1 }
        return i
    }

    static func skipNonSpace(_ s: [Unicode.Scalar], _ from: Int) -> Int {
        var i = from
        while i < s.count, !isSpace(s[i]) { i += 1 }
        return i
    }

    /// `^(PRIMARY|FOREIGN|UNIQUE|CHECK|CONSTRAINT)\b`, case-insensitive.
    static func startsWithConstraint(_ s: [Unicode.Scalar]) -> Bool {
        ["PRIMARY", "FOREIGN", "UNIQUE", "CHECK", "CONSTRAINT"].contains { keyword(s, 0, $0) && wordEndsAt(s, $0.unicodeScalars.count) }
    }

    /// The column a table constraint makes the primary key, when it names one alone:
    /// `^(?:CONSTRAINT\s+\S+\s+)?PRIMARY\s+KEY\s*\(\s*(\S+?)\s*\)`, case-insensitive.
    static func tablePrimaryKey(_ s: [Unicode.Scalar]) -> [Unicode.Scalar]? {
        if keyword(s, 0, "CONSTRAINT") {
            let name = skipSpace(s, 10)
            let nameEnd = skipNonSpace(s, name)
            let key = skipSpace(s, nameEnd)
            if name > 10, nameEnd > name, key > nameEnd, let column = primaryKeyFrom(s, key) { return column }
        }
        return primaryKeyFrom(s, 0)
    }

    private static func primaryKeyFrom(_ s: [Unicode.Scalar], _ at: Int) -> [Unicode.Scalar]? {
        guard keyword(s, at, "PRIMARY") else { return nil }
        let key = skipSpace(s, at + 7)
        guard key > at + 7, keyword(s, key, "KEY") else { return nil }
        let open = skipSpace(s, key + 3)
        guard open < s.count, s[open] == "(" else { return nil }
        let start = skipSpace(s, open + 1)
        let end = skipNonSpace(s, start)
        guard end > start else { return nil }
        // The shortest run of non-space characters that a `)` follows: the first `)` inside the run, else the whole run when a `)`
        // follows it after white space.
        if let close = s[(start + 1)..<end].firstIndex(of: ")") { return Array(s[start..<close]) }
        let after = skipSpace(s, end)
        return after < s.count && s[after] == ")" ? Array(s[start..<end]) : nil
    }

    /// Where `^\s*INTEGER\b(?!\s*\()` ends, case-insensitive, or nil.
    private static func integerPrefix(_ s: [Unicode.Scalar]) -> Int? {
        let at = skipSpace(s, 0)
        guard keyword(s, at, "INTEGER"), wordEndsAt(s, at + 7) else { return nil }
        let next = skipSpace(s, at + 7)
        return next < s.count && s[next] == "(" ? nil : at + 7
    }

    static func isIntegerType(_ s: [Unicode.Scalar]) -> Bool { integerPrefix(s) != nil }

    /// `^\s*INTEGER\b(?!\s*\()[^,]*?\bPRIMARY\s+KEY\b(?!\s+DESC\b)`, case-insensitive.
    static func isRowIdAlias(_ s: [Unicode.Scalar]) -> Bool {
        guard var at = integerPrefix(s) else { return false }
        while true {
            if primaryKeyAt(s, at) { return true }
            if at >= s.count || s[at] == "," { return false }
            at += 1
        }
    }

    /// `\bPRIMARY\s+KEY\b(?!\s+DESC\b)` at `at`.
    private static func primaryKeyAt(_ s: [Unicode.Scalar], _ at: Int) -> Bool {
        guard (at == 0 || !isWord(s[at - 1])), keyword(s, at, "PRIMARY") else { return false }
        let key = skipSpace(s, at + 7)
        guard key > at + 7, keyword(s, key, "KEY"), wordEndsAt(s, key + 3) else { return false }
        let desc = skipSpace(s, key + 3)
        return !(desc > key + 3 && keyword(s, desc, "DESC") && wordEndsAt(s, desc + 4))
    }
}
