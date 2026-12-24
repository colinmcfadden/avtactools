import CoreMap
import CoreSymbols
import Foundation
import MapLibre
import UIKit

/// The map drawn off the screen by MapLibre's snapshotter with the map's own layers in it, for an LZ card (`CardCapture`) and a mission
/// overlay (`OverlayPainter`). The map the person is looking at never moves.
@MainActor
enum StillMap {
    static let wait = Duration.seconds(45)

    /// A snapshot handed from MapLibre's answer on the main queue to this actor, which is the same thread.
    struct Shot: @unchecked Sendable { let map: MLNMapSnapshot }

    /// One snapshot, and what ends the wait for it: the map drawn, a fault, too long a wait, or nobody wanting it any more.
    @MainActor final class Shooting {
        private let snapshotter: MLNMapSnapshotter
        /// The snapshotter holds its delegate weakly.
        private let dresser: Dresser
        /// What is being drawn, as the start of a sentence.
        private let what: String
        private var done: CheckedContinuation<Shot, any Error>?

        init(_ options: MLNMapSnapshotOptions, _ dresser: Dresser, what: String) {
            self.what = what
            snapshotter = MLNMapSnapshotter(options: options)
            self.dresser = dresser
            snapshotter.delegate = dresser
        }

        func shoot() async throws -> Shot {
            let late = Task {
                try await Task.sleep(for: wait)
                finish(.failure(CardCaptureError(words: "\(self.what) took too long to come. Check the connection and try again.")))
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
                                        CardCaptureError(words: "\(self.what) could not be drawn. Check the connection and try again.")))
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

    /// Every symbol a picture needs, drawn before it is: a picture drawn once has no later frame for one to arrive in.
    static func symbols(_ still: MapStore, scale: Double) async -> [SymbolSpec: RenderedSymbol] {
        let units = still.lz.scene.units.compactMap { u in
            u.sidc.map { SymbolSpec(sidc: $0, uniqueDesignation: u.uniqueDesignation, higherFormation: u.higherFormation) }
        }
        var drawn: [SymbolSpec: RenderedSymbol] = [:]
        for spec in Set(units + still.threats.pins.map { SymbolSpec(sidc: $0.sidc) }) {
            if case .drawn(let symbol) = await SymbolRenderer.shared.render(spec, scale: scale) { drawn[spec] = symbol }
        }
        return drawn
    }

    /// Puts NAIP's image over the base and the map's own layers over both, once the snapshot's style has loaded.
    @MainActor final class Dresser: NSObject, @MainActor MLNMapSnapshotterDelegate {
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
