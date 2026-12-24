import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// A `.LPS` or `.ths` arrives by email or AirDrop, so the reader gets whatever a sender made: a file cut short by a bad download, a
/// flipped byte, or a b-tree built to loop forever. Every one of them must end in a `FormatError` (or read fine), never a trap with
/// an out-of-range index, a huge allocation or a walk that does not end. In Swift a trap ends the whole test run, so a fault the
/// reader misses shows here as a crash. Android's SqliteHostileFileTest.
struct SqliteHostileFileTests {
    let points: [UInt8]
    let large: [UInt8]
    let deep: [UInt8]

    let tablesOf: [(String, [String])] = [
        ("local-points.lps", ["Points"]),
        ("local-points-large.lps", ["Points"]),
        ("deep-tree.db", ["Numbers"]),
        ("threats.ths", ["THREATS", "THREATRADAR", "SYSTEM", "LINKS", "Nothing"]),
    ]

    init() throws {
        points = try Self.fixture("local-points.lps")
        large = try Self.fixture("local-points-large.lps")
        deep = try Self.fixture("deep-tree.db")
    }

    static func fixture(_ name: String) throws -> [UInt8] { [UInt8](try Fixtures.bytes("sqlite/\(name)")) }

    /// Reads every table of `bytes`, and returns the refusal if it ended in one.
    func outcome(_ bytes: [UInt8], _ tables: [String]) -> FormatError? {
        do {
            let reader = try SqliteReader(bytes: bytes)
            for table in tables { _ = try reader.readTable(table) }
            return nil
        } catch {
            return error
        }
    }

    /// The words `bytes` is refused with when `table` is read, or a recorded issue if it reads.
    func refused(_ bytes: [UInt8], _ table: String, _ why: String, sourceLocation: SourceLocation = #_sourceLocation) -> String {
        do {
            _ = try SqliteReader(bytes: bytes).readTable(table)
            Issue.record("\(why): read when it should have been refused", sourceLocation: sourceLocation)
            return ""
        } catch {
            return error.message
        }
    }

    /// Refused, and for the reason named: a fault caught only by some later check would hide a missing earlier one.
    func refusedBecause(
        _ bytes: [UInt8], _ table: String, _ reason: String, _ why: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let message = refused(bytes, table, why, sourceLocation: sourceLocation)
        #expect(
            message.contains(reason), "\(why): expected a refusal about \"\(reason)\", got \"\(message)\"", sourceLocation: sourceLocation)
    }

    // MARK: A file cut short, or with a byte changed

    @Test(.timeLimit(.minutes(1))) func aFileCutAnywhereReadsOrIsRefused() throws {
        for (name, tables) in tablesOf {
            let full = try Self.fixture(name)
            let cuts = Array(stride(from: 0, to: full.count, by: 61)) + [99, 100, 101, 511, 512, 513, 4095, 4096, 4097, full.count - 1]
            for cut in cuts where cut < full.count { _ = outcome(Array(full.prefix(cut)), tables) }
        }
    }

    @Test(.timeLimit(.minutes(2))) func aFileWithBytesChangedReadsOrIsRefused() throws {
        var random = JavaRandom(20_261_002)
        var refusals = 0
        var total = 0
        for (name, tables) in tablesOf {
            let full = try Self.fixture(name)
            // Half the time aim at the page headers, where the structure is, rather than at row data.
            let pageSize = 1 << (name.hasPrefix("local-points-large") ? 10 : name == "deep-tree.db" ? 9 : 12)
            for _ in 0..<1500 {
                var damaged = full
                for _ in 0..<(1 + random.nextInt(3)) {
                    let at =
                        random.nextBoolean()
                        ? random.nextInt(damaged.count)
                        : min(random.nextInt(damaged.count / pageSize) * pageSize + random.nextInt(24), damaged.count - 1)
                    damaged[at] = UInt8(random.nextInt(256))
                }
                total += 1
                if outcome(damaged, tables) != nil { refusals += 1 }
            }
        }
        // Corruption in the structure must be noticed; if none ever was, this test is not testing anything.
        #expect(refusals > total / 50, "only \(refusals) of \(total) damaged files were refused")
    }

    // MARK: Faults aimed at one check each

    @Test func aPageSizeThatIsNotAPowerOfTwoBetween512And65536IsRefused() {
        for size in [0, 2, 256, 511, 513, 4097, 65535] {
            var bytes = points
            MiniSqlite.put16(&bytes, 16, size)
            refusedBecause(bytes, "Points", "invalid page size", "page size \(size)")
        }
        // 1 stands for 65536, which is real, though this file is not that large: the page count is what refuses it.
        var bytes = points
        MiniSqlite.put16(&bytes, 16, 1)
        refusedBecause(bytes, "Points", "cut short", "page size 65536 on a short file")
    }

    @Test func reservedSpaceThatLeavesAPageTooSmallToUseIsRefused() throws {
        let small = MiniSqlite.build(MiniSqlite.Table("T", "CREATE TABLE T (A)", rows: [[1]]), pageSize: 512)
        #expect(try SqliteReader(bytes: small).readTable("T")?.rows == [[1]])
        var bytes = small
        bytes[20] = 100  // 412 usable bytes of 512: less than SQLite allows
        refusedBecause(bytes, "T", "reserves too much", "100 bytes reserved")
    }

    @Test func aTextEncodingThatDoesNotExistIsRefused() {
        var bytes = points
        MiniSqlite.put32(&bytes, 56, 9)
        refusedBecause(bytes, "Points", "unknown text encoding", "encoding 9")
    }

    @Test func aBTreeThatPointsBackAtItselfIsRefusedNotFollowedForever() {
        // The root of deep-tree.db is page 2 (512-byte pages); make its right-most child page 2 again.
        var bytes = deep
        MiniSqlite.put32(&bytes, 512 + 8, 2)
        refusedBecause(bytes, "Numbers", "loops back", "root's right child is itself")
    }

    @Test func aChildPagePastTheEndOfTheFileIsRefused() {
        var bytes = deep
        MiniSqlite.put32(&bytes, 512 + 8, 99999)
        refusedBecause(bytes, "Numbers", "past the end", "right child past the end")
        var zero = deep
        MiniSqlite.put32(&zero, 512 + 8, 0)
        refusedBecause(zero, "Numbers", "past the end", "right child is page 0")
    }

    @Test func aPageThatIsNeitherATableLeafNorATableInteriorPageIsRefused() {
        var bytes = points
        bytes[4096] = 10  // an index leaf, where the table should be
        refusedBecause(bytes, "Points", "unexpected page type", "index page")
    }

    /// Two tables, so the first one's page is not the last in the file and a cell running off it reads real bytes.
    let twoPages = MiniSqlite.build(
        MiniSqlite.Table("T", "CREATE TABLE T (A, B)", rows: [[1, "one"], [2, "two"]]),
        MiniSqlite.Table("U", "CREATE TABLE U (A, B)", rows: [[3, "three"]])
    )

    @Test func aCellThatPointsOutsideItsPageIsRefused() {
        for pointer in [0, 1, 7, 11, 4095, 4096, 65535] {
            var bytes = twoPages
            MiniSqlite.put16(&bytes, 4096 + 8, pointer)  // T's first cell
            refusedBecause(bytes, "T", "outside its page", "cell offset \(pointer)")
        }
    }

    @Test func aCellCountLargerThanThePageCanHoldIsRefused() {
        for count in [2000, 4000] {
            var bytes = twoPages
            MiniSqlite.put16(&bytes, 4096 + 3, count)
            refusedBecause(bytes, "T", "outside its page", "cell count \(count)")
        }
        var past = twoPages
        MiniSqlite.put16(&past, 4096 + 3, 65535)
        refusedBecause(past, "T", "cut short", "cell count 65535, pointers past the file")
    }

    @Test func aRowWhoseStatedSizeRunsOffTheEndOfItsPageIsRefused() {
        // The cell sits at the very end of the page and claims 3000 bytes, which would read on into the next page.
        let lying = MiniSqlite.varint(3000) + MiniSqlite.varint(1) + [2, 1, 7]
        let bytes = MiniSqlite.build(
            MiniSqlite.Table("T", "CREATE TABLE T (A, B)", rawCells: [lying]),
            MiniSqlite.Table("U", "CREATE TABLE U (A, B)", rows: [[3, .text(String(repeating: "x", count: 3500))]])
        )
        refusedBecause(bytes, "T", "past the end of its page", "3000 bytes claimed at the end of a page")
    }

    @Test func aFileCutInsideATablesPageDoesNotHaveThatPage() {
        refusedBecause(Array(twoPages.dropLast()), "U", "past the end of the file", "the last page is one byte short")
    }

    /// The overflow chain of the long description in local-points-large.lps: pages that are mostly 'x' and start with a page number
    /// (a leaf page starts with its type, 13, which is how the leaf holding the value's first part is told apart).
    func overflowChain() -> [Int] {
        let size = 1024
        let chain = (1...(large.count / size)).filter { p in
            let start = (p - 1) * size
            return large[start] == 0 && large[(start + 4)..<(start + size)].count(where: { $0 == UInt8(ascii: "x") }) > size / 2
        }
        #expect(chain.count >= 3, "the fixture's long value spans several overflow pages")
        return chain
    }

    func next(_ bytes: [UInt8], _ page: Int) -> Int {
        let at = (page - 1) * 1024
        return Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
    }

    @Test func anOverflowChainThatLoopsEndsEarlyOrRunsOffTheFileIsRefused() throws {
        let chain = overflowChain()
        let first = try #require(chain.first { c in !chain.contains { next(large, $0) == c } })
        let second = next(large, first)
        let third = next(large, second)

        // (The pointer in the chain's *last* page is never followed, so the loop has to close earlier.)
        var loop = large
        MiniSqlite.put32(&loop, (third - 1) * 1024, first)
        refusedBecause(loop, "Points", "loops back", "the third overflow page points back at the first")
        var tight = large
        MiniSqlite.put32(&tight, (second - 1) * 1024, second)
        refusedBecause(tight, "Points", "loops back", "an overflow page points at itself")

        var early = large
        MiniSqlite.put32(&early, (first - 1) * 1024, 0)
        refusedBecause(early, "Points", "ends before it should", "chain ends at the first page")

        var away = large
        MiniSqlite.put32(&away, (first - 1) * 1024, 99999)
        refusedBecause(away, "Points", "past the end", "chain points past the end")
    }

    // MARK: Rows that lie about themselves

    func readFailsBecause(_ reason: String, _ why: String, _ cells: [UInt8]..., sourceLocation: SourceLocation = #_sourceLocation) {
        let bytes = MiniSqlite.build(MiniSqlite.Table("T", "CREATE TABLE T (A, B)", rawCells: cells))
        refusedBecause(bytes, "T", reason, why, sourceLocation: sourceLocation)
    }

    @Test func aRowWhoseHeaderIsBiggerThanTheRowIsRefused() {
        readFailsBecause("does not fit in the row", "header larger than the payload", MiniSqlite.cell(1, [50, 1, 1]))
        readFailsBecause("does not fit in the row", "header size zero", MiniSqlite.cell(1, [0, 1, 1]))
        readFailsBecause("is malformed", "header size runs into its own types", MiniSqlite.cell(1, [2, 0x81, 0x01]))
    }

    @Test func aRowWithAValueThatRunsPastItsEndIsRefused() {
        // header: size 2, one column of type 20 (a 4-byte blob), but the data is empty
        readFailsBecause("runs past the end of the row", "blob longer than the row", MiniSqlite.cell(1, [2, 20]))
        // a text of a quintillion bytes
        let huge = MiniSqlite.varint(.max - 1)
        readFailsBecause("runs past the end of the row", "enormous text", MiniSqlite.cell(1, [UInt8(huge.count + 1)] + huge + [1, 2]))
        readFailsBecause("runs past the end of the row", "int64 cut short", MiniSqlite.cell(1, [2, 6, 1, 2, 3]))
    }

    @Test func aRowWithAReservedOrNegativeSerialTypeIsRefused() {
        readFailsBecause("unsupported type (10)", "type 10", MiniSqlite.cell(1, [2, 10, 0]))
        readFailsBecause("unsupported type (11)", "type 11", MiniSqlite.cell(1, [2, 11, 0]))
        let negative = MiniSqlite.varint(-5)  // a nine-byte varint that reads as negative
        readFailsBecause("unsupported type", "negative type", MiniSqlite.cell(1, [UInt8(negative.count + 1)] + negative))
    }

    @Test func aRowWhoseHeaderEndsInTheMiddleOfANumberIsRefused() {
        readFailsBecause("middle of a number", "unterminated varint", MiniSqlite.cell(1, [0x82, 0x81]))
    }

    @Test func aRowThatClaimsToBeLargerThanTheWholeFileIsRefusedWithoutTryingToHoldIt() {
        // Just under 2 GB: more than any phone will give an app in one array, and far more than the file holds.
        readFailsBecause(
            "larger than the file", "2 GB payload in a 12 KB file", MiniSqlite.varint(2_100_000_000) + MiniSqlite.varint(1) + [2, 1, 7])
        readFailsBecause("larger than the file", "negative payload size", MiniSqlite.varint(-1) + MiniSqlite.varint(1) + [2, 1, 7])
    }

    @Test func aTableListThatNamesARootPageThatIsNotThereIsRefused() throws {
        for root: Int64 in [0, -1, 99, 4_294_967_296] {
            let bytes = MiniSqlite.build(MiniSqlite.Table("T", "CREATE TABLE T (A)", rows: [[1]], rootPageOverride: root))
            refusedBecause(bytes, "T", "table list points past the end", "root \(root)")
        }
        // ... but only for the table asked for: another's bad root does not matter.
        let bytes = MiniSqlite.build(
            MiniSqlite.Table("Bad", "CREATE TABLE Bad (A)", rootPageOverride: 0),
            MiniSqlite.Table("Good", "CREATE TABLE Good (A)", rows: [[7]])
        )
        #expect(try SqliteReader(bytes: bytes).readTable("Good")?.rows == [[7]])
    }

    @Test func aTableThatIsWithoutRowidOrAnIndexIsRefusedRatherThanMisread() {
        // An index b-tree page has type 2 or 10; the reader only knows tables.
        var bytes = MiniSqlite.build(MiniSqlite.Table("T", "CREATE TABLE T (A PRIMARY KEY) WITHOUT ROWID", rows: [[1]]))
        bytes[4096] = 10
        refusedBecause(bytes, "T", "unexpected page type", "an index page")
    }

    @Test func aBTreeNestedFarDeeperThanSqliteAllowsIsRefusedNotRecursedIntoUntilTheStackGivesOut() {
        // Not a loop: 300 interior pages, each the right-most child of the one before, ending in an empty leaf.
        let pageSize = 512
        let depth = 300
        var file = [UInt8](repeating: 0, count: pageSize * (depth + 2))
        let master = MiniSqlite.build(MiniSqlite.Table("T", "CREATE TABLE T (A)", rows: [[1]]), pageSize: pageSize)
        file.replaceSubrange(0..<pageSize, with: master.prefix(pageSize))  // page 1: the table list, T at page 2
        MiniSqlite.put32(&file, 28, depth + 1)
        for p in 2...(depth + 1) {
            let at = (p - 1) * pageSize
            file[at] = 5  // an interior table page with no cells
            MiniSqlite.put32(&file, at + 8, p + 1)  // whose right-most child is the next page
        }
        file[(depth + 1) * pageSize] = 13  // the last page: an empty leaf
        refusedBecause(file, "T", "nested too deeply", "300 levels")
    }

    @Test func aLeafThatIsTheWholeFileAndNothingMoreReadsSoTheChecksAreNotTooTight() throws {
        let ok = MiniSqlite.build(MiniSqlite.Table("T", "CREATE TABLE T (A, B)", rows: [[1, "a"], [.null, "b"]]), pageSize: 512)
        #expect(try SqliteReader(bytes: ok).readTable("T")?.rows.count == 2)
        // Page sizes at both ends of the range.
        let long = String(repeating: "x", count: 20000)
        let big = MiniSqlite.build(MiniSqlite.Table("T", "CREATE TABLE T (A)", rows: [[.text(long)]]), pageSize: 65536)
        #expect(try SqliteReader(bytes: big).readTable("T")?.rows == [[.text(long)]])
    }
}
