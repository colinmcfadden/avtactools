import CoreJS
import CoreModel
import Testing

@testable import CorePlanning

/// The web's `lzMeasure.test.js`, case for case, and the labels' feet against turf's own answers.
@Suite struct LzMeasureTests {
    static let lz = JSONTree.array(
        [[34.71, -84.21], [34.71, -84.2], [34.7, -84.2], [34.7, -84.21]].map { .array($0.map { JSONTree.number($0) }) })
    static let turned = LzMeasure.Line(
        corner: LatLon(lat: 34.708, lon: -84.209), lengthTip: LatLon(lat: 34.701, lon: -84.207),
        widthTip: LatLon(lat: 34.709, lon: -84.201), lengthLabelAt: 0.4, widthLabelAt: 0.6)

    @Test func startsAlongTheBoxsNorthWestCornerWhenNoneIsSaved() throws {
        #expect(
            LzMeasure.line([], Self.lz)
                == LzMeasure.Line(
                    corner: LatLon(lat: 34.71, lon: -84.21), lengthTip: LatLon(lat: 34.7, lon: -84.21),
                    widthTip: LatLon(lat: 34.71, lon: -84.2)))
        #expect(LzMeasure.defaultLine(.array([.array([.number(1), .number(2)])])) == nil)
        #expect(LzMeasure.defaultLine(try JSONTree.parse(#"[[1,2],[3,"x"],[5,6]]"#)) == nil)
        // `Math.max` takes text that reads as a number.
        #expect(LzMeasure.defaultLine(try JSONTree.parse(#"[[1,2],["3",4],[5,6]]"#))?.corner == LatLon(lat: 5, lon: 2))
    }

    @Test func isDrawnWhereItWasSavedNotWhereTheDefaultWouldPutIt() {
        #expect(LzMeasure.line(LzMeasure.with([], Self.turned), Self.lz) == Self.turned)
    }

    @Test func changesTheSavedItemInPlaceAndKeepsEveryOtherMeasurementAndUnknownField() throws {
        let other = try JSONTree.parse(#"{"id":"m-1","type":"ruler","points":[]}"#)
        let first = LzMeasure.with([other], Self.turned)
        #expect(first.count == 2)
        let withExtra = first.map { m -> JSONTree in
            guard m["id"]?.stringValue == LzMeasure.id, let o = m.objectValue else { return m }
            return .object(o.setting("note", .string("from a newer version")))
        }
        var past = Self.turned
        past.lengthLabelAt = 2
        let moved = LzMeasure.with(withExtra, past)
        #expect(moved.count == 2)
        #expect(moved[0] == other)
        #expect(moved[1]["note"]?.stringValue == "from a newer version")
        #expect(moved[1]["lengthLabelAt"] == .number(1))
        #expect(moved[1].objectValue?.keys == ["id", "type", "corner", "lengthTip", "widthTip", "lengthLabelAt", "widthLabelAt", "note"])
    }

    @Test func ignoresASavedItemItCannotDraw() throws {
        #expect(LzMeasure.saved([try JSONTree.parse(#"{"id":"lz-dimensions","type":"lzDimensions","corner":{"lat":1}}"#)]) == nil)
        let bare = try JSONTree.parse(#"{"id":"lz-dimensions","type":"lzDimensions"}"#)
        #expect(LzMeasure.line([bare], Self.lz)?.corner == LatLon(lat: 34.71, lon: -84.21))
        // A position written as text is none, as `Number.isFinite` reads it.
        let text = try JSONTree.parse(
            #"{"id":"lz-dimensions","type":"lzDimensions","corner":{"lat":"1","lon":2},"lengthTip":{"lat":1,"lon":2},"widthTip":{"lat":1,"lon":2}}"#
        )
        #expect(LzMeasure.saved([text]) == nil)
    }

    @Test func surviveTheDiagramsNormalizer() throws {
        let doc = try JSONTree.parse(
            #"{"id":"lz-1","target":{"lat":34.705,"lon":-84.205},"status":"analyzed","analysis":{"detectedLZ":[[34.71,-84.21],[34.71,-84.2],[34.7,-84.2],[34.7,-84.21]]}}"#
        )
        var diagram = DiagramNormalizer.normalize(doc)
        diagram.graphics.measurements = LzMeasure.with(diagram.graphics.measurements, Self.turned)
        let reopened = DiagramNormalizer.normalize(
            try JSONTree.parse(JSONTree.object(DiagramJson.encode(DiagramNormalizer.serialize(diagram))).serialized))
        #expect(LzMeasure.line(reopened.graphics.measurements, reopened.analysis.detectedLZ) == Self.turned)
    }

    @Test func labelsSayTurfsFeet() {
        // turf.distance(…, {units: "feet"}), rounded, from the web's own node_modules.
        #expect(LzMeasure.line([], Self.lz)?.lengthFt == 3648)
        #expect(LzMeasure.line([], Self.lz)?.widthFt == 2999)
        #expect(Self.turned.lengthFt == 2623)
        #expect(Self.turned.widthFt == 2427)
        #expect(LzMeasure.feet(LatLon(lat: -33.9, lon: 151.2), LatLon(lat: -33.95, lon: 151.3)) == 35342)
    }

    @Test func aPartMovesAlone() {
        let to = LatLon(lat: 1, lon: 2)
        for part in LzMeasure.Part.allCases {
            let moved = LzMeasure.moving(Self.turned, part, to: to)
            #expect(LzMeasure.position(moved, part) == to)
            for other in LzMeasure.Part.allCases where other != part {
                #expect(LzMeasure.position(moved, other) == LzMeasure.position(Self.turned, other))
            }
        }
    }
}
