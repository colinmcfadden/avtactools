import CoreFormats
import CoreJS
import CoreTesting
import Foundation
import Testing

@testable import CoreMap

/// The mission overlay's arithmetic, held to the web's (`contracts/fixtures/overlay/plan.json`).
@Suite struct OverlayPlanTests {
    private static let file = try! Fixtures.load("overlay/plan.json")

    private func check(_ plan: OverlayPlan, _ tree: JSONTree, _ name: String) {
        let o = tree.objectValue!
        func n(_ key: String) -> Double { o[key]!.numberValue!.value }
        #expect(plan.zoom == n("zoom"), "\(name)")
        #expect(plan.left == n("left") && plan.top == n("top") && plan.width == n("width") && plan.height == n("height"), "\(name)")
        #expect(Double(plan.columns) == n("columns") && Double(plan.rows) == n("rows") && Double(plan.pieces) == n("pieces"), "\(name)")
        let tiles: Int? = o["tiles"]?.numberValue.map { Int($0.value) }
        #expect(plan.tiles == tiles, "\(name)")
        #expect(abs(plan.metresPerPixel - n("metresPerPixel")) < 1e-6, "\(name)")
        let words = o["words"]!
        let size: String? = plan.estimate.map { OverlayPlan.words(bytes: $0.bytes) }
        let time: String? = plan.estimate.map { OverlayPlan.words(seconds: $0.seconds) }
        #expect(plan.scaleWords == words["scale"]?.stringValue, "\(name)")
        #expect(plan.resolutionWords == words["resolution"]?.stringValue, "\(name)")
        #expect(plan.pixelWords == words["pixels"]?.stringValue, "\(name)")
        #expect(size == words["estimate"]?["size"]?.stringValue, "\(name)")
        #expect(time == words["estimate"]?["time"]?.stringValue, "\(name)")
    }

    @Test func everyPlanIsTheWebs() throws {
        let plans = Self.file["plans"]!.arrayValue!
        #expect(plans.count >= 36)
        for entry in plans {
            let name = entry["name"]!.stringValue!
            let b = entry["bounds"]!
            let box = OverlayBox(
                south: b["south"]!.numberValue!.value, west: b["west"]!.numberValue!.value, north: b["north"]!.numberValue!.value,
                east: b["east"]!.numberValue!.value)
            let made = OverlayPlan.plans(
                box, format: .init(rawValue: entry["format"]!.stringValue!)!, base: .init(rawValue: entry["base"]!.stringValue!)!)
            check(made.finest, entry["finest"]!, name)
            #expect(made.limitedBy.rawValue == entry["limitedBy"]?.stringValue, "\(name)")
            #expect(OverlayPlan.words(area: box) == entry["area"]?.stringValue, "\(name)")
            #expect((made.lighter == nil) == (entry["lighter"]!.isNull), "\(name)")
            if let lighter = made.lighter { check(lighter, entry["lighter"]!, name + ", lighter") }
        }
    }

    @Test func theProjectionAndTheWordsAreTheWebs() {
        for p in Self.file["points"]!.arrayValue! {
            let at = OverlayPlan.project0(p["lat"]!.numberValue!.value, p["lon"]!.numberValue!.value)
            #expect(abs(at.x - p["x"]!.numberValue!.value) < 1e-8 && abs(at.y - p["y"]!.numberValue!.value) < 1e-8)
        }
        for b in Self.file["bytes"]!.arrayValue! {
            #expect(OverlayPlan.words(bytes: b["bytes"]!.numberValue!.value) == b["words"]?.stringValue)
        }
        for m in Self.file["minutes"]!.arrayValue! {
            #expect(OverlayPlan.words(seconds: m["seconds"]!.numberValue!.value) == m["words"]?.stringValue)
        }
        for n in Self.file["names"]!.arrayValue! {
            let typed = n["typed"]!.stringValue!
            #expect(OverlayPlan.layerName(typed) == n["layer"]?.stringValue)
            #expect(OverlayPlan.fileName(typed, .mbtiles) == n["mbtiles"]?.stringValue)
            #expect(OverlayPlan.fileName(typed, .geotiff) == n["geotiff"]?.stringValue)
        }
    }
}
