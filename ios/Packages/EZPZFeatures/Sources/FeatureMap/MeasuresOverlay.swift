import CoreGeo
import CoreMap
import SwiftUI

/// The FLOTs and phase lines over the map, as the web draws them (`Flot.jsx`, `PhaseLine.jsx`): a FLOT a blue line on a dark casing with
/// its scallops 18 points across at any zoom and FLOT beside its middle; a phase line black on a white casing with `PL <NAME>` on a
/// white pill beyond each end. A held line is drawn wider with a ring at each point, which a long press picks up; a line being drawn is
/// dashed with a dot at each point. Drawn in screen space from the camera as it moves, so the scallops keep their size.
public struct MeasuresOverlay: View {
    let store: MapStore

    public init(store: MapStore) { self.store = store }

    static let flotBlue = Color(red: 0x2F / 255, green: 0x8F / 255, blue: 1)
    static let flotCasing = Color(red: 0x06 / 255, green: 0x12 / 255, blue: 0x1F / 255)
    static let flotWords = Color(red: 0x8C / 255, green: 0xC4 / 255, blue: 1)
    static let phaseBlack = Color(red: 0x0B / 255, green: 0x0F / 255, blue: 0x14 / 255)

    public var body: some View {
        let _ = store.drawn
        GeometryReader { geometry in
            let scene = store.measures
            let drawn = scene.drawn(size: geometry.size) { store.point(of: $0) }
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for item in drawn { draw(item, in: &context) }
                    drawDraft(scene, in: &context)
                }
                ForEach(Array(drawn.enumerated()), id: \.offset) { _, item in
                    // One well off what is drawn is left out: laid out there, it empties a picture drawn once (`MapStore.near`).
                    ForEach(Array(item.labels.filter { near($0.at, geometry.size) }.enumerated()), id: \.offset) { _, label in
                        LineLabel(label: label)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func near(_ at: CGPoint, _ size: CGSize) -> Bool {
        CGRect(origin: .zero, size: size).insetBy(dx: -1500, dy: -1500).contains(at)
    }

    private func stroke(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        return path
    }

    private func draw(_ item: MeasuresScene.Drawn, in context: inout GraphicsContext) {
        let round = { (width: CGFloat) in StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
        let wide: CGFloat = item.line.held ? 1.6 : 1
        switch item.line.kind {
        case .flot:
            let line = stroke(item.path)
            context.stroke(line, with: .color(Self.flotCasing.opacity(0.85)), style: round(5 * wide))
            for run in item.scallops {
                context.stroke(stroke(run), with: .color(Self.flotCasing.opacity(0.85)), style: round(5 * wide))
            }
            context.stroke(line, with: .color(Self.flotBlue), style: round(2.5 * wide))
            for run in item.scallops { context.stroke(stroke(run), with: .color(Self.flotBlue), style: round(2.5 * wide)) }
        case .phaseLine:
            let line = stroke(item.path)
            context.stroke(line, with: .color(.white.opacity(0.92)), style: round(8 * wide))
            context.stroke(line, with: .color(Self.phaseBlack), style: round(3.5 * wide))
        }
        guard item.line.held else { return }
        for p in item.path {
            let ring = Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
            context.fill(ring, with: .color(.white))
            context.stroke(ring, with: .color(Color(red: 1, green: 0.62, blue: 0.04)), lineWidth: 3)
        }
    }

    private func drawDraft(_ scene: MeasuresScene, in context: inout GraphicsContext) {
        let points = scene.draft.compactMap { store.point(of: $0) }
        guard !points.isEmpty else { return }
        let color = scene.draftKind == .flot ? Self.flotBlue : Self.phaseBlack
        if points.count >= 2 {
            let path = stroke(points)
            context.stroke(path, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            context.stroke(
                path, with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [10, 7]))
        }
        for p in points {
            let dot = Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
            context.fill(dot, with: .color(.white))
            context.stroke(dot, with: .color(color), lineWidth: 2.5)
        }
    }
}

/// A line's label: FLOT in light blue on a dark pill, centred; `PL <NAME>` in black on a white pill with a dark edge, its end of the
/// line on its edge (the web's `labelShift`). Text, never markup: anyone in a pack may have typed it.
private struct LineLabel: View {
    let label: MeasuresScene.Label

    var body: some View {
        PlacedBySize(at: label.at, fx: label.fx, fy: label.fy) { words }
    }

    private var words: some View {
        Text(label.text)
            .font(.system(size: 12, weight: label.flot ? .bold : .heavy))
            .tracking(0.5)
            .foregroundStyle(label.flot ? MeasuresOverlay.flotWords : MeasuresOverlay.phaseBlack)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: label.flot ? 4 : 3)
                    .fill(label.flot ? MeasuresOverlay.flotCasing.opacity(0.86) : .white.opacity(0.94))
                    .overlay {
                        if !label.flot { RoundedRectangle(cornerRadius: 3).stroke(MeasuresOverlay.phaseBlack, lineWidth: 1) }
                    }
            )
            .fixedSize()
    }
}
