import CoreMap
import CoreModel
import Foundation
import MapLibre
import UIKit

/// The open LZ/PZ on MapLibre (Android's `DiagramOverlay`): the slope raster over the base map and the grid, its contours, then the
/// boundary, a boundary drawn by hand or being drawn, the sectors, the keep-out ring, the separation lines, the PZ markers' lines, the
/// backstops, the measurement line and the target, each a layer choosing its features by `role`. What is drawn over them as pictures and words (aircraft,
/// doghouses, units, arrows) is `LzOverlay`, projected from the same scene.
extension MapLibreMap.Coordinator {
    func installLz(in style: MLNStyle) {
        let lz = MLNShapeSource(identifier: "lz", shape: nil, options: nil)
        let contours = MLNShapeSource(identifier: "lz-contours", shape: nil, options: nil)
        style.addSource(lz)
        style.addSource(contours)
        lzSource = lz
        contourSource = contours
        slopeSource = nil
        slopeLayer = nil
        drawnLz = nil
        drawnSlope = nil

        func role(_ value: String) -> NSPredicate { NSPredicate(format: "role == %@", value) }
        func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSExpression {
            NSExpression(
                forConstantValue: UIColor(
                    red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
                    alpha: alpha))
        }
        func constant(_ value: Any) -> NSExpression { NSExpression(forConstantValue: value) }

        let contourHalo = MLNLineStyleLayer(identifier: "lz-contour-halo", source: contours)
        contourHalo.lineColor = color(0xFFFFFF)
        contourHalo.lineOpacity = NSExpression(format: "TERNARY(inside == YES, 0.55, 0.25)")
        contourHalo.lineWidth = NSExpression(format: "TERNARY(major == YES, 4.5, 3)")
        style.addLayer(contourHalo)
        let contour = MLNLineStyleLayer(identifier: "lz-contour", source: contours)
        contour.lineColor = color(0x121212)
        contour.lineOpacity = NSExpression(format: "TERNARY(inside == YES, 0.9, 0.4)")
        contour.lineWidth = NSExpression(format: "TERNARY(major == YES, 2, 1)")
        style.addLayer(contour)

        let fill = MLNFillStyleLayer(identifier: "lz-boundary-fill", source: lz)
        fill.predicate = role("boundary")
        fill.fillColor = color(0xFFB020)
        fill.fillOpacity = constant(0.12)
        style.addLayer(fill)
        let outline = MLNLineStyleLayer(identifier: "lz-boundary", source: lz)
        outline.predicate = role("boundary")
        outline.lineColor = color(0xFFB020)
        outline.lineWidth = constant(3)
        outline.lineJoin = constant("round")
        style.addLayer(outline)
        let drawn = MLNLineStyleLayer(identifier: "lz-drawn", source: lz)
        drawn.predicate = role("drawn")
        drawn.lineColor = color(0xFFFFFF)
        drawn.lineWidth = constant(2.5)
        drawn.lineDashPattern = constant([2, 2])
        style.addLayer(drawn)

        let sectorFill = MLNFillStyleLayer(identifier: "lz-sector-fill", source: lz)
        sectorFill.predicate = role("sector")
        sectorFill.fillColor = color(0x9370DB)
        sectorFill.fillOpacity = constant(0.2)
        style.addLayer(sectorFill)
        let sectorLine = MLNLineStyleLayer(identifier: "lz-sector-line", source: lz)
        sectorLine.predicate = role("sector")
        sectorLine.lineColor = color(0x9370DB)
        sectorLine.lineWidth = NSExpression(format: "TERNARY(selected == YES, 3, 1.5)")
        style.addLayer(sectorLine)

        let ring = MLNLineStyleLayer(identifier: "lz-ring", source: lz)
        ring.predicate = role("ring")
        ring.lineColor = color(0xFFB020, 0.9)
        ring.lineWidth = constant(1.5)
        ring.lineDashPattern = constant([3, 3])
        style.addLayer(ring)
        let sep = MLNLineStyleLayer(identifier: "lz-separation", source: lz)
        sep.predicate = role("sep")
        sep.lineColor = NSExpression(
            format: "TERNARY(violating == YES, %@, %@)", UIColor(red: 0xDC / 255, green: 0x26 / 255, blue: 0x26 / 255, alpha: 0.9),
            UIColor(red: 0x9C / 255, green: 0xA3 / 255, blue: 0xAF / 255, alpha: 0.8))
        sep.lineWidth = NSExpression(format: "TERNARY(violating == YES, 2.5, 2)")
        sep.lineDashPattern = constant([3, 3])
        style.addLayer(sep)

        let pzCasing = MLNLineStyleLayer(identifier: "lz-pz-casing", source: lz)
        pzCasing.predicate = role("pz")
        pzCasing.lineColor = color(0x000000, 0.7)
        pzCasing.lineWidth = constant(8)
        pzCasing.lineCap = constant("round")
        style.addLayer(pzCasing)
        let pz = MLNLineStyleLayer(identifier: "lz-pz", source: lz)
        pz.predicate = role("pz")
        pz.lineColor = color(0x2F5BFF, 0.6)
        pz.lineWidth = constant(5)
        pz.lineCap = constant("round")
        style.addLayer(pz)

        // The web's backstop: red dashes outlined in white, both square-capped on one pattern of 7 and 10 points (MapLibre counts a
        // dash in line widths, so each width has its own numbers), so the white goes round each dash's ends as well as its sides.
        let backstopCasing = MLNLineStyleLayer(identifier: "lz-backstop-casing", source: lz)
        backstopCasing.predicate = role("backstop")
        backstopCasing.lineColor = color(0xFFFFFF)
        backstopCasing.lineWidth = constant(5)
        backstopCasing.lineDashPattern = constant([7.0 / 5, 10.0 / 5])
        backstopCasing.lineCap = constant("square")
        style.addLayer(backstopCasing)
        let backstop = MLNLineStyleLayer(identifier: "lz-backstop", source: lz)
        backstop.predicate = role("backstop")
        backstop.lineColor = color(0xE60000)
        backstop.lineWidth = constant(3)
        backstop.lineDashPattern = constant([7.0 / 3, 10.0 / 3])
        backstop.lineCap = constant("square")
        style.addLayer(backstop)
        let backstopVertex = MLNCircleStyleLayer(identifier: "lz-backstop-vertex", source: lz)
        backstopVertex.predicate = role("backstop-vertex")
        backstopVertex.circleRadius = constant(4)
        backstopVertex.circleColor = color(0xE60000)
        backstopVertex.circleStrokeColor = color(0xFFFFFF)
        backstopVertex.circleStrokeWidth = constant(2)
        style.addLayer(backstopVertex)

        // The LZ's measurement line: the web's orange, two points wide, dashed five and five.
        let measure = MLNLineStyleLayer(identifier: "lz-measure", source: lz)
        measure.predicate = role("measure")
        measure.lineColor = color(0xFF8C00)
        measure.lineWidth = constant(2)
        measure.lineDashPattern = constant([2.5, 2.5])
        style.addLayer(measure)

        let vertex = MLNCircleStyleLayer(identifier: "lz-vertex", source: lz)
        vertex.predicate = role("vertex")
        vertex.circleRadius = constant(5)
        vertex.circleColor = color(0xFFFFFF)
        vertex.circleStrokeColor = color(0x111827)
        vertex.circleStrokeWidth = constant(2)
        style.addLayer(vertex)
        let corner = MLNCircleStyleLayer(identifier: "lz-corner", source: lz)
        corner.predicate = role("corner")
        corner.circleRadius = NSExpression(format: "TERNARY(held == YES, 9, 4.5)")
        corner.circleColor = color(0xFFFFFF)
        corner.circleStrokeColor = NSExpression(
            format: "TERNARY(held == YES, %@, %@)", UIColor(red: 0xF5 / 255, green: 0x9E / 255, blue: 0x0B / 255, alpha: 1),
            UIColor(red: 0x37 / 255, green: 0x41 / 255, blue: 0x51 / 255, alpha: 1))
        corner.circleStrokeWidth = NSExpression(format: "TERNARY(held == YES, 3, 1.5)")
        style.addLayer(corner)
        let target = MLNCircleStyleLayer(identifier: "lz-target", source: lz)
        target.predicate = role("target")
        target.circleRadius = constant(6)
        target.circleColor = color(0xEB5757)
        target.circleStrokeColor = color(0xFFFFFF)
        target.circleStrokeWidth = constant(2)
        style.addLayer(target)
        showLz(store.lz)
    }

    /// Hands MapLibre what changed of the scene: the vector part, the contours, the raster and its opacity, each only when it changed.
    func showLz(_ content: LzMapContent) {
        guard let lzSource, let style = view?.style else { return }
        let previous = drawnLz
        drawnLz = content
        if previous?.scene != content.scene {
            lzSource.shape = try? MLNShape(data: Data(content.scene.geoJson().utf8), encoding: String.Encoding.utf8.rawValue)
        }
        let slope = content.slopeShown ? content.scene.slope : nil
        if drawnSlope != .some(slope) {
            drawnSlope = .some(slope)
            showSlope(slope, in: style)
        }
        slopeLayer?.rasterOpacity = NSExpression(forConstantValue: Double(content.slopeOpacity) / 100)
        if let contourSource {
            let json = slope?.contourGeoJson() ?? SlopeImage.noContours
            contourSource.shape = try? MLNShape(data: Data(json.utf8), encoding: String.Encoding.utf8.rawValue)
        }
    }

    /// The raster laid on its box, under the contours: a new image source for each new raster (MapLibre takes an image whole).
    private func showSlope(_ slope: SlopeImage?, in style: MLNStyle) {
        if let slopeLayer { style.removeLayer(slopeLayer) }
        if let slopeSource { style.removeSource(slopeSource) }
        slopeLayer = nil
        slopeSource = nil
        guard let slope, let png = slope.png, let image = UIImage(data: png) else { return }
        let quad = MLNCoordinateQuad(
            topLeft: CLLocationCoordinate2D(latitude: slope.north, longitude: slope.west),
            bottomLeft: CLLocationCoordinate2D(latitude: slope.south, longitude: slope.west),
            bottomRight: CLLocationCoordinate2D(latitude: slope.south, longitude: slope.east),
            topRight: CLLocationCoordinate2D(latitude: slope.north, longitude: slope.east))
        let source = MLNImageSource(identifier: "lz-slope", coordinateQuad: quad, image: image)
        style.addSource(source)
        let layer = MLNRasterStyleLayer(identifier: "lz-slope", source: source)
        layer.rasterFadeDuration = NSExpression(forConstantValue: 0)
        if let below = style.layer(withIdentifier: "lz-contour-halo") {
            style.insertLayer(layer, below: below)
        } else {
            style.addLayer(layer)
        }
        slopeSource = source
        slopeLayer = layer
    }
}
