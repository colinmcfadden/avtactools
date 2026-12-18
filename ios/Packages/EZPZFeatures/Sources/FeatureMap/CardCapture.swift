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
    static let wait = Duration.seconds(45)

    /// `map` is where the scenes and the base map are read; nothing of it is changed.
    public static func picture(of map: MapStore, area: CaptureArea) async throws -> CardPicture {
        let size = CGSize(width: CaptureArea.width, height: CaptureArea.height)
        let base = PrintBase.of(map.style, box: area.box, width: size.width * scale, height: size.height * scale)
        let naip: UIImage? = if let url = base.naip { await image(at: url) } else { nil }
        let words = naip == nil ? base.words : base.wordsWithNaip ?? base.words

        let still = MapStore.still(of: map)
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
        let dresser = Dresser(still: still, naip: naip.map { ($0, area.box) })
        let snapshot = try await Shooting(options, dresser).shoot().map
        let symbols = await symbols(still)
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
            .frame(width: size.width, height: size.height)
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

    /// A snapshot handed from MapLibre's answer on the main queue to this actor, which is the same thread.
    private struct Shot: @unchecked Sendable { let map: MLNMapSnapshot }

    /// One snapshot, and what ends the wait for it: the map drawn, a fault, too long a wait, or nobody wanting it any more.
    @MainActor private final class Shooting {
        private let snapshotter: MLNMapSnapshotter
        /// The snapshotter holds its delegate weakly.
        private let dresser: Dresser
        private var done: CheckedContinuation<Shot, any Error>?

        init(_ options: MLNMapSnapshotOptions, _ dresser: Dresser) {
            snapshotter = MLNMapSnapshotter(options: options)
            self.dresser = dresser
            snapshotter.delegate = dresser
        }

        func shoot() async throws -> Shot {
            let late = Task {
                try await Task.sleep(for: wait)
                finish(.failure(CardCaptureError(words: "The card's map took too long to come. Check the connection and try again.")))
            }
            defer { late.cancel() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { waiting in
                    done = waiting
                    if Task.isCancelled { return finish(.failure(CancellationError())) }
                    snapshotter.start { shot, _ in
                        let shot = shot.map(Shot.init)
                        MainActor.assumeIsolated {
                            self.finish(
                                shot.map(Result.success)
                                    ?? .failure(
                                        CardCaptureError(words: "The card's map could not be drawn. Check the connection and try again.")))
                        }
                    }
                }
            } onCancel: {
                Task { @MainActor in self.finish(.failure(CancellationError())) }
            }
        }

        private func finish(_ result: Result<Shot, any Error>) {
            guard let waiting = done else { return }
            done = nil
            if case .failure = result { snapshotter.cancel() }
            waiting.resume(with: result)
        }
    }

    /// Every symbol the card needs, drawn before it is: a picture drawn once has no later frame for one to arrive in.
    private static func symbols(_ still: MapStore) async -> [SymbolSpec: RenderedSymbol] {
        let units = still.lz.scene.units.compactMap { u in
            u.sidc.map { SymbolSpec(sidc: $0, uniqueDesignation: u.uniqueDesignation, higherFormation: u.higherFormation) }
        }
        var drawn: [SymbolSpec: RenderedSymbol] = [:]
        for spec in Set(units + still.threats.pins.map { SymbolSpec(sidc: $0.sidc) }) {
            if case .drawn(let symbol) = await SymbolRenderer.shared.render(spec, scale: scale) { drawn[spec] = symbol }
        }
        return drawn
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

    /// Puts NAIP's image over the base and the map's own layers over both, once the snapshot's style has loaded.
    @MainActor private final class Dresser: NSObject, @MainActor MLNMapSnapshotterDelegate {
        let coordinator: MapLibreMap.Coordinator
        let naip: (UIImage, ChartBox)?

        init(still: MapStore, naip: (UIImage, ChartBox)?) {
            coordinator = MapLibreMap.Coordinator(store: still)
            self.naip = naip
        }

        func mapSnapshotter(_ snapshotter: MLNMapSnapshotter, didFinishLoading style: MLNStyle) {
            // MapLibre offers its renderer a frame at every change to the style, and the first with everything loaded is the picture:
            // with the base's tiles at hand, that was one before the plan was on it. A source not yet loaded holds the picture back
            // until it is taken away (before its file, which is not there, is missed); that offers no frame, so one last layer does.
            let hold = MLNShapeSource(
                identifier: "card-hold", url: FileManager.default.temporaryDirectory.appending(path: "ezpz-card-hold.geojson"), options: nil
            )
            style.addSource(hold)
            defer {
                style.removeSource(hold)
                let last = MLNBackgroundStyleLayer(identifier: "card-ready")
                last.isVisible = false
                style.addLayer(last)
            }
            if let (image, box) = naip, let base = style.layer(withIdentifier: "base") {
                let source = MLNImageSource(identifier: "card-naip", coordinateQuad: MLNCoordinateQuad(box), image: image)
                style.addSource(source)
                style.insertLayer(MLNRasterStyleLayer(identifier: "card-naip", source: source), above: base)
            }
            coordinator.installPlan(in: style)
        }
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
