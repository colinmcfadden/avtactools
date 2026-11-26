import CoreJS
import CoreTesting
import Foundation
import Testing

@testable import CoreSymbols

/// milsymbol in JavaScriptCore, held to the answers the web's own milsymbol gave (`contracts/fixtures/symbols/script.json`), and the
/// bundled files held to the ones the web and Android ship.
@Suite struct SymbolTests {
    static let answers: [JSONTree] = try! Fixtures.load("symbols/script.json")["answers"]!.arrayValue!.elements

    @Test(arguments: answers.indices)
    func javaScriptCoreAnswersAsTheWebsMilsymbolDid(_ index: Int) async throws {
        let oneCase = Self.answers[index]
        let sidc = try #require(oneCase["sidc"]?.stringValue)
        let options = try #require(oneCase["options"])
        let got = await ScriptSymbols().answer(sidc, optionsJson: options.serialized)
        #expect(got == oneCase["answer"]?.stringValue)
    }

    @Test func theBundledFilesAreTheOnesTheWebAndAndroidShip() throws {
        for name in ["milsymbol.js", "ezpz-render.js", "milsymbol-LICENSE.txt"] {
            let ours = try Data(contentsOf: SymbolFiles.directory.appendingPathComponent(name))
            #expect(ours == (try Fixtures.repositoryBytes("android/core-symbols/src/main/assets/\(name)")), "\(name)")
        }
        let presets = PresetSymbols()
        #expect(presets.sidcs.count == 28)
        for sidc in presets.sidcs {
            let file = presets.index[sidc]!.file
            let ours = try Data(contentsOf: SymbolFiles.directory.appendingPathComponent(file))
            #expect(ours == (try Fixtures.bytes("symbols/\(file)")), "\(file)")
        }
    }

    @Test func aPresetIsScaledAndALabelledSymbolIsNeverOne() throws {
        let presets = PresetSymbols()
        guard case .found(let svg) = presets.svg(SymbolSpec(sidc: "SFGPUCI--------", size: 64)) else {
            Issue.record("the friendly infantry preset")
            return
        }
        #expect(svg.width == 50.56 * 2)
        #expect(svg.anchorX == 25.28 * 2)
        #expect(presets.svg(SymbolSpec(sidc: "SFGPUCI--------", uniqueDesignation: "A/1-171")) == .notHere)
    }

    @Test func aSymbolIsDrawnAndAnUnknownCodeIsInvalid() async throws {
        let renderer = SymbolRenderer()
        guard case .drawn(let drawn) = await renderer.render(SymbolSpec(sidc: "SHGPUCI--------", uniqueDesignation: "X"), scale: 3)
        else {
            Issue.record("a labelled hostile infantry symbol draws")
            return
        }
        #expect(drawn.image.width == Int((drawn.width * 3).rounded(.up)))
        #expect(drawn.anchorY > 0)
        if case .invalid = await renderer.render(SymbolSpec(sidc: "nonsense"), scale: 2) {
        } else {
            Issue.record("milsymbol refuses a code that is not one")
        }
    }

    @Test func anAnswerTheScriptNeverGivesIsNone() {
        #expect(ScriptAnswer.parse("{\"valid\":false}") == .invalid)
        #expect(ScriptAnswer.parse("nonsense") == nil)
        #expect(ScriptAnswer.parse("{\"valid\":true,\"svg\":\"<svg/>\",\"width\":0,\"height\":1,\"anchorX\":0,\"anchorY\":0}") == nil)
    }
}
