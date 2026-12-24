import CoreMap
import CoreModel
import DesignSystem
import Foundation
import MapLibre
import SwiftUI
import UIKit

/// The local points and the overlays brought in, on MapLibre: the points as dots in their set's colour over everything planned (the
/// held one larger, ringed in amber), the overlays under it all, in the colours their file gave them, and their pictures on their boxes.
extension MapLibreMap.Coordinator {
    func installPoints(in style: MLNStyle) {
        let source = MLNShapeSource(identifier: "local-points", shape: nil, options: nil)
        style.addSource(source)
        pointSource = source
        drawnPoints = nil
        let dot = MLNCircleStyleLayer(identifier: "local-point", source: source)
        dot.circleRadius = NSExpression(format: "TERNARY(held == YES, 8, 5)")
        dot.circleColor = NSExpression(format: "CAST(color, 'UIColor')")
        dot.circleStrokeColor = NSExpression(
            format: "TERNARY(held == YES, %@, %@)", UIColor(red: 1, green: 0.69, blue: 0.13, alpha: 1), UIColor(white: 0.05, alpha: 0.85))
        dot.circleStrokeWidth = NSExpression(format: "TERNARY(held == YES, 3, 1.5)")
        style.addLayer(dot)
        store.pointsChanged = { [weak self] in self?.showPoints($0) }
        showPoints(store.points)
    }

    func showPoints(_ scene: PointScene) {
        guard let pointSource, drawnPoints != scene else { return }
        drawnPoints = scene
        pointSource.shape = try? MLNShape(data: Data(scene.geoJson().utf8), encoding: String.Encoding.utf8.rawValue)
    }

    func installOverlays(in style: MLNStyle) {
        let source = MLNShapeSource(identifier: "overlays", shape: nil, options: nil)
        style.addSource(source)
        overlaySource = source
        drawnOverlays = nil
        pictureIds = []
        let color = NSExpression(format: "CAST(color, 'UIColor')")
        let fill = MLNFillStyleLayer(identifier: "overlay-fill", source: source)
        fill.predicate = NSPredicate(format: "kind == 'polygon' AND filled == YES")
        fill.fillColor = NSExpression(format: "CAST(fillColor, 'UIColor')")
        fill.fillOpacity = NSExpression(forKeyPath: "fillOpacity")
        style.addLayer(fill)
        let line = MLNLineStyleLayer(identifier: "overlay-line", source: source)
        line.predicate = NSPredicate(format: "kind == 'line' OR (kind == 'polygon' AND outlined == YES)")
        line.lineColor = color
        line.lineOpacity = NSExpression(forKeyPath: "opacity")
        line.lineWidth = NSExpression(forKeyPath: "width")
        line.lineJoin = NSExpression(forConstantValue: "round")
        style.addLayer(line)
        let dot = MLNCircleStyleLayer(identifier: "overlay-point", source: source)
        dot.predicate = NSPredicate(format: "kind == 'point'")
        dot.circleRadius = NSExpression(forConstantValue: 5)
        dot.circleColor = color
        dot.circleOpacity = NSExpression(forKeyPath: "opacity")
        dot.circleStrokeColor = NSExpression(forConstantValue: UIColor(white: 0.05, alpha: 0.85))
        dot.circleStrokeWidth = NSExpression(forConstantValue: 1.5)
        style.addLayer(dot)
        store.overlaysChanged = { [weak self] in self?.showOverlays($0) }
        showOverlays(store.overlays)
    }

    func showOverlays(_ scene: OverlayScene) {
        guard let overlaySource, let style = loadedStyle, drawnOverlays != scene else { return }
        drawnOverlays = scene
        overlaySource.shape = try? MLNShape(data: Data(scene.geoJson().utf8), encoding: String.Encoding.utf8.rawValue)
        // The pictures: each a source and a raster layer of its own, under the shapes; the old ones taken away first.
        for id in pictureIds {
            if let layer = style.layer(withIdentifier: "overlay-picture-\(id)") { style.removeLayer(layer) }
            if let source = style.source(withIdentifier: "overlay-picture-\(id)") { style.removeSource(source) }
        }
        pictureIds = []
        guard let below = style.layer(withIdentifier: "overlay-fill") else { return }
        for picture in scene.pictures {
            guard let image = UIImage(data: picture.bytes) else { continue }
            let b = picture.box
            let quad = MLNCoordinateQuad(
                topLeft: CLLocationCoordinate2D(latitude: b.north, longitude: b.west),
                bottomLeft: CLLocationCoordinate2D(latitude: b.south, longitude: b.west),
                bottomRight: CLLocationCoordinate2D(latitude: b.south, longitude: b.east),
                topRight: CLLocationCoordinate2D(latitude: b.north, longitude: b.east))
            let source = MLNImageSource(identifier: "overlay-picture-\(picture.id)", coordinateQuad: quad, image: image)
            style.addSource(source)
            let layer = MLNRasterStyleLayer(identifier: "overlay-picture-\(picture.id)", source: source)
            layer.rasterOpacity = NSExpression(forConstantValue: picture.opacity)
            style.insertLayer(layer, below: below)
            pictureIds.append(picture.id)
        }
    }
}

/// The names of the local points over the map, from MapLibre zoom 11, as Android's `PinLabelsLayer` does. It takes no touches.
public struct PointNamesOverlay: View {
    let store: MapStore

    public init(store: MapStore) { self.store = store }

    public var body: some View {
        let _ = store.drawn
        let middle = store.middle
        let labels =
            if let named = store.namedPoints {
                named.compactMap { pin in store.near(pin.at).map { (pin: pin, at: ScreenPoint(x: $0.x, y: $0.y)) } }
            } else {
                store.points.labelled(zoom: store.camera?.zoom ?? 0, middle: middle) { at in
                    store.point(of: at).map { ScreenPoint(x: $0.x, y: $0.y) }
                }
            }
        ZStack(alignment: .topLeading) {
            ForEach(Array(labels.enumerated()), id: \.offset) { _, item in
                MapWords(item.pin.name, bold: item.pin.held).fixedSize().position(x: item.at.x, y: item.at.y - 16)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
