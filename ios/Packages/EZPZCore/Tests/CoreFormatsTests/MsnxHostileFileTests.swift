import CoreTesting
import Foundation
import Testing
import ZIPFoundation

@testable import CoreFormats

/// A `.msnx` arrives by email or AirDrop from whoever sent it. These are the files a hostile sender would make, and the damage each could
/// do if the reader trusted them.
@Suite struct MsnxHostileFileTests {
    let template: [(name: String, data: Data)]

    init() throws {
        template = try MsnxTest.entries(try Fixtures.bytes("msnx/template.msnx")).filter { !$0.name.hasSuffix("/") }
    }

    func part(_ name: String) -> String { utf8Text(MsnxTest.entry(template, name)!) }

    func replacing(_ name: String, _ data: Data) -> [(name: String, data: Data)] {
        template.map { $0.name == name ? (name, data) : $0 }
    }

    func without(_ name: String) -> [(name: String, data: Data)] { template.filter { $0.name != name } }

    func with(_ name: String, _ transform: (String) -> String) throws -> Data {
        try MsnxTest.zip(replacing(name, Data(transform(part(name)).utf8)))
    }

    /// A leading XML declaration (and BOM), which a DOCTYPE has to come after.
    static func withoutDeclaration(_ xml: String) -> String {
        var text = Substring(xml)
        if text.hasPrefix("\u{FEFF}") { text = text.dropFirst() }
        text = text.drop { $0.isWhitespace }
        if text.hasPrefix("<?xml"), let end = text.range(of: "?>") { text = text[end.upperBound...] }
        return String(text.drop { $0.isWhitespace })
    }

    /// The part with `doctype` placed where XML puts one: after the declaration, before the root. Putting it anywhere else makes the
    /// document malformed, and a test that expected a refusal would then pass for that reason instead of the one it names.
    func withDoctype(_ name: String, _ doctype: String, _ edit: (String) -> String = { $0 }) throws -> Data {
        try with(name) { xml in "<?xml version=\"1.0\"?>" + doctype + edit(Self.withoutDeclaration(xml)) }
    }

    func message(_ bytes: Data, max: Int = MsnxReader.defaultMaxPartBytes) -> String? {
        do {
            _ = try MsnxReader.read(bytes, maxPartBytes: max)
            return nil
        } catch {
            return error.message
        }
    }

    @Test func theTemplateRebuiltByThisTestReads() throws {
        #expect(try MsnxReader.read(try MsnxTest.zip(template)).routes.count == 1)
    }

    @Test func anExternalEntityCannotReadAFileOffTheDevice() throws {
        let xxe = try withDoctype("mission.gpx", "<!DOCTYPE gpx [<!ENTITY secret SYSTEM \"file:///etc/passwd\">]>") {
            $0.replacing("<name>", with: "<name>&secret;", maxReplacements: 1)
        }
        #expect(message(xxe) == "Failed to parse mission.gpx in this mission file.")
    }

    @Test func aBillionLaughsExpansionIsRefusedNotExpanded() throws {
        var laughs = "<!DOCTYPE lolz [<!ENTITY lol \"lol\">"
        for i in 1...9 {
            laughs += "<!ENTITY lol\(i) \"\(String(repeating: "&lol\(i == 1 ? "" : String(i - 1));", count: 10))\">"
        }
        laughs += "]>"
        let bomb = try withDoctype("mission/points.xml", laughs) { $0.replacing("<points>", with: "<points>&lol9;") }
        #expect(message(bomb) == "Failed to parse points.xml in this mission file.")
    }

    @Test func aDoctypeIsRefusedWhateverTheCase() throws {
        let lower = try withDoctype("mission/segments.xml", "<!doctype x [<!entity y \"z\">]>")
        #expect(message(lower) == "Failed to parse segments.xml in this mission file.")
    }

    @Test func anArchiveThatExpandsPastTheLimitIsRefusedRatherThanFillingMemory() throws {
        // A real part is at most tens of MB; one that keeps going is a zip bomb. Shrink the limit so the test does not have to build
        // gigabytes.
        let refused = try #require(message(try MsnxTest.zip(template), max: 100 * 1024))
        #expect(refused.hasPrefix("This mission file is too large to open"), "\(refused)")
    }

    @Test func aGenuineBombIsStoppedByTheDefaultLimitBeforeItIsHeldInMemory() throws {
        // 300 MB of zeros deflates to about 300 KB: harmless to send, ruinous to unpack.
        let size = 300 * 1024 * 1024
        let archive = try Archive(data: Data(), accessMode: .create)
        let zeros = Data(count: 1024 * 1024)
        try archive.addEntry(with: "mission/legs.xml", type: .file, uncompressedSize: Int64(size), compressionMethod: .deflate) {
            (position: Int64, chunk: Int) in
            zeros.prefix(min(chunk, size - Int(position)))
        }
        let bomb = try #require(archive.data)
        #expect(bomb.count < 1024 * 1024, "the bomb should be small on the wire, was \(bomb.count)")
        #expect(message(bomb)?.hasPrefix("This mission file is too large to open") == true)
    }

    @Test func unwantedPartsAreNeverReadSoAHugeOneCannotHurt() throws {
        let padded = try MsnxTest.zip(template + [("Vehicle%20Installations/huge.vidx", Data(count: 2 * 1024 * 1024))])
        #expect(try MsnxReader.read(padded, maxPartBytes: 1024 * 1024 * 40).routes.count == 1)
        // ...even with a limit smaller than that part: it is skipped, not loaded.
        let legs = MsnxTest.entry(template, "mission/legs.xml")!.count
        #expect(try MsnxReader.read(padded, maxPartBytes: legs + 10).routes.count == 1)
    }

    @Test func aMissingRequiredPartSaysTheFileIsNotAMission() throws {
        for name in ["mission.gpx", "mission/points.xml", "mission/legs.xml", "mission/segments.xml"] {
            #expect(
                message(try MsnxTest.zip(without(name)))
                    == "This doesn't look like a valid .msnx mission file (missing expected mission data).", "\(name)")
        }
    }

    @Test func aMissingVehiclesPartIsFineThereIsJustNoAirframe() throws {
        let mission = try MsnxReader.read(try MsnxTest.zip(without("mission/vehicles.xml")))
        #expect(mission.aircraft == nil)
        #expect(mission.routes.count == 1)
    }

    @Test func brokenXmlNamesThePartThatFailed() throws {
        #expect(message(try with("mission.gpx") { String($0.prefix($0.count / 2)) }) == "Failed to parse mission.gpx in this mission file.")
        #expect(message(try with("mission/points.xml") { _ in "<points><point>" }) == "Failed to parse points.xml in this mission file.")
    }

    @Test func aMissionWithNoRoutesSaysSo() throws {
        let none = try with("mission.gpx") { $0.replacing(/<rte>[\s\S]*?<\/rte>/, with: "") }
        #expect(message(none) == "No routes found in this mission file.")
    }

    @Test func aDoubledXmlDeclarationWhichEarlierWebBuildsWroteStillOpens() throws {
        // The web strips a BOM and any leading declarations; so must the app, or files the web exported before the fix would not open
        // on a phone.
        let doubled = try with("mission/points.xml") {
            "\u{FEFF}<?xml version=\"1.0\"?>\n<?xml version=\"1.0\" encoding=\"utf-8\"?>\n" + $0
        }
        #expect(try MsnxReader.read(doubled).routes.first?.points.count == 27)
    }

    @Test func anEntryThatIsAFolderOrAPathThatTriesToClimbOutIsIgnored() throws {
        let sneaky = try MsnxTest.zip(template + [("../../etc/passwd", Data("x".utf8)), ("mission/../evil.xml", Data("x".utf8))])
        // Nothing is ever written to disk by the reader.
        #expect(try MsnxReader.read(sneaky).routes.count == 1)
    }

    /// The same files on an XML parser with no protections of its own (Android's knows none of the feature flags; here, one told to
    /// resolve external entities): only the text check can refuse them.
    @Test func aDoctypeIsStillRefusedWhenTheParserIsNotHardened() throws {
        // Well-formed apart from the DOCTYPE, so nothing but the text check can refuse it: without that check this document parses.
        let gpx = Self.withoutDeclaration(part("mission.gpx"))
        let xxe = try MsnxTest.zip(
            replacing("mission.gpx", Data(("<?xml version=\"1.0\"?><!DOCTYPE gpx [<!ENTITY secret \"x\">]>" + gpx).utf8)))
        #expect(throws: FormatError("Failed to parse mission.gpx in this mission file.")) {
            try MsnxReader.read(xxe, maxPartBytes: MsnxReader.defaultMaxPartBytes, hardened: false)
        }
        // ...and an ordinary mission still reads, so the seam did not simply break the parser.
        #expect(
            try MsnxReader.read(try MsnxTest.zip(template), maxPartBytes: MsnxReader.defaultMaxPartBytes, hardened: false).routes.count == 1
        )
        // The check is what refuses it: the same document, the DOCTYPE's text aside, is one the parser reads.
        #expect(MsnxXml.build(Array(("<!DOCTYPE gpx [<!ENTITY secret \"x\">]>" + gpx).utf8), resolveExternalEntities: true) != nil)
    }
}

extension Error {
    var message: String { (self as? FormatError)?.message ?? String(describing: self) }
}
