import CoreMap
import CoreModel
import CoreSymbols
import Foundation
import MapLibre
import SwiftUI
import UIKit

/// The threats on MapLibre (Android's `ThreatOverlay`): each radar's terrain mask as a picture on its box, then the range rings over them,
/// engagement solid red and detection dashed amber. Under everything planned, over the overlays brought in.
extension MapLibreMap.Coordinator {
    func installThreats(in style: MLNStyle) {
        let source = MLNShapeSource(identifier: "threat-rings", shape: nil, options: nil)
        style.addSource(source)
        threatSource = source
        drawnThreats = nil
        drawnMasks = []
        for dashed in [true, false] {
            let line = MLNLineStyleLayer(identifier: dashed ? "threat-ring-dashed" : "threat-ring", source: source)
            line.predicate = NSPredicate(format: "dashed == %@", NSNumber(value: dashed))
            line.lineColor = NSExpression(format: "CAST(color, 'UIColor')")
            line.lineWidth = NSExpression(forConstantValue: 1.5)
            line.lineOpacity = NSExpression(forConstantValue: 0.9)
            if dashed { line.lineDashPattern = NSExpression(forConstantValue: [4, 3]) }
            style.addLayer(line)
        }
        store.threatsChanged = { [weak self] in self?.showThreats($0) }
        showThreats(store.threats)
    }

    func showThreats(_ scene: ThreatScene) {
        guard let threatSource, let style = loadedStyle, drawnThreats != scene else { return }
        if drawnThreats?.rings != scene.rings {
            threatSource.shape = try? MLNShape(data: Data(scene.ringsGeoJson().utf8), encoding: String.Encoding.utf8.rawValue)
        }
        drawnThreats = scene
        // A mask is a picture of hundreds of kilobytes: only one that is new or gone is touched, never all of them as a threat is dragged.
        for mask in drawnMasks where !scene.masks.contains(mask) {
            if let layer = style.layer(withIdentifier: "threat-mask-\(mask.id)") { style.removeLayer(layer) }
            if let source = style.source(withIdentifier: "threat-mask-\(mask.id)") { style.removeSource(source) }
        }
        let standing = drawnMasks.filter { scene.masks.contains($0) }
        drawnMasks = standing
        guard let below = style.layer(withIdentifier: "threat-ring-dashed") else { return }
        for mask in scene.masks where !standing.contains(mask) {
            guard let png = mask.image.png, let image = UIImage(data: png) else { continue }
            let quad = MLNCoordinateQuad(
                topLeft: CLLocationCoordinate2D(latitude: mask.image.north, longitude: mask.image.west),
                bottomLeft: CLLocationCoordinate2D(latitude: mask.image.south, longitude: mask.image.west),
                bottomRight: CLLocationCoordinate2D(latitude: mask.image.south, longitude: mask.image.east),
                topRight: CLLocationCoordinate2D(latitude: mask.image.north, longitude: mask.image.east))
            let source = MLNImageSource(identifier: "threat-mask-\(mask.id)", coordinateQuad: quad, image: image)
            style.addSource(source)
            // The bands' colours and transparency are in the picture already.
            let layer = MLNRasterStyleLayer(identifier: "threat-mask-\(mask.id)", source: source)
            layer.rasterFadeDuration = NSExpression(forConstantValue: 0)
            style.insertLayer(layer, below: below)
            drawnMasks.append(mask)
        }
    }
}

/// Each threat's MIL-STD symbol over the map with its name beside it (Android's `ThreatLabelsLayer`): a diamond in the hostile colour
/// while the symbol is drawn, or for one that cannot be, so a threat is never missing. It takes no touches: the map hit-tests the scene.
public struct ThreatOverlay: View {
    let store: MapStore

    public init(store: MapStore) { self.store = store }

    public var body: some View {
        let _ = store.drawn
        ZStack(alignment: .topLeading) {
            ForEach(store.threats.pins) { pin in
                if let p = store.near(pin.at) { ThreatMarker(pin: pin, at: p) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ThreatMarker: View {
    let pin: ThreatScene.Pin
    let at: CGPoint
    @State private var drawn: RenderedSymbol?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.stillSymbols) private var still

    var body: some View {
        ZStack(alignment: .topLeading) {
            if pin.held {
                Circle().stroke(Color(red: 1, green: 0xC1 / 255, blue: 0x07 / 255), lineWidth: 3).frame(width: 48, height: 48).position(at)
            }
            if let drawn = drawn ?? still[SymbolSpec(sidc: pin.sidc)] {
                Image(decorative: drawn.image, scale: drawn.scale)
                    .resizable()
                    .frame(width: drawn.width, height: drawn.height)
                    .position(x: at.x + drawn.width / 2 - drawn.anchorX, y: at.y + drawn.height / 2 - drawn.anchorY)
            } else {
                Rectangle().fill(Color(red: 0xEF / 255, green: 0x44 / 255, blue: 0x44 / 255))
                    .overlay(Rectangle().stroke(.white, lineWidth: 2))
                    .frame(width: 14, height: 14)
                    .rotationEffect(.degrees(45))
                    .position(at)
            }
            MapWords(pin.name, bold: pin.held)
                // Beside the symbol, from the point where its words begin.
                .alignmentGuide(.leading) { _ in -(at.x + 20) }
                .alignmentGuide(.top) { _ in -(at.y - 20) }
        }
        .task(id: pin.sidc) {
            // A symbol of the last code never stands for the new one.
            drawn = nil
            if case .drawn(let symbol) = await SymbolRenderer.shared.render(SymbolSpec(sidc: pin.sidc), scale: displayScale) {
                drawn = symbol
            }
        }
    }
}
