import CoreFormats
import CoreModel
import CorePlanning
import Foundation
import Testing

@testable import CoreMap

@Suite struct OverlayContentTests {
    private let at = LatLon(lat: 34.7, lon: -84.2)

    private func plan(_ box: OverlayBox) -> OverlayPlan { OverlayPlan.plans(box, format: .mbtiles, base: .none).finest }

    @Test func aLineIsInThePiecesItCrossesAndNotAllItsBoxSpans() {
        let content = OverlayContent(planned: [.line([LatLon(lat: 34.5, lon: -84.5), LatLon(lat: 34.9, lon: -84.0)])])
        let plan = plan(content.bounds!)
        let pieces = content.pieces(of: plan)
        #expect(pieces.count >= max(plan.columns, plan.rows) && pieces.count < plan.pieces / 4)
        // Each end's piece is in it, and none twice.
        #expect(pieces.contains(.init(column: 0, row: plan.rows - 1)) && pieces.contains(.init(column: plan.columns - 1, row: 0)))
        #expect(Set(pieces).count == pieces.count)
    }

    @Test func aPictureFillsItsBoxAndAPointReachesPastItsPlace() {
        let box = OverlayBox(south: 34.5, west: -84.5, north: 34.9, east: -84.0)
        let plan = plan(box)
        #expect(OverlayContent(planned: [.box(box)]).pieces(of: plan).count == plan.pieces)
        // On a corner of four pieces, all four.
        let corner = plan.center(of: .init(column: 3, row: 3))
        let q = plan.point(corner, on: .init(column: 3, row: 3))
        #expect(abs(q.x - 512) < 1e-3 && abs(q.y - 512) < 1e-3)
        #expect(OverlayContent(planned: [.point(corner)]).pieces(of: plan) == [.init(column: 3, row: 3)])
        #expect(OverlayContent().pieces(of: plan).isEmpty)
    }

    @Test func whatIsBroughtInCountsOnlyWhenNothingIsPlanned() {
        let country = OverlayContent.Shape.box(OverlayBox(south: 25, west: -125, north: 49, east: -67))
        #expect(
            OverlayContent(planned: [.point(at)], imported: [country]).bounds
                == OverlayBox(south: 34.7, west: -84.2, north: 34.7, east: -84.2))
        #expect(OverlayContent(imported: [country]).bounds?.north == 49)
        #expect(OverlayContent().bounds == nil)
    }

    @Test func anAreaAcrossTheAntimeridianHasWhatIsOnEitherSide() {
        let box = OverlayBox(south: 51.8, west: 179.4, north: 52.1, east: 180.7)
        let plan = plan(box)
        let west = OverlayContent(planned: [.point(LatLon(lat: 52, lon: 179.5))]).pieces(of: plan)
        let east = OverlayContent(planned: [.point(LatLon(lat: 52, lon: -179.4))]).pieces(of: plan)
        #expect(!west.isEmpty && !east.isEmpty && west[0].column < east[0].column)
        let p = plan.point(LatLon(lat: 52, lon: -179.4), on: east[0])
        #expect(p.x > -256 && p.x < 1280)
    }

    @Test func onlyAPictureInThePieceIsLaidOnIt() {
        let plan = plan(OverlayBox(south: 34.5, west: -84.5, north: 34.9, east: -84.0))
        let piece = plan.box(of: .init(column: 0, row: 0))
        #expect(plan.box(of: .init(column: 1, row: 0)).west == piece.east && piece.north > piece.south)
        func scene(_ boxes: [OverlayBox]) -> OverlayScene {
            var scene = OverlayScene()
            scene.pictures = boxes.enumerated().map { .init(id: "\($0)", box: $1, opacity: 1, bytes: Data()) }
            return scene
        }
        func beside(_ by: Double) -> OverlayBox {
            OverlayBox(south: piece.south, west: piece.west + by, north: piece.north, east: piece.east + by)
        }
        let width = piece.east - piece.west
        // Its own ground, the same a world away, half over it; not the next piece's, nor one hundreds of miles off.
        let kept = scene([beside(0), beside(360), beside(width / 2), beside(width), beside(8)]).pictured(in: piece).pictures
        #expect(kept.count == 3)
    }

    @Test func everythingOnTheMapButAnLzIsInIt() {
        let ring = ThreatScene.Ring(threatId: "t", type: Radars.detection, at: at, rangeNmi: 10)
        let content = OverlayContent(
            routes: RouteScene(routes: [
                RouteLine(
                    id: "r", name: "EAGLE", color: "#ff0000", line: [at, LatLon(lat: 34.8, lon: -84.1)],
                    pins: [RoutePin(id: "p", at: at, name: "SP", amps: true, selected: false, shape: .square)], selected: false)
            ]),
            measures: MeasuresScene(lines: [
                .init(
                    setId: "s", lineId: "l", kind: .phaseLine, points: [at, LatLon(lat: 34.6, lon: -84)], flipped: false, label: "PL RED",
                    held: false)
            ]),
            threats: ThreatScene(rings: [ring]),
            points: PointScene(pins: [.init(setId: "s", pointId: "p", name: "FARP", color: "#00ff00", at: at, held: false)]))
        #expect(content.planned.count == 2 + 3 + 1 + 1)
        // The ring reaches 10 nautical miles each way.
        #expect(abs(content.bounds!.north - (34.7 + 10.0 / 60)) < 0.01)
    }
}
