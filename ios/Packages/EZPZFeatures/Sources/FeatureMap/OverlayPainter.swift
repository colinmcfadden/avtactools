import CoreFormats
import CoreMap
import CoreModel
import CorePlanning
import CoreSymbols
import Foundation
import MapLibre
import SwiftUI
import UIKit

/// Draws a mission overlay's pieces (docs/IOS_PLAN.md §3.2; the web's `captureOverlay.js`): everything planned that the map shows but the
/// LZ/PZ, see-through, each piece a PNG of 2,048 pixels a side whose corner is on the plan's own pixel, so the server lays them side by
/// side. The lines, rings and masks are MapLibre's snapshotter over a style with no base map; the symbols and words are drawn over them.
@MainActor
public final class OverlayPainter {
    public let content: OverlayContent
    private let still: MapStore
    private let threats: ThreatScene
    private let overlays: OverlayScene
    private let style: URL
    private var symbols: [SymbolSpec: RenderedSymbol]?
    private var named: OverlayPlan?

    /// What `map` shows now: hidden routes and threats are out of it, and nothing planned later is in it.
    public init(_ map: MapStore) throws {
        still = MapStore.still(of: map)
        still.lz = LzMapContent()
        (threats, overlays) = (still.threats, still.overlays)
        still.leastDoghouse = RouteDoghouses.minExportScale
        content = OverlayContent(
            routes: still.routes, doghouses: still.routeDoghousesShown ? still.routeDoghouses : [], measures: still.measures,
            threats: still.threats, points: still.points, overlays: still.overlays)
        style = FileManager.default.temporaryDirectory.appending(path: "ezpz-overlay-\(UUID().uuidString).json")
        try Data(#"{"version":8,"name":"overlay","sources":{},"layers":[]}"#.utf8).write(to: style, options: .atomic)
    }

    deinit { try? FileManager.default.removeItem(at: style) }

    /// One piece of `plan`, as a PNG.
    public func draw(_ piece: OverlayContent.Piece, of plan: OverlayPlan) async throws -> Data {
        // A phone locked or left cannot use the GPU: the piece waits until the app is back.
        while UIApplication.shared.applicationState == .background { try await Task.sleep(for: .seconds(1)) }
        try Task.checkCancellation()
        let side = OverlayPlan.piecePoints
        let scale = OverlayPlan.pixelRatio
        let size = CGSize(width: side, height: side)
        if symbols == nil { symbols = await StillMap.symbols(still, scale: scale) }
        if named != plan {
            let middle = CoreMap.ScreenPoint(x: plan.width / scale / 2, y: plan.height / scale / 2)
            still.namedPoints = still.points.labelled(zoom: plan.mapZoom, middle: middle, most: .max) { plan.point($0) }.map(\.pin)
            named = plan
        }
        let ground = plan.box(of: piece)
        still.threats = threats.pictured(in: ground)
        still.overlays = overlays.pictured(in: ground)
        let center = plan.center(of: piece)
        let options = MLNMapSnapshotOptions(styleURL: style, camera: MLNMapCamera(), size: size)
        options.camera = MLNMapCamera(
            lookingAtCenter: CLLocationCoordinate2D(latitude: center.lat, longitude: center.lon), altitude: 1000, pitch: 0, heading: 0)
        options.zoomLevel = plan.mapZoom
        options.scale = scale
        options.showsLogo = false
        options.showsAttribution = false
        let shot = try await StillMap.Shooting(options, StillMap.Dresser(still: still, naip: nil), what: "The overlay").shoot().map
        still.project(size: size, zoom: plan.mapZoom, center: center) { at in
            let p = plan.point(at, on: piece)
            return CGPoint(x: p.x, y: p.y)
        }
        let over = ImageRenderer(
            content: ZStack(alignment: .topLeading) {
                ThreatOverlay(store: still)
                RouteDoghouseOverlay(store: still)
                RouteOverlay(store: still)
                MeasuresOverlay(store: still)
                PointNamesOverlay(store: still)
            }
            .frame(width: side, height: side, alignment: .topLeading)
            .clipped()
            .environment(\.displayScale, scale)
            .environment(\.stillSymbols, symbols ?? [:]))
        over.scale = scale
        over.proposedSize = ProposedViewSize(size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        // Eight bits a channel: a wide-colour screen's own format would be sixteen, twice the bytes for the server to refuse.
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            shot.image.draw(in: CGRect(origin: .zero, size: size))
            over.uiImage?.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cg = image.cgImage, cg.width == Int(OverlayPlan.piece), cg.height == Int(OverlayPlan.piece),
            let png = await Task.detached(operation: { image.pngData() }).value
        else { throw CardCaptureError(words: "A piece of the overlay could not be made.") }
        return png
    }
}
