import CoreFormats
import CoreMap
import CoreModel
import CoreSymbols
import Foundation
import MapLibre
import SwiftUI
import UIKit

/// An LZ card's picture as it was drawn: a JPEG, and the words for the map it is on when that is not the screen's.
public struct CardPicture: Equatable, Sendable {
    public let jpeg: Data
    public let map: String?
}

public struct CardCaptureError: LocalizedError {
    let words: String
    public var errorDescription: String? { words }
}

/// Draws an LZ card's picture (the web's `captureCard.js`) with MapLibre's snapshotter, off the screen, so the map the person is looking at
/// never moves: the base (`PrintBase`, never Mapbox's), the same layers the map draws, then the same pictures and words over them. The MGRS
/// grid, the controls and what is held are left off.
@MainActor
public enum CardCapture {
    /// Pixels to the point: 1,989 by 1,665, sharp on a printed page.
    static let scale = 3.0

    /// `map` is where the scenes and the base map are read; nothing of it is changed. `lz` is the LZ/PZ drawn in place of the open one.
    public static func picture(of map: MapStore, area: CaptureArea, lz: LzMapContent? = nil) async throws -> CardPicture {
        let size = CGSize(width: CaptureArea.width, height: CaptureArea.height)
        let base = PrintBase.of(map.style, box: area.box, width: size.width * scale, height: size.height * scale)
        let naip: UIImage? = if let url = base.naip { await image(at: url) } else { nil }
        let words = naip == nil ? base.words : base.wordsWithNaip ?? base.words

        let still = MapStore.still(of: map)
        if let lz { still.lz = lz }
        let ground = OverlayBox(south: area.box.south, west: area.box.west, north: area.box.north, east: area.box.east)
        still.threats = still.threats.pictured(in: ground)
        still.overlays = still.overlays.pictured(in: ground)
        let style = FileManager.default.temporaryDirectory.appending(path: "ezpz-card-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: style) }
        try Data(MapStyles.styleJson(base.style, density: scale).utf8).write(to: style, options: .atomic)

        let options = MLNMapSnapshotOptions(styleURL: style, camera: MLNMapCamera(), size: size)
        // The centre and the zoom rather than the box's bounds, so a place's point on the picture is the area's own arithmetic
        // (`CaptureArea.point`): the snapshot gives its points in another scale than the picture's.
        options.camera = MLNMapCamera(
            lookingAtCenter: CLLocationCoordinate2D(latitude: area.center.lat, longitude: area.center.lon), altitude: 1000, pitch: 0,
            heading: 0)
        options.zoomLevel = area.zoom
        options.scale = scale
        options.showsLogo = false
        options.showsAttribution = false
        let dresser = StillMap.Dresser(still: still, naip: naip.map { ($0, area.box) })
        let snapshot = try await StillMap.Shooting(options, dresser, what: "The card's map").shoot().map
        let symbols = await StillMap.symbols(still, scale: scale)
        still.project(size: size, zoom: area.zoom, center: area.center) { at in
            let p = area.point(at)
            return CGPoint(x: p.x, y: p.y)
        }
        let over = ImageRenderer(
            content: ZStack(alignment: .topLeading) {
                ThreatOverlay(store: still)
                LzOverlay(store: still)
                RouteDoghouseOverlay(store: still)
                RouteOverlay(store: still)
                MeasuresOverlay(store: still)
                PointNamesOverlay(store: still)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .environment(\.displayScale, scale)
            .environment(\.stillSymbols, symbols))
        over.scale = scale
        over.proposedSize = ProposedViewSize(size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.92) { _ in
            snapshot.image.draw(in: CGRect(origin: .zero, size: size))
            over.uiImage?.draw(in: CGRect(origin: .zero, size: size))
        }
        return CardPicture(jpeg: jpeg, map: words)
    }

    /// NAIP's image of the area, or nil when none comes in time. A fault comes back as a 200 with JSON in it, so it must be an image.
    private static func image(at url: URL) async -> UIImage? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = PrintBase.naipWait
        guard let (data, response) = try? await URLSession(configuration: configuration).data(from: url),
            let http = response as? HTTPURLResponse, http.statusCode == 200, http.mimeType?.hasPrefix("image/") == true
        else { return nil }
        return UIImage(data: data)
    }
}

extension MLNCoordinateQuad {
    init(_ b: ChartBox) {
        self.init(
            topLeft: CLLocationCoordinate2D(latitude: b.north, longitude: b.west),
            bottomLeft: CLLocationCoordinate2D(latitude: b.south, longitude: b.west),
            bottomRight: CLLocationCoordinate2D(latitude: b.south, longitude: b.east),
            topRight: CLLocationCoordinate2D(latitude: b.north, longitude: b.east))
    }
}

extension EnvironmentValues {
    /// The symbols already drawn, for a picture that is drawn once (`CardCapture`); empty on the map, where each comes as it is ready.
    @Entry var stillSymbols: [SymbolSpec: RenderedSymbol] = [:]
}
