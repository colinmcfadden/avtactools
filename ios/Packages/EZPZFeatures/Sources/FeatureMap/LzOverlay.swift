import CoreMap
import CoreModel
import CorePlanning
import CoreSymbols
import SwiftUI

/// What is drawn over the map of the open LZ/PZ as pictures and words, projected from the scene's places as the map moves (Android's
/// `GraphicLabelsLayer`, `DoghouseBox`, `UnitMarker` and the aircraft pictures): the aircraft to scale on their points, the doghouse
/// boxes, the units' symbols, the go-arounds and the PZ markers' heads, drawn smaller as the map zooms out (`GraphicScale`), the gaps
/// between rotor tips, the aircraft's names and the halo round what is held. It takes no touches: the map hit-tests the scene.
public struct LzOverlay: View {
    let store: MapStore

    public init(store: MapStore) { self.store = store }

    public var body: some View {
        let _ = store.drawn
        let scene = store.lz.scene
        let zoom = store.zoom
        let bearing = store.camera?.bearingDegrees ?? 0
        // GraphicScale's zooms are Leaflet's: MapLibre's plus one.
        let (scale, hidden) = GraphicScale.scale(zoom: zoom + 1, reference: scene.referenceZoom)
        ZStack(alignment: .topLeading) {
            if !scene.isEmpty {
                ForEach(Array(scene.aircraft.enumerated()), id: \.offset) { _, a in
                    if let p = store.point(of: a.at) {
                        let across = a.diameterM * LzScene.pointsPerMetre(lat: a.at.lat, zoom: zoom)
                        AircraftShape(violating: a.violating)
                            .frame(width: max(across, 6), height: max(across, 6))
                            .rotationEffect(.degrees(a.rotationDeg - bearing))
                            .position(p)
                        if let name = a.name {
                            MapWords(name, bold: true).position(x: p.x, y: p.y + max(across, 6) * 0.62 + 10)
                        }
                    }
                }
                ForEach(Array(scene.separations.enumerated()), id: \.offset) { _, s in
                    if let p = store.point(of: s.middle) {
                        MapWords(s.label, tint: s.violating ? Color(red: 0.86, green: 0.15, blue: 0.15) : nil).position(p)
                    }
                }
                ForEach(Array(scene.pzMarkers.enumerated()), id: \.offset) { _, pz in
                    if let tip = store.point(of: pz.tip) {
                        Image(systemName: "arrowtriangle.up.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(Color(red: 0x2F / 255, green: 0x5B / 255, blue: 1))
                            .shadow(color: .black.opacity(0.8), radius: 1)
                            .rotationEffect(.degrees(LzScene.bearing(pz.anchor, pz.tip) - bearing))
                            .position(tip)
                    }
                    if let anchor = store.point(of: pz.anchor) {
                        Circle().fill(Color(red: 0.86, green: 0.15, blue: 0.15)).overlay(Circle().stroke(.white, lineWidth: 2))
                            .frame(width: 16, height: 16).position(anchor)
                    }
                }
                if !hidden {
                    ForEach(Array(scene.goArounds.enumerated()), id: \.offset) { _, g in
                        if let p = store.point(of: g.at) {
                            Image(systemName: g.direction == "right" ? "arrow.uturn.right" : "arrow.uturn.left")
                                .font(.system(size: 30, weight: .heavy))
                                .foregroundStyle(Color(red: 1, green: 0.84, blue: 0.2))
                                .shadow(color: .black.opacity(0.9), radius: 1.5)
                                .rotationEffect(.degrees(g.rotationDeg - bearing))
                                .scaleEffect(scale)
                                .position(p)
                        }
                    }
                    ForEach(Array(scene.doghouses.enumerated()), id: \.offset) { _, d in
                        if let p = store.point(of: d.at) {
                            DoghouseBoxView(doghouse: d)
                                .rotationEffect(.degrees(d.rotationDeg - bearing))
                                .scaleEffect(scale)
                                .position(p)
                        }
                    }
                    ForEach(Array(scene.units.enumerated()), id: \.offset) { _, u in
                        if let p = store.point(of: u.at) { UnitSymbolView(unit: u, scale: scale, at: p) }
                    }
                }
                ForEach(Array(scene.backstops.enumerated()), id: \.offset) { _, b in
                    if let label = b.label, let p = store.point(of: b.tip) {
                        MapWords(label, tint: Color(red: 0.88, green: 0.11, blue: 0.28)).position(x: p.x, y: p.y - 14)
                    }
                }
                if let held = scene.selectedAt, let p = store.point(of: held) {
                    Circle().stroke(Color(red: 1, green: 0.76, blue: 0.03), lineWidth: 3).frame(width: 60, height: 60).position(p)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A few words over the map on a dark pill that reads over imagery and charts alike.
struct MapWords: View {
    let text: String
    var bold = false
    var tint: Color?
    init(_ text: String, bold: Bool = false, tint: Color? = nil) {
        self.text = text
        self.bold = bold
        self.tint = tint
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: bold ? .bold : .semibold, design: .rounded))
            .dynamicTypeSize(.large)
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background((tint ?? Color(red: 12 / 255, green: 16 / 255, blue: 22 / 255)).opacity(0.78), in: Capsule())
    }
}

/// An aircraft from above, nose up, as big as the frame (its rotor's diameter): the original EZ/PZ helicopter's colours, black with
/// green outlines (red when too close to another). The UH-60's own drawing (Android's `uh60.svg`) is to follow; this is its outline.
struct AircraftShape: View {
    let violating: Bool

    var body: some View {
        Canvas { context, size in
            let d = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let accent = violating ? Color(red: 1, green: 0.23, blue: 0.19) : Color(red: 0x64 / 255, green: 0xF3 / 255, blue: 0x38 / 255)
            let line = max(1, d / 60)
            // The fuselage and the tail boom, nose up.
            var body = Path()
            body.addRoundedRect(
                in: CGRect(x: c.x - d * 0.075, y: c.y - d * 0.36, width: d * 0.15, height: d * 0.52),
                cornerSize: CGSize(width: d * 0.07, height: d * 0.07))
            body.addRect(CGRect(x: c.x - d * 0.025, y: c.y + d * 0.14, width: d * 0.05, height: d * 0.46))
            body.addRect(CGRect(x: c.x - d * 0.11, y: c.y + d * 0.42, width: d * 0.22, height: d * 0.035))
            context.fill(body, with: .color(.black))
            context.stroke(body, with: .color(accent), lineWidth: line)
            // The rotor's ring and blades, in an X.
            let ring = Path(ellipseIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
            context.stroke(ring, with: .color(.black), lineWidth: line * 3)
            context.stroke(ring, with: .color(accent), lineWidth: line * 1.4)
            for angle in [45.0, 135.0] {
                let r = angle * .pi / 180
                var blade = Path()
                blade.move(to: CGPoint(x: c.x - cos(r) * d / 2, y: c.y - sin(r) * d / 2))
                blade.addLine(to: CGPoint(x: c.x + cos(r) * d / 2, y: c.y + sin(r) * d / 2))
                context.stroke(blade, with: .color(.black), lineWidth: line * 3.5)
                context.stroke(blade, with: .color(accent), lineWidth: line * 1.6)
            }
            context.fill(
                Path(ellipseIn: CGRect(x: c.x - line * 2, y: c.y - line * 2, width: line * 4, height: line * 4)), with: .color(accent))
        }
    }
}

/// A doghouse's box, as on an LZ card: black and white in every theme, a peak on the side it points from.
struct DoghouseBoxView: View {
    let doghouse: SceneDoghouse

    var body: some View {
        VStack(spacing: 0) {
            Text(doghouse.label.isEmpty ? " " : doghouse.label).font(.system(size: 10, weight: .bold, design: .monospaced))
            Text("\(doghouse.heading)°").font(.system(size: 13, weight: .heavy, design: .monospaced))
            Text("\(doghouse.minutes)+\(doghouse.seconds)").font(.system(size: 10, weight: .semibold, design: .monospaced))
            Text("\(doghouse.distanceKm) km · \(doghouse.airspeedKts) kt").font(.system(size: 9, weight: .semibold, design: .monospaced))
        }
        .dynamicTypeSize(.large)
        .foregroundStyle(.black)
        .padding(.horizontal, 6)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(DoghouseOutline().fill(.white))
        .overlay(
            DoghouseOutline().stroke(
                doghouse.selected ? Color(red: 1, green: 0.76, blue: 0.03) : .black, lineWidth: doghouse.selected ? 3 : 1.5)
        )
        .fixedSize()
    }
}

struct DoghouseOutline: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + 8))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 8))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// A unit's MIL-STD-2525C symbol, standing on its anchor (milsymbol's, which is not the picture's middle when labels are drawn round
/// it); a plain marker in the affiliation's colour while it draws, or when it cannot be.
struct UnitSymbolView: View {
    let unit: SceneUnit
    let scale: Double
    let at: CGPoint
    @State private var drawn: RenderedSymbol?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let drawn {
                Image(decorative: drawn.image, scale: drawn.scale)
                    .resizable()
                    .frame(width: drawn.width * scale, height: drawn.height * scale)
                    .position(
                        x: at.x + (drawn.width / 2 - drawn.anchorX) * scale, y: at.y + (drawn.height / 2 - drawn.anchorY) * scale)
            } else {
                Image(systemName: "diamond.fill").font(.system(size: 18 * scale)).foregroundStyle(.cyan)
                    .shadow(color: .black, radius: 1).position(at)
            }
        }
        .overlay {
            if unit.selected { EmptyView() }
        }
        .task(id: [unit.sidc ?? "", unit.uniqueDesignation, unit.higherFormation]) {
            guard let sidc = unit.sidc else { return }
            let spec = SymbolSpec(sidc: sidc, uniqueDesignation: unit.uniqueDesignation, higherFormation: unit.higherFormation)
            if case .drawn(let symbol) = await SymbolRenderer.shared.render(spec, scale: displayScale) { drawn = symbol }
        }
    }
}
