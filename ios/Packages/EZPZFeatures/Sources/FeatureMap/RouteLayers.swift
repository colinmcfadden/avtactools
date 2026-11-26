import CoreMap
import CoreModel
import DesignSystem
import Foundation
import MapLibre
import SwiftUI
import UIKit

/// The open set of routes on MapLibre (Android's `RouteOverlay`): each route one line through every point in its colour over a dark
/// edge, heavier when it is the one worked on, its shaping points as small dots, and a route being drawn as a dashed white line with a
/// dot at each point. The named points' shapes and names are `RouteOverlay`, projected from the same scene.
extension MapLibreMap.Coordinator {
    func installRoutes(in style: MLNStyle) {
        let source = MLNShapeSource(identifier: "routes", shape: nil, options: nil)
        style.addSource(source)
        routeSource = source
        drawnRoutes = nil
        func role(_ value: String) -> NSPredicate { NSPredicate(format: "role == %@", value) }
        func constant(_ value: Any) -> NSExpression { NSExpression(forConstantValue: value) }
        let routeColor = NSExpression(format: "CAST(color, 'UIColor')")

        let edge = MLNLineStyleLayer(identifier: "route-edge", source: source)
        edge.predicate = role("route")
        edge.lineColor = constant(UIColor(white: 0.05, alpha: 0.75))
        edge.lineWidth = NSExpression(format: "TERNARY(selected == YES, 8, 6)")
        edge.lineJoin = constant("round")
        edge.lineCap = constant("round")
        style.addLayer(edge)
        let line = MLNLineStyleLayer(identifier: "route-line", source: source)
        line.predicate = role("route")
        line.lineColor = routeColor
        line.lineWidth = NSExpression(format: "TERNARY(selected == YES, 5, 3.5)")
        line.lineJoin = constant("round")
        line.lineCap = constant("round")
        style.addLayer(line)
        let shape = MLNCircleStyleLayer(identifier: "route-shape", source: source)
        shape.predicate = role("shape")
        shape.circleRadius = NSExpression(format: "TERNARY(selected == YES, 6, 4)")
        shape.circleColor = constant(UIColor.white)
        shape.circleStrokeColor = NSExpression(
            format: "TERNARY(selected == YES, %@, CAST(color, 'UIColor'))", UIColor(red: 1, green: 0.69, blue: 0.13, alpha: 1))
        shape.circleStrokeWidth = constant(2)
        style.addLayer(shape)
        let draft = MLNLineStyleLayer(identifier: "route-draft", source: source)
        draft.predicate = role("draft")
        draft.lineColor = constant(UIColor.white)
        draft.lineWidth = constant(3)
        draft.lineDashPattern = constant([2, 1.5])
        style.addLayer(draft)
        let vertex = MLNCircleStyleLayer(identifier: "route-draft-vertex", source: source)
        vertex.predicate = role("draft-vertex")
        vertex.circleRadius = constant(5)
        vertex.circleColor = constant(UIColor.white)
        vertex.circleStrokeColor = constant(UIColor.black)
        vertex.circleStrokeWidth = constant(1.5)
        style.addLayer(vertex)
        store.routesChanged = { [weak self] in self?.showRoutes($0) }
        showRoutes(store.routes)
    }

    /// Hands MapLibre the routes when they changed.
    func showRoutes(_ scene: RouteScene) {
        guard let routeSource, drawnRoutes != scene else { return }
        drawnRoutes = scene
        routeSource.shape = try? MLNShape(data: Data(scene.geoJson().utf8), encoding: String.Encoding.utf8.rawValue)
    }
}

/// The named points of the open set of routes, over the map: each its AMPS type's shape in the route's colour on a white edge (a square
/// for an IP point, the SP and the RP; a triangle for the target; a circle for a checkpoint), larger and ringed in amber when held, with
/// its name beside it, as the web draws them. It takes no touches: the map hit-tests the scene.
public struct RouteOverlay: View {
    let store: MapStore

    public init(store: MapStore) { self.store = store }

    public var body: some View {
        let _ = store.drawn
        let scene = store.routes
        ZStack(alignment: .topLeading) {
            ForEach(Array(scene.labelled.enumerated()), id: \.offset) { _, item in
                if let p = store.point(of: item.pin.at) {
                    let side: CGFloat = item.pin.selected ? 18 : 14
                    PinShapeView(shape: item.pin.shape, color: Color(hexRGB: item.route.color) ?? .gray, held: item.pin.selected)
                        .frame(width: side, height: side)
                        .position(p)
                    if !item.pin.name.isEmpty {
                        MapWords(item.pin.name, bold: item.route.selected).fixedSize().position(x: p.x, y: p.y - side / 2 - 11)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A named point's picture: its shape filled with the route's colour, on a white edge over a thin dark one; amber when held.
struct PinShapeView: View {
    let shape: PinShape
    let color: Color
    let held: Bool

    var body: some View {
        let edge = held ? Color(red: 1, green: 0.69, blue: 0.13) : .white
        ZStack {
            outline.fill(color)
            outline.stroke(Color.black.opacity(0.7), lineWidth: 4)
            outline.stroke(edge, lineWidth: 2.5)
        }
    }

    private var outline: AnyShape {
        switch shape {
        case .square: AnyShape(Rectangle())
        case .triangle: AnyShape(Triangle())
        case .circle: AnyShape(Circle())
        }
    }

    private struct Triangle: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
            return p
        }
    }
}
