import CoreGeo
import CoreMap
import CoreModel
import Foundation
import MapLibre
import SwiftUI
import UIKit

/// MapLibre's view, for SwiftUI: the base map `store` chose, the MGRS grid's lines over it, and the camera told back to the store as
/// it moves. One per window, moved between the frames rather than made again (Android's movable-content lesson: a map made twice adds
/// its sources twice and flies back to the launch's camera).
public struct MapLibreMap: UIViewRepresentable {
    let store: MapStore
    /// A tap on the map that MapLibre took as a single tap (never a double-tap zoom), where it landed.
    let onTap: (LatLon) -> Void

    public init(store: MapStore, onTap: @escaping (LatLon) -> Void = { _ in }) {
        self.store = store
        self.onTap = onTap
    }

    public func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    public func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero)
        let coordinator = context.coordinator
        view.delegate = coordinator
        view.backgroundColor = UIColor(red: 0x09 / 255, green: 0x21 / 255, blue: 0x37 / 255, alpha: 1)
        // The frame draws its own north button and scale is not wanted; the attribution stays, as Mapbox's terms ask.
        view.compassView.compassVisibility = .hidden
        view.logoView.isHidden = true
        // At the top of the map that shows (under the row, beside the iPad's sidebar): at the foot, the readout covered it at large
        // text. MapLibre places it inside the content inset, and the grid's labels keep off it (`MapStore.settleGrid`).
        view.attributionButtonPosition = .topLeft
        view.allowsTilting = false
        // The padding is the frame's alone. Left on, MapLibre sets it to the safe area itself and the middle it reports (the
        // readout, where things are put) is no longer the crosshair's (AGENTS.md §17, *The map*).
        view.automaticallyAdjustsContentInset = false
        view.contentInset = store.padding.edgeInsets
        if let camera = CameraMemory.load() {
            view.setCenter(
                CLLocationCoordinate2D(latitude: camera.lat, longitude: camera.lon), zoomLevel: camera.zoom, animated: false)
        } else {
            view.setCenter(CLLocationCoordinate2D(latitude: 34.7, longitude: -84.4), zoomLevel: 9, animated: false)
        }

        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        // A tap is the frame's only once it cannot be the first of a double tap (MapLibre's zoom): Android's onSingleTapConfirmed.
        for case let other as UITapGestureRecognizer in view.gestureRecognizers ?? [] where other.numberOfTapsRequired == 2 {
            tap.require(toFail: other)
            coordinator.doubleTaps.append(other)
        }
        // MapLibre's quick zoom (a tap, then touch and drag) would take the second of two quick taps too.
        for case let other as UILongPressGestureRecognizer in view.gestureRecognizers ?? [] where other.numberOfTapsRequired >= 1 {
            coordinator.doubleTaps.append(other)
        }
        tap.delegate = coordinator
        view.addGestureRecognizer(tap)
        // While taps are a drawing's (corners, a backstop's line, a tool's mode) each lands at once: two quick ones are two points,
        // not a zoom, so MapLibre's double tap is off meanwhile and this one waits for nothing.
        let drawTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        drawTap.delegate = coordinator
        view.addGestureRecognizer(drawTap)
        coordinator.singleTap = tap
        coordinator.drawTap = drawTap
        let press = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.pressed(_:)))
        view.addGestureRecognizer(press)
        // Apple Pencil draws a boundary's corners while one is being drawn; a finger still pans the map.
        let pencil = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pencilMoved(_:)))
        pencil.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pencil.delegate = coordinator
        view.addGestureRecognizer(pencil)

        coordinator.view = view
        coordinator.onTap = onTap
        store.view = view
        store.gridLines = { [weak coordinator] grid in coordinator?.showGrid(grid) }
        coordinator.applyStyle()
        return view
    }

    public func updateUIView(_ view: MLNMapView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.applyStyle()
        // Read here so a new padding updates the view: the frame may set it before the view exists.
        context.coordinator.applyPadding(store.padding)
        context.coordinator.showLz(store.lz)
        context.coordinator.showRoutes(store.routes)
        context.coordinator.showPoints(store.points)
        context.coordinator.showOverlays(store.overlays)
        context.coordinator.showThreats(store.threats)
    }

    @MainActor
    public final class Coordinator: NSObject, @MainActor MLNMapViewDelegate, @MainActor UIGestureRecognizerDelegate {
        let store: MapStore
        weak var view: MLNMapView?
        var onTap: (LatLon) -> Void = { _ in }
        private var drawnStyle: String?
        private var drawnURL: URL?
        private var styleGeneration = 0
        private var gridSource: MLNShapeSource?
        private var lastGrid: GridResult = .empty
        private var movingByHand = false
        // The open LZ/PZ's layers (LzLayers.swift).
        var lzSource: MLNShapeSource?
        var contourSource: MLNShapeSource?
        var slopeSource: MLNImageSource?
        var slopeLayer: MLNRasterStyleLayer?
        var drawnLz: LzMapContent?
        var routeSource: MLNShapeSource?
        var drawnRoutes: RouteScene?
        var pointSource: MLNShapeSource?
        var drawnPoints: PointScene?
        var overlaySource: MLNShapeSource?
        var drawnOverlays: OverlayScene?
        var pictureIds: [String] = []
        // The threats' rings and masks (ThreatLayers.swift).
        var threatSource: MLNShapeSource?
        var drawnThreats: ThreatScene?
        var drawnMasks: [ThreatScene.Mask] = []
        /// The style the layers are in, the map's or a card's (`CardCapture`).
        weak var loadedStyle: MLNStyle?
        var drawnSlope: SlopeImage??
        var doubleTaps: [UIGestureRecognizer] = []
        weak var singleTap: UIGestureRecognizer?
        weak var drawTap: UIGestureRecognizer?

        init(store: MapStore) { self.store = store }

        /// The camera's padding, eased to so what is under the crosshair stays under it; at once before the view has a size.
        func applyPadding(_ padding: MapInsets) {
            guard let view, view.contentInset != padding.edgeInsets else { return }
            // MapLibre keeps the map where it is and moves its middle under the crosshair, telling no region change: the readout
            // and the grid's covered strip are worked out again here.
            view.setContentInset(padding.edgeInsets, animated: view.bounds.height > 0) { [weak self] in
                self?.store.cameraMoved(byHand: false)
                self?.store.settleGrid()
            }
            store.cameraMoved(byHand: false)
            if let flight = store.flight, flight.asked.timeIntervalSinceNow > -1 { flight.go(view) }
        }

        /// Sets the style document when the base map (or what it is drawn from: the token, the charts) changed. Written to a file in
        /// the caches, since MapLibre iOS takes a style by URL.
        func applyStyle() {
            guard let view else { return }
            let style = store.style
            let json = MapStyles.styleJson(style, density: view.traitCollection.displayScale)
            guard json != drawnStyle else { return }
            drawnStyle = json
            // A new name for each document: MapLibre does not load a URL it already shows again.
            styleGeneration += 1
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ezpz-style-\(styleGeneration).json")
            if let previous = drawnURL { try? FileManager.default.removeItem(at: previous) }
            drawnURL = url
            do {
                try Data(json.utf8).write(to: url, options: .atomic)
                view.styleURL = url
            } catch {
                store.toast = "The map could not be drawn."
            }
        }

        public func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            installGrid(in: style)
            installPlan(in: style)
            store.cameraMoved(byHand: false)
            store.settleGrid()
        }

        /// Everything planned, from the overlays brought in up to the local points: the map's, and an LZ card's.
        func installPlan(in style: MLNStyle) {
            loadedStyle = style
            installOverlays(in: style)
            installThreats(in: style)
            installLz(in: style)
            installRoutes(in: style)
            installPoints(in: style)
        }

        public func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            movingByHand = !reason.isDisjoint(with: [.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut])
        }

        public func mapViewRegionIsChanging(_ mapView: MLNMapView) { store.cameraMoved(byHand: movingByHand) }

        public func mapView(_ mapView: MLNMapView, regionDidChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            store.cameraMoved(byHand: movingByHand)
            store.settleGrid()
            CameraMemory.save(mapView)
        }

        public func mapView(_ mapView: MLNMapView, didChange mode: MLNUserTrackingMode, animated: Bool) {
            if mode == .none { store.trackingStopped() }
        }

        public func mapView(_ mapView: MLNMapView, didFailToLocateUserWithError error: any Error) {
            store.locationFailed("Your position is not available. Location may be off for EZ/PZ in Settings.")
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            guard let view, recognizer.state == .ended else { return }
            let tap = mapTap(recognizer.location(in: view), view)
            if store.interaction?.mapTapped(tap) == true { return }
            onTap(tap.at)
        }

        /// A tap or a press as the interaction reads it.
        private func mapTap(_ point: CGPoint, _ view: MLNMapView) -> MapTap {
            let at = view.convert(point, toCoordinateFrom: view)
            return MapTap(
                at: LatLon(lat: at.latitude, lon: at.longitude), point: ScreenPoint(x: point.x, y: point.y), zoom: view.zoomLevel
            ) { [weak view] p in
                guard let view else { return nil }
                let s = view.convert(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), toPointTo: view)
                return s.x.isFinite && s.y.isFinite ? ScreenPoint(x: s.x, y: s.y) : nil
            }
        }

        private var dragging = false
        private var pencilFrom: CGPoint?

        /// The Pencil's stroke: a corner where it touched down and another each time it has moved 24 pt on, while a boundary is drawn.
        @objc func pencilMoved(_ recognizer: UIPanGestureRecognizer) {
            guard let view else { return }
            let point = recognizer.location(in: view)
            switch recognizer.state {
            case .began:
                pencilFrom = point
                view.isScrollEnabled = false
                store.interaction?.mapPencil(mapTap(point, view))
            case .changed:
                if let from = pencilFrom, hypot(point.x - from.x, point.y - from.y) >= 24 {
                    pencilFrom = point
                    store.interaction?.mapPencil(mapTap(point, view))
                }
            default:
                pencilFrom = nil
                view.isScrollEnabled = true
            }
        }

        public func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            let drawing = store.interaction?.takesTaps == true
            if recognizer === singleTap { return !drawing }
            if recognizer === drawTap { return drawing }
            if recognizer is UIPanGestureRecognizer { return store.interaction?.takesPencil == true }
            return true
        }

        /// Each touch: MapLibre's double-tap and quick zoom are on only while taps are not a drawing's.
        public func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let drawing = store.interaction?.takesTaps == true
            for other in doubleTaps where other.isEnabled == drawing { other.isEnabled = !drawing }
            return true
        }

        @objc func pressed(_ recognizer: UILongPressGestureRecognizer) {
            guard let view else { return }
            // A press on something that can be picked up moves it until the finger lifts, and the map does not pan meanwhile.
            switch recognizer.state {
            case .began:
                if store.interaction?.mapPressed(mapTap(recognizer.location(in: view), view)) == true {
                    dragging = true
                    view.isScrollEnabled = false
                    UISelectionFeedbackGenerator().selectionChanged()
                    return
                }
            case .changed:
                if dragging { store.interaction?.mapDragged(mapTap(recognizer.location(in: view), view)) }
                return
            case .ended, .cancelled, .failed:
                if dragging {
                    dragging = false
                    view.isScrollEnabled = true
                    store.interaction?.mapDragEnded()
                }
                return
            default: return
            }
            let point = recognizer.location(in: view)
            let at = view.convert(point, toCoordinateFrom: view)
            // The map repeats the world across the date line: a longitude past ±180 is the same place.
            var lon = at.longitude.truncatingRemainder(dividingBy: 360)
            if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            store.pressed = MapPress(at: LatLon(lat: at.latitude, lon: lon), point: point)
        }

        // -- The MGRS grid's lines ---------------------------------------------------------------------------------

        /// The grid's lines directly above the base map, under everything else (Android's `MgrsGridOverlay`, the web's mgrsGrid.css):
        /// halos, then lines, finest first and zone boundaries last; light lines on a thin dark halo, never a colour.
        private func installGrid(in style: MLNStyle) {
            let source = MLNShapeSource(identifier: "mgrs-grid", shape: nil, options: nil)
            style.addSource(source)
            gridSource = source
            var below = style.layer(withIdentifier: "base")
            func add(_ layer: MLNStyleLayer) {
                if let below { style.insertLayer(layer, above: below) } else { style.insertLayer(layer, at: 0) }
                below = layer
            }
            for kind in Self.kinds {
                let halo = line("mgrs-grid-halo-\(kind)", kind, source)
                halo.lineColor = NSExpression(forConstantValue: UIColor.black.withAlphaComponent(kind == "zone" ? 0.6 : 0.45))
                halo.lineWidth = NSExpression(forConstantValue: Self.haloWidths[kind]!)
                add(halo)
            }
            for kind in Self.kinds {
                let layer = line("mgrs-grid-line-\(kind)", kind, source)
                layer.lineColor = NSExpression(forConstantValue: UIColor.white.withAlphaComponent(Self.lineAlpha[kind]!))
                layer.lineWidth = NSExpression(forConstantValue: Self.lineWidths[kind]!)
                // Dashes are measured in line widths: the web's 12 px dash and 6 px gap at 2.5 px wide.
                if kind == "zone" { layer.lineDashPattern = NSExpression(forConstantValue: [12.0 / 2.5, 6.0 / 2.5]) }
                add(layer)
            }
            showGrid(lastGrid)
        }

        private func line(_ id: String, _ kind: String, _ source: MLNSource) -> MLNLineStyleLayer {
            let layer = MLNLineStyleLayer(identifier: id, source: source)
            layer.predicate = NSPredicate(format: "kind == %@", kind)
            layer.lineJoin = NSExpression(forConstantValue: "round")
            layer.lineCap = NSExpression(forConstantValue: "butt")
            return layer
        }

        func showGrid(_ grid: GridResult) {
            lastGrid = grid
            guard let gridSource else { return }
            let json = MgrsGridScene.geoJson(grid)
            gridSource.shape = try? MLNShape(data: Data(json.utf8), encoding: String.Encoding.utf8.rawValue)
        }

        private static let kinds = ["minor", "major", "zone"]
        private static let haloWidths: [String: Double] = ["minor": 3, "major": 4, "zone": 5]
        private static let lineWidths: [String: Double] = ["minor": 1, "major": 1.75, "zone": 2.5]
        private static let lineAlpha: [String: CGFloat] = ["minor": 0.85, "major": 0.92, "zone": 1]
    }
}

/// Where the person was looking, kept on the device only (never a position of theirs: the camera), so a launch opens there.
enum CameraMemory {
    struct Saved {
        let lat: Double
        let lon: Double
        let zoom: Double
    }

    private static let key = "ezpz.lastCamera"

    @MainActor static func save(_ view: MLNMapView) {
        let c = view.centerCoordinate
        UserDefaults.standard.set([c.latitude, c.longitude, view.zoomLevel], forKey: key)
    }

    static func load() -> Saved? {
        // Numbers as the app keeps them, or text as a launch argument gives them (`-ezpz.lastCamera "(34.76, -84.38, 13)"`, how a
        // simulator check opens on a place).
        let values = (UserDefaults.standard.array(forKey: key) ?? []).compactMap { value -> Double? in
            (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        }
        guard values.count == 3,
            values.allSatisfy(\.isFinite), abs(values[0]) <= 85, abs(values[1]) <= 180, (0...22).contains(values[2])
        else { return nil }
        return Saved(lat: values[0], lon: values[1], zoom: values[2])
    }
}
