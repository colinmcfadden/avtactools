import CoreJS
import Foundation

@testable import CoreFormats

/// Builds tiny SQLite databases in memory, for tests that need a value or a fault no real file has: a threat with no position, a row
/// whose header lies about its size. Each table must fit on one page, and a table with `rawCells` carries exactly the cell bytes it is
/// given, however wrong they are. Android's MiniSqlite.
///
/// It is test support and is itself only as good as its output, which is why the real files in `contracts/fixtures/sqlite` (written
/// by SQLite) are what the reader is held to. Its output is read back by the reader and by SQLite itself (`MiniSqliteTests`).
enum MiniSqlite {
    struct Table {
        var name: String
        var sql: String
        var rows: [[SqlValue]] = []
        /// Row ids for `rows`; 1, 2, 3 … if left out.
        var rowIds: [Int64]?
        /// Whole cells, written as they are. Takes the place of `rows`.
        var rawCells: [[UInt8]]?
        /// What the table list says the root page is, if it should say something untrue.
        var rootPageOverride: Int64?

        init(
            _ name: String, _ sql: String, rows: [[SqlValue]] = [], rowIds: [Int64]? = nil, rawCells: [[UInt8]]? = nil,
            rootPageOverride: Int64? = nil
        ) {
            self.name = name
            self.sql = sql
            self.rows = rows
            self.rowIds = rowIds
            self.rawCells = rawCells
            self.rootPageOverride = rootPageOverride
        }
    }

    static let utf8 = 1
    static let utf16le = 2
    static let utf16be = 3

    static func build(_ tables: Table..., pageSize: Int = 4096, encoding: Int = utf8) -> [UInt8] {
        build(tables, pageSize: pageSize, encoding: encoding)
    }

    static func build(_ tables: [Table], pageSize: Int = 4096, encoding: Int = utf8) -> [UInt8] {
        let master = tables.enumerated().map { i, t in
            let root = t.rootPageOverride ?? Int64(i + 2)
            return cell(Int64(i + 1), record([.text("table"), .text(t.name), .text(t.name), .integer(root), .text(t.sql)], encoding))
        }
        var pages = [leafPage(master, pageSize, headerOffset: 100)]
        for t in tables {
            let cells =
                t.rawCells ?? t.rows.enumerated().map { i, row in cell(t.rowIds?[i] ?? Int64(i + 1), record(row, encoding)) }
            pages.append(leafPage(cells, pageSize, headerOffset: 0))
        }
        var file = pages.flatMap { $0 }
        header(&file, pageSize, pages.count, encoding)
        return file
    }

    /// A table cell: payload size, row id, then the record.
    static func cell(_ rowId: Int64, _ record: [UInt8]) -> [UInt8] { varint(Int64(record.count)) + varint(rowId) + record }

    /// A record: a header of serial types, then the values.
    static func record(_ values: [SqlValue], _ encoding: Int = utf8) -> [UInt8] {
        var types: [UInt8] = []
        var body: [UInt8] = []
        for value in values {
            switch value {
            case .null:
                types += varint(0)
            case .integer(let i):
                integer(i, &types, &body)
            case .real(let d):
                types += varint(7)
                body += bigEndian(d.bitPattern, 8)
            case .text(let s):
                let bytes = text(s, encoding)
                types += varint(13 + 2 * Int64(bytes.count))
                body += bytes
            case .blob(let b):
                types += varint(12 + 2 * Int64(b.count))
                body += b
            }
        }
        return varint(Int64(types.count) + 1) + types + body
    }

    private static func text(_ s: String, _ encoding: Int) -> [UInt8] {
        switch encoding {
        case utf16le: s.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        case utf16be: s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        default: Array(s.utf8)
        }
    }

    private static func bigEndian(_ value: UInt64, _ width: Int) -> [UInt8] {
        (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64(width - 1 - $0))) }
    }

    private static func integer(_ value: Int64, _ types: inout [UInt8], _ body: inout [UInt8]) {
        let (type, width): (Int64, Int) =
            switch value {
            case 0: (8, 0)
            case 1: (9, 0)
            case -128...127: (1, 1)
            case -32768...32767: (2, 2)
            case -8_388_608...8_388_607: (3, 3)
            case -2_147_483_648...2_147_483_647: (4, 4)
            case -140_737_488_355_328...140_737_488_355_327: (5, 6)
            default: (6, 8)
            }
        types += varint(type)
        body += bigEndian(UInt64(bitPattern: value), width)
    }

    /// SQLite's variable-length integer: 7 bits per byte, high bit set on all but the last, and a full 9th byte.
    static func varint(_ value: Int64) -> [UInt8] {
        let bits = UInt64(bitPattern: value)
        if bits >> 56 != 0 {
            var out = [UInt8](repeating: 0, count: 9)
            out[8] = UInt8(bits & 0xFF)
            var rest = bits >> 8
            for i in stride(from: 7, through: 0, by: -1) {
                out[i] = UInt8(rest & 0x7F) | 0x80
                rest >>= 7
            }
            return out
        }
        var groups: [UInt8] = []
        var rest = bits
        repeat {
            groups.append(UInt8(rest & 0x7F))
            rest >>= 7
        } while rest != 0
        return groups.reversed().enumerated().map { i, group in i < groups.count - 1 ? group | 0x80 : group }
    }

    private static func leafPage(_ cells: [[UInt8]], _ pageSize: Int, headerOffset: Int) -> [UInt8] {
        var page = [UInt8](repeating: 0, count: pageSize)
        let arrayEnd = headerOffset + 8 + 2 * cells.count
        var content = pageSize
        var offsets: [Int] = []
        for cell in cells {
            content -= cell.count
            precondition(content >= arrayEnd, "the cells do not fit on one page")
            page.replaceSubrange(content..<(content + cell.count), with: cell)
            offsets.append(content)
        }
        page[headerOffset] = 13
        put16(&page, headerOffset + 3, cells.count)
        put16(&page, headerOffset + 5, cells.isEmpty ? pageSize : content)
        for (i, offset) in offsets.enumerated() { put16(&page, headerOffset + 8 + 2 * i, offset) }
        return page
    }

    private static func header(_ file: inout [UInt8], _ pageSize: Int, _ pages: Int, _ encoding: Int) {
        file.replaceSubrange(0..<16, with: SqliteReader.magic)
        put16(&file, 16, pageSize == 65536 ? 1 : pageSize)
        file[18] = 1  // rollback journal, not WAL
        file[19] = 1
        file[21] = 64
        file[22] = 32
        file[23] = 32
        put32(&file, 24, 1)  // file change counter
        put32(&file, 28, pages)
        put32(&file, 40, 1)  // schema cookie
        put32(&file, 44, 4)  // schema format
        put32(&file, 56, encoding)
        put32(&file, 92, 1)  // version-valid-for
        put32(&file, 96, 3_045_000)  // SQLite version number
    }

    static func put16(_ bytes: inout [UInt8], _ at: Int, _ value: Int) {
        bytes[at] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[at + 1] = UInt8(truncatingIfNeeded: value)
    }

    static func put32(_ bytes: inout [UInt8], _ at: Int, _ value: Int) {
        bytes[at] = UInt8(truncatingIfNeeded: value >> 24)
        bytes[at + 1] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[at + 2] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[at + 3] = UInt8(truncatingIfNeeded: value)
    }
}

/// Comparing a value read from a row with the JSON of what SQLite says it is (Android's SqlValues).
enum SqlValues {
    /// Nil if they agree.
    static func difference(_ expected: JSONTree, _ actual: SqlValue?) -> String? {
        let actual = actual ?? .null
        switch expected {
        case .null:
            return actual.isNull ? nil : "expected null, got \(actual)"
        case .object(let object):
            let hex = object["hex"]?.stringValue
            if case .blob(let b) = actual, let hex, Self.hex(b) == hex { return nil }
            return "expected a blob of \(hex ?? "?"), got \(actual)"
        case .array:
            return "an array is not a value"
        case .string(let s):
            if case .text(let t) = actual, t.utf16.elementsEqual(s.utf16) { return nil }
            return "expected \"\(s)\", got \(actual)"
        case .number(let n):
            switch actual {
            // SQLite keeps a whole-number REAL as an integer on disk, and Python reads it back as 921.0.
            case .integer(let i):
                return Double(i) == n.value && (Int64(n.text).map { $0 == i } ?? true) ? nil : "expected \(n.text), got \(i)"
            case .real(let d):
                return d == n.value ? nil : "expected \(n.text), got \(d)"
            default:
                return "expected \(n.text), got \(actual)"
            }
        case .bool:
            return "unexpected fixture value"
        }
    }

    static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }
}

/// `java.util.Random`, so the damaged files the hostile test makes are the ones Android's makes from the same seed.
struct JavaRandom {
    private var seed: UInt64

    init(_ seed: Int64) { self.seed = (UInt64(bitPattern: seed) ^ 0x5_DEEC_E66D) & ((1 << 48) - 1) }

    private mutating func next(_ bits: Int) -> Int32 {
        seed = (seed &* 0x5_DEEC_E66D &+ 0xB) & ((1 << 48) - 1)
        return Int32(truncatingIfNeeded: Int64(bitPattern: seed) >> (48 - bits))
    }

    mutating func nextInt(_ bound: Int) -> Int {
        let bound = Int32(bound)
        var r = next(31)
        let m = bound - 1
        if bound & m == 0 { return Int(Int32(truncatingIfNeeded: (Int64(bound) * Int64(r)) >> 31)) }
        var u = r
        while true {
            r = u % bound
            if u &- r &+ m >= 0 { break }
            u = next(31)
        }
        return Int(r)
    }

    mutating func nextBoolean() -> Bool { next(1) != 0 }
}
